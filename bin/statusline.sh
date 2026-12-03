#!/bin/bash
# Status line for Claude Code. Reads the session as JSON on stdin and prints
# the line(s) to show.
#
# Starting a process is slow on Windows (Git Bash), so this script does its
# work with shell builtins and starts as few programs as it can: one jq for the
# session, one jq for the cached usage data, and git when its cache is stale.
# Helper functions hand their result back in $REPLY instead of printing it,
# which avoids a subshell per call. It has to run on bash 3.2 (macOS) as well.
set -f

IFS= read -r -d '' input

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
now=${EPOCHSECONDS:-$(date +%s)}

# printf '%(format)T' formats a time without starting `date`.
has_printf_time=false
if [ "${BASH_VERSINFO[0]}" -gt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -ge 2 ]; }; then
    has_printf_time=true
fi

is_number() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    return 0
}

lower() {
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        REPLY=${1,,}
    else
        REPLY=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    fi
}

color_for_pct() {
    if [ "$1" -ge 90 ]; then REPLY=$red
    elif [ "$1" -ge 70 ]; then REPLY=$yellow
    elif [ "$1" -ge 50 ]; then REPLY=$orange
    else REPLY=$green
    fi
}

build_bar() {
    local pct=$1 width=$2 i
    [ "$pct" -lt 0 ] && pct=0
    [ "$pct" -gt 100 ] && pct=100

    local filled=$(( pct * width / 100 ))
    local empty=$(( width - filled ))
    local filled_str="" empty_str=""
    for ((i=0; i<filled; i++)); do filled_str+="●"; done
    for ((i=0; i<empty; i++)); do empty_str+="○"; done

    color_for_pct "$pct"
    REPLY="${REPLY}${filled_str}${dim}${empty_str}${reset}"
}

