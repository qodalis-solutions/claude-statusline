#!/bin/bash
set -f

input=$(cat)

if [ -z "$input" ]; then
    printf "Claude"
    exit 0
fi

# ── Colors ──────────────────────────────────────────────
blue='\033[38;2;0;153;255m'
orange='\033[38;2;255;176;85m'
green='\033[38;2;0;175;80m'
cyan='\033[38;2;86;182;194m'
red='\033[38;2;255;85;85m'
yellow='\033[38;2;230;200;0m'
white='\033[38;2;220;220;220m'
magenta='\033[38;2;180;140;255m'
dim='\033[2m'
reset='\033[0m'

sep=" ${dim}│${reset} "

# ── Helpers ─────────────────────────────────────────────
color_for_pct() {
    local pct=$1
    if [ "$pct" -ge 90 ]; then printf "$red"
    elif [ "$pct" -ge 70 ]; then printf "$yellow"
    elif [ "$pct" -ge 50 ]; then printf "$orange"
    else printf "$green"
    fi
}

build_bar() {
    local pct=$1
    local width=$2
    [ "$pct" -lt 0 ] 2>/dev/null && pct=0
    [ "$pct" -gt 100 ] 2>/dev/null && pct=100

    local filled=$(( pct * width / 100 ))
    local empty=$(( width - filled ))
    local bar_color
    bar_color=$(color_for_pct "$pct")

    local filled_str="" empty_str=""
    for ((i=0; i<filled; i++)); do filled_str+="●"; done
    for ((i=0; i<empty; i++)); do empty_str+="○"; done

    printf "${bar_color}${filled_str}${dim}${empty_str}${reset}"
}

format_epoch_time() {
    local epoch=$1
    local style=$2
    [ -z "$epoch" ] || [ "$epoch" = "null" ] || [ "$epoch" = "0" ] && return

    local result=""
    case "$style" in
        time)
            result=$(date -j -r "$epoch" +"%l:%M%p" 2>/dev/null)
            [ -z "$result" ] && result=$(date -d "@$epoch" +"%l:%M%P" 2>/dev/null)
            result=$(echo "$result" | sed 's/^ //; s/\.//g' | tr '[:upper:]' '[:lower:]')
            ;;
        datetime)
            result=$(date -j -r "$epoch" +"%b %-d, %l:%M%p" 2>/dev/null)
            [ -z "$result" ] && result=$(date -d "@$epoch" +"%b %-d, %l:%M%P" 2>/dev/null)
            result=$(echo "$result" | sed 's/  / /g; s/^ //; s/\.//g' | tr '[:upper:]' '[:lower:]')
            ;;
        *)
            result=$(date -j -r "$epoch" +"%b %-d" 2>/dev/null)
            [ -z "$result" ] && result=$(date -d "@$epoch" +"%b %-d" 2>/dev/null)
            result=$(echo "$result" | tr '[:upper:]' '[:lower:]')
            ;;
    esac
    printf "%s" "$result"
}

iso_to_epoch() {
    local iso_str="$1"
    # GNU date reads an empty string as midnight today.
    [ -z "$iso_str" ] && return 1

    local epoch
    epoch=$(date -d "${iso_str}" +%s 2>/dev/null)
    if [ -n "$epoch" ]; then
        echo "$epoch"
        return 0
    fi

    local stripped="${iso_str%%.*}"
    stripped="${stripped%%Z}"
    stripped="${stripped%%+*}"
    stripped="${stripped%%-[0-9][0-9]:[0-9][0-9]}"

    if [[ "$iso_str" == *"Z"* ]] || [[ "$iso_str" == *"+00:00"* ]] || [[ "$iso_str" == *"-00:00"* ]]; then
        epoch=$(env TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
        [ -z "$epoch" ] && epoch=$(env TZ=UTC date -d "${stripped/T/ }" +%s 2>/dev/null)
    else
        epoch=$(date -j -f "%Y-%m-%dT%H:%M:%S" "$stripped" +%s 2>/dev/null)
        [ -z "$epoch" ] && epoch=$(date -d "${stripped/T/ }" +%s 2>/dev/null)
    fi

    if [ -n "$epoch" ]; then
        echo "$epoch"
        return 0
    fi

    return 1
}

# ── Configuration ───────────────────────────────────────
# Optional JSON file, see the README:
#   { "segments": { "cost": false, "session_name": true },
#     "bar_width": 10, "usage_api": true }
config_file="${CLAUDE_STATUSLINE_CONFIG:-$HOME/.claude/statusline.json}"
segments_on=""
segments_off=""
bar_width=10
usage_api=true
if [ -f "$config_file" ]; then
    config_values=$(jq -r '
        [
            ((.segments // {}) | to_entries | map(select(.value == true) | .key) | join(" ")),
            ((.segments // {}) | to_entries | map(select(.value == false) | .key) | join(" ")),
            (.bar_width // 10 | tostring),
            (if .usage_api == false then "false" else "true" end)
        ] | join("|")' "$config_file" 2>/dev/null)
    if [ -n "$config_values" ]; then
        IFS='|' read -r segments_on segments_off bar_width usage_api <<<"$config_values"
    fi
fi
case "$bar_width" in
    ''|*[!0-9]*) bar_width=10 ;;
esac
[ "$bar_width" -lt 4 ] && bar_width=4
[ "$bar_width" -gt 40 ] && bar_width=40

# Segments that stay hidden unless the configuration turns them on.
segments_default_off="session_name active_limit context_200k"

show() {
    case " $segments_off " in *" $1 "*) return 1 ;; esac
    case " $segments_on " in *" $1 "*) return 0 ;; esac
    case " $segments_default_off " in *" $1 "*) return 1 ;; esac
    return 0
}

# Prints " ↗ N%" when a limit is on course to run out before it resets:
# N is the usage projected to the end of the window at the current rate.
pace_note() {
    local pct=$1 reset_epoch=$2 window=$3
    show pace || return 0
    case "$pct" in ''|*[!0-9]*) return 0 ;; esac
    case "$reset_epoch" in ''|*[!0-9]*) return 0 ;; esac
    local left=$(( reset_epoch - $(date +%s) ))
    [ "$left" -le 0 ] || [ "$left" -gt "$window" ] && return 0
    local elapsed=$(( window - left ))
    [ "$pct" -lt 10 ] || [ "$elapsed" -lt $(( window / 10 )) ] && return 0
    local projected=$(( pct * window / elapsed ))
    [ "$projected" -lt 100 ] && return 0
    [ "$projected" -gt 999 ] && projected=999
    printf " ${red}↗ %s%%${reset}" "$projected"
}

# ── Extract JSON data ───────────────────────────────────
# One jq pass for every field, separated by a character that cannot appear in
# them. Free text is stripped of control characters and backslashes because the
# line is printed with %b.
fields=$(echo "$input" | jq -r '
    def text: tostring | explode | map(select(. >= 32 and . != 92)) | implode;
    [
        (.model.display_name // "Claude" | text),
        (.context_window.context_window_size // 200000),
        (.context_window.current_usage.input_tokens // 0),
        (.context_window.current_usage.cache_creation_input_tokens // 0),
        (.context_window.current_usage.cache_read_input_tokens // 0),
        (.context_window.used_percentage // ""),
        ((.effort | if type == "object" then .level else . end) // "" | text),
        (.cwd // "" | text),
        (.cost.total_duration_ms // ""),
        (.session.start_time // "" | text),
        (.version // "" | text),
        (.exceeds_200k_tokens // false),
        (.thinking.enabled // false),
        (.fast_mode // false),
        (.session_name // "" | text | .[0:30]),
        (.cost.total_cost_usd // ""),
        (.rate_limits.five_hour.used_percentage // ""),
        (.rate_limits.five_hour.resets_at // ""),
        (.rate_limits.seven_day.used_percentage // ""),
        (.rate_limits.seven_day.resets_at // "")
    ] | map(tostring) | join("\u001f")' 2>/dev/null)
IFS=$'\x1f' read -r model_name size input_tokens cache_create cache_read stdin_pct_used effort cwd \
    duration_ms session_start claude_version exceeds_200k thinking_enabled fast_mode session_name \
    session_cost stdin_five_pct five_hour_reset_stdin stdin_seven_pct seven_day_reset_stdin <<<"$fields"
[ -z "$model_name" ] && model_name="Claude"

case "$size" in ''|*[!0-9]*) size=200000 ;; esac
[ "$size" -eq 0 ] && size=200000
current=$(( ${input_tokens:-0} + ${cache_create:-0} + ${cache_read:-0} ))

if [ -n "$stdin_pct_used" ]; then
    pct_used=$(printf "%.0f" "$stdin_pct_used")
else
    pct_used=$(( current * 100 / size ))
fi

[ -z "$effort" ] && effort="$CLAUDE_EFFORT"
settings_path="$HOME/.claude/settings.json"
if [ -z "$effort" ] && [ -f "$settings_path" ]; then
    effort=$(jq -r '.effortLevel // "default"' "$settings_path" 2>/dev/null)
fi

# ── LINE 1: Model │ Context │ Directory (branch) │ Session │ Cost │ Effort ──
pct_color=$(color_for_pct "$pct_used")
[ -z "$cwd" ] && cwd=$(pwd)
dirname=$(basename "$cwd")

git_branch=""
git_dirty=""
git_changed=0
git_ahead=0
git_behind=0
main_repo=""
if git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git_branch=$(git -C "$cwd" symbolic-ref --short HEAD 2>/dev/null)
    git_changes=$(git -C "$cwd" --no-optional-locks status --porcelain 2>/dev/null)
    if [ -n "$git_changes" ]; then
        git_dirty="*"
        git_changed=$(grep -c . <<<"$git_changes")
    fi
    if show git_status; then
        git_counts=$(git -C "$cwd" rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null)
        if [ -n "$git_counts" ]; then
            read -r git_behind git_ahead <<<"$git_counts"
        fi
    fi
    # In a linked worktree the git dir sits under the main repository's.
    if show worktree; then
        git_dir=$(git -C "$cwd" rev-parse --path-format=absolute --git-dir 2>/dev/null)
        git_common_dir=$(git -C "$cwd" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
        if [ -n "$git_dir" ] && [ -n "$git_common_dir" ] && [ "$git_dir" != "$git_common_dir" ]; then
            main_repo=$(basename "$(dirname "$git_common_dir")")
            [ "$main_repo" = "$dirname" ] && main_repo=""
        fi
    fi
fi

[ -n "$session_cost" ] && session_cost=$(printf "%.2f" "$session_cost" 2>/dev/null)

session_duration=""
elapsed=""
if [ -n "$duration_ms" ]; then
    elapsed=$(printf "%.0f" "$duration_ms")
    elapsed=$(( elapsed / 1000 ))
elif [ -n "$session_start" ] && [ "$session_start" != "null" ]; then
    start_epoch=$(iso_to_epoch "$session_start")
    [ -n "$start_epoch" ] && elapsed=$(( $(date +%s) - start_epoch ))
fi
if [ -n "$elapsed" ]; then
    if [ "$elapsed" -ge 3600 ]; then
        session_duration="$(( elapsed / 3600 ))h$(( (elapsed % 3600) / 60 ))m"
    elif [ "$elapsed" -ge 60 ]; then
        session_duration="$(( elapsed / 60 ))m"
    else
        session_duration="${elapsed}s"
    fi
fi

skip_perms=""
parent_cmd=$(ps -o args= -p "$PPID" 2>/dev/null)
if [[ "$parent_cmd" == *"--dangerously-skip-permissions"* ]]; then
    skip_perms="⚡  "
fi

parts=()

if show model; then
    part="${blue}${model_name}${reset}"
    if show version && [ -n "$claude_version" ]; then
        part+=" ${dim}v${claude_version}${reset}"
    fi
    parts+=("$part")
elif show version && [ -n "$claude_version" ]; then
    parts+=("${dim}v${claude_version}${reset}")
fi

if show context; then
    part="✍️ ${pct_color}${pct_used}%${reset}"
    show context_200k && [ "$exceeds_200k" = "true" ] && part+=" ${red}▲200k${reset}"
    parts+=("$part")
fi

part=""
if show directory; then
    part="${skip_perms}"
    [ -n "$main_repo" ] && part+="${dim}${main_repo} ▸ ${reset}"
    part+="${cyan}${dirname}${reset}"
fi
if show git && [ -n "$git_branch" ]; then
    [ -n "$part" ] && part+=" "
    part+="${green}(${git_branch}"
    if show git_status; then
        [ "$git_ahead" -gt 0 ] 2>/dev/null && part+=" ${yellow}↑${git_ahead}${green}"
        [ "$git_behind" -gt 0 ] 2>/dev/null && part+=" ${yellow}↓${git_behind}${green}"
        [ "$git_changed" -gt 0 ] && part+=" ${red}~${git_changed}${green}"
    else
        part+="${red}${git_dirty}${green}"
    fi
    part+=")${reset}"
fi
[ -n "$part" ] && parts+=("$part")

if show session_name && [ -n "$session_name" ]; then
    parts+=("${dim}“${session_name}”${reset}")
fi

if show duration && [ -n "$session_duration" ]; then
    parts+=("${dim}⏱ ${reset}${white}${session_duration}${reset}")
fi

if show cost && [ -n "$session_cost" ]; then
    parts+=("${white}\$${session_cost}${reset}")
fi

part=""
if show effort; then
    case "$effort" in
        max|xhigh|high) part="${magenta}● ${effort}${reset}" ;;
        medium) part="${dim}◑ ${effort}${reset}" ;;
        low)    part="${dim}◔ ${effort}${reset}" ;;
        *)      part="${dim}◑ ${effort}${reset}" ;;
    esac
fi
if show thinking && [ "$thinking_enabled" = "true" ]; then
    [ -n "$part" ] && part+=" "
    part+="${dim}✦${reset}"
fi
if show fast_mode && [ "$fast_mode" = "true" ]; then
    [ -n "$part" ] && part+=" "
    part+="${orange}↯ fast${reset}"
fi
[ -n "$part" ] && parts+=("$part")

line1=""
for part in "${parts[@]}"; do
    [ -n "$line1" ] && line1+="${sep}"
    line1+="$part"
done

# ── Rate limits from stdin (primary) ───────────────────
has_stdin_rates=false
five_hour_pct=""
five_hour_reset_epoch=""
seven_day_pct=""
seven_day_reset_epoch=""

if [ -n "$stdin_five_pct" ]; then
    has_stdin_rates=true
    five_hour_pct=$(printf "%.0f" "$stdin_five_pct")
    five_hour_reset_epoch="$five_hour_reset_stdin"
fi
if [ -n "$stdin_seven_pct" ]; then
    has_stdin_rates=true
    seven_day_pct=$(printf "%.0f" "$stdin_seven_pct")
    seven_day_reset_epoch="$seven_day_reset_stdin"
fi

# ── Usage API (cached) ─────────────────────────────────
# Claude Code only passes the 5-hour and 7-day limits. The usage API also has
# the per-model weekly limits and extra usage, and it is the fallback for the
# two main limits when stdin lacks them. It is refreshed less often when it is
# not needed for the main limits.
cache_dir="${CLAUDE_STATUSLINE_CACHE_DIR:-/tmp/claude}"
cache_file="$cache_dir/statusline-usage-cache.json"
attempt_file="$cache_dir/statusline-usage-attempt"
cache_max_age=60
$has_stdin_rates && cache_max_age=300
mkdir -p "$cache_dir"

usage_data=""
extra_enabled="false"
needs_refresh=true
[ "$usage_api" = "false" ] && needs_refresh=false

if [ "$usage_api" != "false" ] && [ -f "$attempt_file" ]; then
    attempt_mtime=$(stat -c %Y "$attempt_file" 2>/dev/null || stat -f %m "$attempt_file" 2>/dev/null)
    now=$(date +%s)
    attempt_age=$(( now - attempt_mtime ))
    if [ "$attempt_age" -lt "$cache_max_age" ]; then
        needs_refresh=false
        [ -f "$cache_file" ] && usage_data=$(cat "$cache_file" 2>/dev/null)
    fi
fi

if $needs_refresh; then
    token=""
    if [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
        token="$CLAUDE_CODE_OAUTH_TOKEN"
    elif command -v security >/dev/null 2>&1; then
        blob=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null)
        if [ -n "$blob" ]; then
            token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
        fi
    fi
    if [ -z "$token" ] || [ "$token" = "null" ]; then
        creds_file="${HOME}/.claude/.credentials.json"
        if [ -f "$creds_file" ]; then
            token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
        fi
    fi
    if [ -z "$token" ] || [ "$token" = "null" ]; then
        if command -v secret-tool >/dev/null 2>&1; then
            blob=$(timeout 2 secret-tool lookup service "Claude Code-credentials" 2>/dev/null)
            if [ -n "$blob" ]; then
                token=$(echo "$blob" | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
            fi
        fi
    fi

    if [ -n "$token" ] && [ "$token" != "null" ]; then
        touch "$attempt_file"
        response=$(curl -s --max-time 5 \
            -H "Accept: application/json" \
            -H "Content-Type: application/json" \
            -H "Authorization: Bearer $token" \
            -H "anthropic-beta: oauth-2025-04-20" \
            -H "User-Agent: claude-code/2.1.34" \
            "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)
        if [ -n "$response" ] && echo "$response" | jq -e '.five_hour' >/dev/null 2>&1; then
            usage_data="$response"
            echo "$response" > "$cache_file"
        fi
    fi
    if [ -z "$usage_data" ] && [ -f "$cache_file" ]; then
        usage_data=$(cat "$cache_file" 2>/dev/null)
    fi
fi

# One "name<TAB>percent<TAB>reset" row per weekly limit that applies to a
# single model (Fable, for example). Empty when the plan has none.
scoped_limits=""
# The limits the usage API flags as active: "session", "weekly_all" or
# "scoped:<model name>", one per line.
active_limits=""

if [ -n "$usage_data" ] && echo "$usage_data" | jq -e . >/dev/null 2>&1; then
    if ! $has_stdin_rates; then
        five_hour_pct=$(echo "$usage_data" | jq -r '.five_hour.utilization // 0' | awk '{printf "%.0f", $1}')
        five_hour_reset_iso=$(echo "$usage_data" | jq -r '.five_hour.resets_at // empty')
        five_hour_reset_epoch=$(iso_to_epoch "$five_hour_reset_iso")
        seven_day_pct=$(echo "$usage_data" | jq -r '.seven_day.utilization // 0' | awk '{printf "%.0f", $1}')
        seven_day_reset_iso=$(echo "$usage_data" | jq -r '.seven_day.resets_at // empty')
        seven_day_reset_epoch=$(iso_to_epoch "$seven_day_reset_iso")
    fi

    extra_enabled=$(echo "$usage_data" | jq -r '.extra_usage.is_enabled // false')
    scoped_limits=$(echo "$usage_data" | jq -r '
        .limits[]?
        | select(.kind == "weekly_scoped")
        | select((.scope.model.display_name // "") != "")
        | [.scope.model.display_name, (.percent // 0), (.resets_at // "")]
        | @tsv' 2>/dev/null)
    active_limits=$(echo "$usage_data" | jq -r '
        .limits[]?
        | select(.is_active == true)
        | if .kind == "weekly_scoped" then "scoped:" + (.scope.model.display_name // "") else .kind end' 2>/dev/null)
fi

# ── Rate limit lines ────────────────────────────────────
rate_lines=""
five_hours=18000
seven_days=604800

active_note() {
    show active_limit || return 0
    grep -qxF -- "$1" <<<"$active_limits" && printf " ${dim}◂${reset}"
    return 0
}

# label, percent, reset epoch, reset format, window in seconds, active key
limit_line() {
    local label=$1 pct=$2 reset_epoch=$3 reset_style=$4 window=$5 active_key=$6
    local reset_text bar pct_color pct_fmt
    reset_text=$(format_epoch_time "$reset_epoch" "$reset_style")
    bar=$(build_bar "$pct" "$bar_width")
    pct_color=$(color_for_pct "$pct")
    pct_fmt=$(printf "%3d" "$pct")

    [ -n "$rate_lines" ] && rate_lines+="\n"
    rate_lines+="${white}$(printf "%-7s" "$label")${reset} ${bar} ${pct_color}${pct_fmt}%${reset}"
    [ -n "$reset_text" ] && rate_lines+=" ${dim}⟳${reset} ${white}${reset_text}${reset}"
    rate_lines+="$(pace_note "$pct" "$reset_epoch" "$window")"
    rate_lines+="$(active_note "$active_key")"
}

if show current && [ -n "$five_hour_pct" ]; then
    limit_line "current" "$five_hour_pct" "$five_hour_reset_epoch" "time" "$five_hours" "session"
fi

if show weekly && [ -n "$seven_day_pct" ]; then
    limit_line "weekly" "$seven_day_pct" "$seven_day_reset_epoch" "datetime" "$seven_days" "weekly_all"
fi

if show model_limits && [ -n "$scoped_limits" ]; then
    while IFS=$'\t' read -r scoped_name scoped_pct scoped_reset_iso; do
        [ -z "$scoped_name" ] && continue
        scoped_pct=$(printf "%.0f" "$scoped_pct" 2>/dev/null)
        scoped_label=$(echo "$scoped_name" | tr '[:upper:]' '[:lower:]')
        limit_line "$scoped_label" "$scoped_pct" "$(iso_to_epoch "$scoped_reset_iso")" "datetime" "$seven_days" "scoped:${scoped_name}"
    done <<<"$scoped_limits"
fi

if show extra && [ "$extra_enabled" = "true" ] && [ -n "$usage_data" ]; then
    extra_pct=$(echo "$usage_data" | jq -r '.extra_usage.utilization // 0' | awk '{printf "%.0f", $1}')
    extra_decimals=$(echo "$usage_data" | jq -r '.extra_usage.decimal_places // 2')
    extra_used=$(echo "$usage_data" | jq -r '.extra_usage.used_credits // 0' | awk -v d="$extra_decimals" '{printf "%." d "f", $1/(10^d)}')
    extra_limit=$(echo "$usage_data" | jq -r '.extra_usage.monthly_limit // 0' | awk -v d="$extra_decimals" '{printf "%." d "f", $1/(10^d)}')
    extra_currency=$(echo "$usage_data" | jq -r '.extra_usage.currency // "USD"')
    case "$extra_currency" in
        USD) extra_symbol='$' ;;
        EUR) extra_symbol='€' ;;
        GBP) extra_symbol='£' ;;
        *)   extra_symbol="${extra_currency} " ;;
    esac
    extra_bar=$(build_bar "$extra_pct" "$bar_width")
    extra_pct_color=$(color_for_pct "$extra_pct")

    extra_reset=$(date -v+1m -v1d +"%b %-d" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    if [ -z "$extra_reset" ]; then
        extra_reset=$(date -d "$(date +%Y-%m-01) +1 month" +"%b %-d" 2>/dev/null | tr '[:upper:]' '[:lower:]')
    fi

    [ -n "$rate_lines" ] && rate_lines+="\n"
    rate_lines+="${white}extra${reset}   ${extra_bar} ${extra_pct_color}${extra_symbol}${extra_used}${dim}/${reset}${white}${extra_symbol}${extra_limit}${reset} ${dim}⟳${reset} ${white}${extra_reset}${reset}"
fi

# ── Output ──────────────────────────────────────────────
printf "%b" "$line1"
if [ -n "$rate_lines" ]; then
    [ -n "$line1" ] && printf "\n\n"
    printf "%b" "$rate_lines"
fi

exit 0