# epoch, style (time | datetime) → "7:40pm" or "dec 10, 3:00am"
format_epoch_time() {
    local epoch=${1%%.*} style=$2
    REPLY=""
    is_number "$epoch" || return 0
    [ "$epoch" -eq 0 ] && return 0

    if $has_printf_time; then
        local clock month day
        printf -v clock '%(%I:%M%p)T' "$epoch"
        clock=${clock#0}
        if [ "$style" = "time" ]; then
            REPLY=$clock
        else
            printf -v month '%(%b)T' "$epoch"
            printf -v day '%(%d)T' "$epoch"
            REPLY="${month} ${day#0}, ${clock}"
        fi
        REPLY=${REPLY//./}
        lower "$REPLY"
        return 0
    fi

    local result=""
    if [ "$style" = "time" ]; then
        result=$(date -j -r "$epoch" +"%l:%M%p" 2>/dev/null)
        [ -z "$result" ] && result=$(date -d "@$epoch" +"%l:%M%P" 2>/dev/null)
        result=$(echo "$result" | sed 's/^ //; s/\.//g' | tr '[:upper:]' '[:lower:]')
    else
        result=$(date -j -r "$epoch" +"%b %-d, %l:%M%p" 2>/dev/null)
        [ -z "$result" ] && result=$(date -d "@$epoch" +"%b %-d, %l:%M%P" 2>/dev/null)
        result=$(echo "$result" | sed 's/  / /g; s/^ //; s/\.//g' | tr '[:upper:]' '[:lower:]')
    fi
    REPLY=$result
}

# Only for timestamps jq could not convert, which the usage API does not send.
iso_to_epoch() {
    local iso_str="$1"
    REPLY=""
    # GNU date reads an empty string as midnight today.
    [ -z "$iso_str" ] && return 1

    local epoch
    epoch=$(date -d "${iso_str}" +%s 2>/dev/null)
    if [ -z "$epoch" ]; then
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
    fi

    [ -z "$epoch" ] && return 1
    REPLY=$epoch
}

# amount in minor units, decimal places → "22.07"
format_minor() {
    local amount=$1 decimals=$2 scale=1 i
    if [ "$decimals" -eq 0 ]; then
        REPLY=$amount
        return 0
    fi
    for ((i=0; i<decimals; i++)); do scale=$(( scale * 10 )); done
    printf -v REPLY "%d.%0${decimals}d" $(( amount / scale )) $(( amount % scale ))
}

# ── Configuration ───────────────────────────────────────
# Optional JSON file, see the README:
#   { "segments": { "cost": false, "session_name": true },
#     "bar_width": 10, "usage_api": true, "git_cache_seconds": 5 }
config_file="${CLAUDE_STATUSLINE_CONFIG:-$HOME/.claude/statusline.json}"
segments_on=""
segments_off=""
bar_width=10
usage_api=true
git_cache_seconds=5
if [ -f "$config_file" ]; then
    config_values=$(jq -r '
        [
            ((.segments // {}) | to_entries | map(select(.value == true) | .key) | join(" ")),
            ((.segments // {}) | to_entries | map(select(.value == false) | .key) | join(" ")),
            (.bar_width // 10 | tostring),
            (if .usage_api == false then "false" else "true" end),
            (if .git_cache_seconds == null then 5 else .git_cache_seconds end | tostring)
        ] | join("|")' "$config_file" 2>/dev/null)
    config_values=${config_values//$'\r'/}
    if [ -n "$config_values" ]; then
        IFS='|' read -r segments_on segments_off bar_width usage_api git_cache_seconds <<<"$config_values"
    fi
fi
is_number "$bar_width" || bar_width=10
[ "$bar_width" -lt 4 ] && bar_width=4
[ "$bar_width" -gt 40 ] && bar_width=40
is_number "$git_cache_seconds" || git_cache_seconds=5

# Segments that stay hidden unless the configuration turns them on.
segments_default_off="session_name active_limit context_200k"

show() {
    case " $segments_off " in *" $1 "*) return 1 ;; esac
    case " $segments_on " in *" $1 "*) return 0 ;; esac
    case " $segments_default_off " in *" $1 "*) return 1 ;; esac
    return 0
}

cache_dir="${CLAUDE_STATUSLINE_CACHE_DIR:-/tmp/claude}"
[ -d "$cache_dir" ] || mkdir -p "$cache_dir"

# ── Session data ────────────────────────────────────────
# One jq pass for every field, separated by a character that cannot appear in
# them. Free text is stripped of control characters and backslashes because the
# line is printed with %b; a Windows path keeps its shape with forward slashes.
fields=$(jq -r '
    def text: tostring | explode | map(select(. >= 32 and . != 92)) | implode;
    def whole: if type == "number" then round else "" end;
    def money:
        if type == "number" then
            (. * 100 | round) as $cents
            | "\($cents / 100 | floor).\($cents % 100 | tostring | if length < 2 then "0" + . else . end)"
        else "" end;
    [
        (.model.display_name // "Claude" | text),
        (.context_window.context_window_size | whole),
        (.context_window.current_usage.input_tokens | whole),
        (.context_window.current_usage.cache_creation_input_tokens | whole),
        (.context_window.current_usage.cache_read_input_tokens | whole),
        (.context_window.used_percentage | whole),
        ((.effort | if type == "object" then .level else . end) // "" | text),
        (.cwd // "" | gsub("\\\\"; "/") | text),
        (.cost.total_duration_ms | if type == "number" then (. / 1000 | floor) else "" end),
        (.session.start_time // "" | text),
        (.version // "" | text),
        (.exceeds_200k_tokens // false),
        (.thinking.enabled // false),
        (.fast_mode // false),
        (.session_name // "" | text | .[0:30]),
        (.cost.total_cost_usd | money),
        (.rate_limits.five_hour.used_percentage | whole),
        (.rate_limits.five_hour.resets_at | whole),
        (.rate_limits.seven_day.used_percentage | whole),
        (.rate_limits.seven_day.resets_at | whole)
    ] | map(tostring) | join("\u001f")' <<<"$input" 2>/dev/null)
# A jq built for Windows ends its lines with a carriage return.
fields=${fields//$'\r'/}
IFS=$'\x1f' read -r model_name size input_tokens cache_create cache_read pct_used effort cwd \
    elapsed session_start claude_version exceeds_200k thinking_enabled fast_mode session_name \
    session_cost five_hour_pct five_hour_reset_epoch seven_day_pct seven_day_reset_epoch <<<"$fields"
[ -z "$model_name" ] && model_name="Claude"

is_number "$size" || size=200000
[ "$size" -eq 0 ] && size=200000
if ! is_number "$pct_used"; then
    pct_used=$(( (${input_tokens:-0} + ${cache_create:-0} + ${cache_read:-0}) * 100 / size ))
fi

[ -z "$effort" ] && effort="$CLAUDE_EFFORT"
settings_path="$HOME/.claude/settings.json"
if [ -z "$effort" ] && [ -f "$settings_path" ]; then
    effort=$(jq -r '.effortLevel // "default"' "$settings_path" 2>/dev/null)
    effort=${effort//$'\r'/}
fi

[ -z "$cwd" ] && cwd=$PWD
dirname=${cwd%/}
dirname=${dirname##*/}
[ -z "$dirname" ] && dirname=$cwd

if [ -z "$elapsed" ] && [ -n "$session_start" ] && iso_to_epoch "$session_start"; then
    elapsed=$(( now - REPLY ))
fi
session_duration=""
if is_number "$elapsed"; then
    if [ "$elapsed" -ge 3600 ]; then
        session_duration="$(( elapsed / 3600 ))h$(( (elapsed % 3600) / 60 ))m"
    elif [ "$elapsed" -ge 60 ]; then
        session_duration="$(( elapsed / 60 ))m"
    else
        session_duration="${elapsed}s"
    fi
fi

# ── Git ─────────────────────────────────────────────────
# `git status` takes seconds in a large repository, more on Windows, and the
# status line is redrawn often, so the result is kept for a few seconds.
git_branch=""
git_changed=0
git_ahead=0
git_behind=0
main_repo=""

read_git() {
    local status_out line counts git_dir git_common_dir parent
    status_out=$(git -C "$cwd" --no-optional-locks status --porcelain=v2 --branch 2>/dev/null) || return 0

    while IFS= read -r line; do
        case "$line" in
            "# branch.head "*)
                git_branch=${line#\# branch.head }
                [ "$git_branch" = "(detached)" ] && git_branch=""
                ;;
            "# branch.ab "*)
                counts=${line#\# branch.ab }
                git_ahead=${counts%% *}
                git_ahead=${git_ahead#+}
                git_behind=${counts##* }
                git_behind=${git_behind#-}
                ;;
            "#"*|"") ;;
            *) git_changed=$(( git_changed + 1 )) ;;
        esac
    done <<<"$status_out"

    # In a linked worktree the git dir sits under the main repository's.
    if show worktree; then
        {
            IFS= read -r git_dir
            IFS= read -r git_common_dir
        } <<<"$(git -C "$cwd" rev-parse --path-format=absolute --git-dir --git-common-dir 2>/dev/null)"
        if [ -n "$git_dir" ] && [ -n "$git_common_dir" ] && [ "$git_dir" != "$git_common_dir" ]; then
            parent=${git_common_dir%/*}
            main_repo=${parent##*/}
            [ "$main_repo" = "$dirname" ] && main_repo=""
        fi
    fi
}

if show git; then
    git_key=${cwd//[^A-Za-z0-9]/_}
    [ "${#git_key}" -gt 120 ] && git_key=${git_key:$(( ${#git_key} - 120 ))}
    git_cache_file="$cache_dir/statusline-git-$git_key"
    git_cached=false

    if [ "$git_cache_seconds" -gt 0 ] && [ -f "$git_cache_file" ]; then
        IFS=$'\x1f' read -r git_stamp cached_branch cached_changed cached_ahead cached_behind cached_repo <"$git_cache_file"
        if is_number "$git_stamp" && [ $(( now - git_stamp )) -lt "$git_cache_seconds" ]; then
            git_cached=true
            git_branch=$cached_branch
            git_changed=$cached_changed
            git_ahead=$cached_ahead
            git_behind=$cached_behind
            main_repo=$cached_repo
        fi
    fi

    if ! $git_cached; then
        read_git
        if [ "$git_cache_seconds" -gt 0 ]; then
            printf '%s\x1f%s\x1f%s\x1f%s\x1f%s\x1f%s\n' \
                "$now" "$git_branch" "$git_changed" "$git_ahead" "$git_behind" "$main_repo" >"$git_cache_file" 2>/dev/null
        fi
    fi
    is_number "$git_changed" || git_changed=0
    is_number "$git_ahead" || git_ahead=0
    is_number "$git_behind" || git_behind=0
fi

# ── LINE 1: Model │ Context │ Directory (branch) │ Session │ Cost │ Effort ──
skip_perms=""
case "$OSTYPE" in
    msys*|cygwin*) ;; # no `ps -o args` there
    *)
        parent_cmd=$(ps -o args= -p "$PPID" 2>/dev/null)
        if [[ "$parent_cmd" == *"--dangerously-skip-permissions"* ]]; then
            skip_perms="⚡  "
        fi
        ;;
esac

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
    color_for_pct "$pct_used"
    part="✍️ ${REPLY}${pct_used}%${reset}"
    show context_200k && [ "$exceeds_200k" = "true" ] && part+=" ${red}▲200k${reset}"
    parts+=("$part")
fi

part=""
if show directory; then
    part="${skip_perms}"
    show worktree && [ -n "$main_repo" ] && part+="${dim}${main_repo} ▸ ${reset}"
    part+="${cyan}${dirname}${reset}"
fi
if show git && [ -n "$git_branch" ]; then
    [ -n "$part" ] && part+=" "
    part+="${green}(${git_branch}"
    if show git_status; then
        [ "$git_ahead" -gt 0 ] && part+=" ${yellow}↑${git_ahead}${green}"
        [ "$git_behind" -gt 0 ] && part+=" ${yellow}↓${git_behind}${green}"
        [ "$git_changed" -gt 0 ] && part+=" ${red}~${git_changed}${green}"
    elif [ "$git_changed" -gt 0 ]; then
        part+="${red}*${green}"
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

# ── Usage API (cached) ─────────────────────────────────
# Claude Code only passes the 5-hour and 7-day limits. The usage API also has
# the per-model weekly limits and extra usage, and it is the fallback for the
# two main limits when stdin lacks them. It is refreshed less often when it is
# not needed for the main limits.
has_stdin_rates=false
if is_number "$five_hour_pct" || is_number "$seven_day_pct"; then
    has_stdin_rates=true
fi

cache_file="$cache_dir/statusline-usage-cache.json"
# Holds the time of the last call, so a failing API is not retried at once.
attempt_file="$cache_dir/statusline-usage-attempt"
cache_max_age=60
$has_stdin_rates && cache_max_age=300

if [ "$usage_api" != "false" ]; then
    last_attempt=""
    [ -f "$attempt_file" ] && IFS= read -r last_attempt <"$attempt_file"
    is_number "$last_attempt" || last_attempt=0

    if [ $(( now - last_attempt )) -ge "$cache_max_age" ]; then
        token=""
        if [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ]; then
            token="$CLAUDE_CODE_OAUTH_TOKEN"
        elif command -v security >/dev/null 2>&1; then
            blob=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null)
            if [ -n "$blob" ]; then
                token=$(jq -r '.claudeAiOauth.accessToken // empty' <<<"$blob" 2>/dev/null)
            fi
        fi
        if [ -z "$token" ] || [ "$token" = "null" ]; then
            creds_file="${HOME}/.claude/.credentials.json"
            if [ -f "$creds_file" ]; then
                token=$(jq -r '.claudeAiOauth.accessToken // empty' "$creds_file" 2>/dev/null)
                token=${token//$'\r'/}
            fi
        fi
        if [ -z "$token" ] || [ "$token" = "null" ]; then
            if command -v secret-tool >/dev/null 2>&1; then
                blob=$(timeout 2 secret-tool lookup service "Claude Code-credentials" 2>/dev/null)
                if [ -n "$blob" ]; then
                    token=$(jq -r '.claudeAiOauth.accessToken // empty' <<<"$blob" 2>/dev/null)
                fi
            fi
        fi

        if [ -n "$token" ] && [ "$token" != "null" ]; then
            printf '%s\n' "$now" >"$attempt_file" 2>/dev/null
            response=$(curl -s --max-time 5 \
                -H "Accept: application/json" \
                -H "Content-Type: application/json" \
                -H "Authorization: Bearer $token" \
                -H "anthropic-beta: oauth-2025-04-20" \
                -H "User-Agent: claude-code/2.1.34" \
                "https://api.anthropic.com/api/oauth/usage" 2>/dev/null)
            if [ -n "$response" ] && jq -e '.five_hour' <<<"$response" >/dev/null 2>&1; then
                printf '%s\n' "$response" >"$cache_file" 2>/dev/null
            fi
        fi
    fi
fi

# One jq pass over the cached answer. The first row holds the main limits and
# extra usage; "S" rows are weekly limits that apply to a single model (Fable,
# for example); "A" rows name the limits the API flags as active.
extra_enabled="false"
scoped_rows=()
active_limits=$'\n'

if [ "$usage_api" != "false" ] && [ -f "$cache_file" ]; then
    usage_rows=$(jq -r '
        def text: tostring | explode | map(select(. >= 32 and . != 92)) | implode;
        def whole: if type == "number" then round else 0 end;
        # To the nearest minute: the API reports 00:59:59.5 for a 01:00 reset.
        def epoch:
            if type == "string" and . != "" then
                (try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601 | (. + 30) / 60 | floor * 60) catch "")
            else "" end;
        def row: map(tostring) | join("\u001f");
        ([
            "M",
            (.five_hour.utilization | whole), (.five_hour.resets_at | epoch), (.five_hour.resets_at // "" | text),
            (.seven_day.utilization | whole), (.seven_day.resets_at | epoch), (.seven_day.resets_at // "" | text),
            (.extra_usage.is_enabled // false),
            (.extra_usage.utilization | whole),
            (.extra_usage.used_credits | whole),
            (.extra_usage.monthly_limit | whole),
            (.extra_usage.decimal_places | if type == "number" then . else 2 end),
            (.extra_usage.currency // "USD" | text)
        ] | row),
        (.limits[]?
            | select(.kind == "weekly_scoped")
            | select((.scope.model.display_name // "") != "")
            | ["S", (.scope.model.display_name | text), (.percent | whole), (.resets_at | epoch), (.resets_at // "" | text)]
            | row),
        (.limits[]?
            | select(.is_active == true)
            | ["A", (if .kind == "weekly_scoped" then "scoped:" + (.scope.model.display_name // "" | text) else (.kind // "" | text) end)]
            | row)' "$cache_file" 2>/dev/null)

    usage_rows=${usage_rows//$'\r'/}
    while IFS=$'\x1f' read -r row_kind f1 f2 f3 f4 f5 f6 f7 f8 f9 f10 f11 f12; do
        case "$row_kind" in
            M)
                if ! $has_stdin_rates; then
                    five_hour_pct=$f1
                    five_hour_reset_epoch=$f2
                    [ -z "$f2" ] && iso_to_epoch "$f3" && five_hour_reset_epoch=$REPLY
                    seven_day_pct=$f4
                    seven_day_reset_epoch=$f5
                    [ -z "$f5" ] && iso_to_epoch "$f6" && seven_day_reset_epoch=$REPLY
                fi
                extra_enabled=$f7
                extra_pct=$f8
                extra_used_minor=$f9
                extra_limit_minor=$f10
                extra_decimals=$f11
                extra_currency=$f12
                ;;
            S)
                [ -z "$f3" ] && iso_to_epoch "$f4" && f3=$REPLY
                scoped_rows+=("${f1}"$'\x1f'"${f2}"$'\x1f'"${f3}")
                ;;
            A)
                active_limits+="${f1}"$'\n'
                ;;
        esac
    done <<<"$usage_rows"
fi

# ── Rate limit lines ────────────────────────────────────
rate_lines=""
five_hours=18000
seven_days=604800

# Sets REPLY to " ↗ N%" when a limit is on course to run out before it
# resets: N is the usage projected to the end of the window at the current rate.
pace_note() {
    local pct=$1 reset_epoch=${2%%.*} window=$3
    REPLY=""
    show pace || return 0
    is_number "$pct" && is_number "$reset_epoch" || return 0
    local left=$(( reset_epoch - now ))
    [ "$left" -le 0 ] || [ "$left" -gt "$window" ] && return 0
    local elapsed_in_window=$(( window - left ))
    [ "$pct" -lt 10 ] || [ "$elapsed_in_window" -lt $(( window / 10 )) ] && return 0
    local projected=$(( pct * window / elapsed_in_window ))
    [ "$projected" -lt 100 ] && return 0
    [ "$projected" -gt 999 ] && projected=999
    REPLY=" ${red}↗ ${projected}%${reset}"
}

# label, percent, reset epoch, reset format, window in seconds, active key
limit_line() {
    local label=$1 pct=$2 reset_epoch=$3 reset_style=$4 window=$5 active_key=$6
    local padded pct_fmt
    is_number "$pct" || return 0

    printf -v padded "%-7s" "$label"
    printf -v pct_fmt "%3d" "$pct"
    [ -n "$rate_lines" ] && rate_lines+="\n"

    build_bar "$pct" "$bar_width"
    rate_lines+="${white}${padded}${reset} ${REPLY}"
    color_for_pct "$pct"
    rate_lines+=" ${REPLY}${pct_fmt}%${reset}"

    format_epoch_time "$reset_epoch" "$reset_style"
    [ -n "$REPLY" ] && rate_lines+=" ${dim}⟳${reset} ${white}${REPLY}${reset}"

    pace_note "$pct" "$reset_epoch" "$window"
    rate_lines+="$REPLY"

    if show active_limit; then
        case "$active_limits" in
            *$'\n'"$active_key"$'\n'*) rate_lines+=" ${dim}◂${reset}" ;;
        esac
    fi
}

if show current; then
    limit_line "current" "$five_hour_pct" "$five_hour_reset_epoch" "time" "$five_hours" "session"
fi

if show weekly; then
    limit_line "weekly" "$seven_day_pct" "$seven_day_reset_epoch" "datetime" "$seven_days" "weekly_all"
fi

if show model_limits; then
    for scoped_row in "${scoped_rows[@]}"; do
        IFS=$'\x1f' read -r scoped_name scoped_pct scoped_reset_epoch <<<"$scoped_row"
        [ -z "$scoped_name" ] && continue
        lower "$scoped_name"
        limit_line "$REPLY" "$scoped_pct" "$scoped_reset_epoch" "datetime" "$seven_days" "scoped:${scoped_name}"
    done
fi

if show extra && [ "$extra_enabled" = "true" ] && is_number "$extra_pct"; then
    is_number "$extra_decimals" && [ "$extra_decimals" -le 6 ] || extra_decimals=2
    is_number "$extra_used_minor" || extra_used_minor=0
    is_number "$extra_limit_minor" || extra_limit_minor=0
    format_minor "$extra_used_minor" "$extra_decimals"
    extra_used=$REPLY
    format_minor "$extra_limit_minor" "$extra_decimals"
    extra_limit=$REPLY
    case "$extra_currency" in
        USD) extra_symbol='$' ;;
        EUR) extra_symbol='€' ;;
        GBP) extra_symbol='£' ;;
        *)   extra_symbol="${extra_currency} " ;;
    esac

    # Extra usage resets on the first of next month.
    months=(jan feb mar apr may jun jul aug sep oct nov dec)
    if $has_printf_time; then
        printf -v this_month '%(%m)T' "$now"
    else
        this_month=$(date +%m)
    fi
    extra_reset="${months[$(( 10#$this_month % 12 ))]} 1"

    [ -n "$rate_lines" ] && rate_lines+="\n"
    build_bar "$extra_pct" "$bar_width"
    rate_lines+="${white}extra${reset}   ${REPLY}"
    color_for_pct "$extra_pct"
    rate_lines+=" ${REPLY}${extra_symbol}${extra_used}${dim}/${reset}${white}${extra_symbol}${extra_limit}${reset} ${dim}⟳${reset} ${white}${extra_reset}${reset}"
fi

# ── Output ──────────────────────────────────────────────
printf "%b" "$line1"
if [ -n "$rate_lines" ]; then
    [ -n "$line1" ] && printf "\n\n"
    printf "%b" "$rate_lines"
fi

exit 0
