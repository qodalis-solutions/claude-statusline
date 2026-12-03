#!/usr/bin/env bash
# Checks the package the way a user meets it: syntax, a rendered status line
# from sample input, and an install/uninstall round trip from the packed
# tarball into a throwaway HOME. Makes no network calls.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

echo "Syntax"
bash -n "$root/bin/statusline.sh"
node --check "$root/bin/install.js"
node --check "$root/scripts/demo.js"

echo "Render from sample input"
reset_at=$(( $(date +%s) + 3600 ))
sample=$(cat <<JSON
{
  "model": { "display_name": "Sample Model" },
  "cwd": "$root",
  "effort": { "level": "high" },
  "cost": { "total_duration_ms": 4320000 },
  "context_window": {
    "context_window_size": 200000,
    "used_percentage": 61,
    "current_usage": {
      "input_tokens": 20000,
      "cache_creation_input_tokens": 10000,
      "cache_read_input_tokens": 20000
    }
  },
  "rate_limits": {
    "five_hour": { "used_percentage": 42, "resets_at": $reset_at },
    "seven_day": { "used_percentage": 73, "resets_at": $reset_at }
  }
}
JSON
)
# A fresh cache and attempt marker in a private cache directory keep the
# script away from the real usage API and from this machine's own cache.
cache="$work/cache"
config="$work/statusline.json"
mkdir "$cache"
render() {
    printf '%s' "$sample" | HOME="$work" CLAUDE_STATUSLINE_CACHE_DIR="$cache" CLAUDE_STATUSLINE_CONFIG="$config" \
        bash "$root/bin/statusline.sh" | sed $'s/\x1b\\[[0-9;]*m//g'
}
expect() {
    grep -qF -- "$2" <<<"$1" || fail "status line is missing '$2'"
}
reject() {
    ! grep -qF -- "$2" <<<"$1" || fail "status line should not contain '$2'"
}

echo '{"five_hour":{"utilization":99},"seven_day":{"utilization":99},"limits":[]}' > "$cache/statusline-usage-cache.json"
date +%s > "$cache/statusline-usage-attempt"
rendered=$(render)
echo "$rendered"
for expected in "Sample Model" "61%" "1h12m" "high" "current" "42%" "weekly" "73%"; do
    expect "$rendered" "$expected"
done
[ "$(grep -c . <<<"$rendered")" = "3" ] || fail "a plan without per-model limits or extra usage should render three lines"

echo "Per-model weekly limit and extra usage from the usage API"
cat > "$cache/statusline-usage-cache.json" <<JSON
{
  "five_hour": { "utilization": 99 },
  "seven_day": { "utilization": 99 },
  "extra_usage": { "is_enabled": true, "monthly_limit": 10000, "used_credits": 1250, "utilization": 12.5, "currency": "EUR", "decimal_places": 2 },
  "limits": [
    { "kind": "session", "percent": 99, "scope": null },
    { "kind": "weekly_all", "percent": 99, "scope": null },
    {
      "kind": "weekly_scoped",
      "percent": 58,
      "resets_at": "2030-01-15T12:00:00.123456+00:00",
      "scope": { "model": { "id": null, "display_name": "Fable" }, "surface": null }
    }
  ]
}
JSON
rendered=$(render)
echo "$rendered"
for expected in "current" "42%" "weekly" "73%" "fable" "58%" "jan 15" "€12.50/€100.00"; do
    expect "$rendered" "$expected"
done
grep -q "99%" <<<"$rendered" && fail "limits passed by Claude Code must win over the usage API"

echo "Fallbacks when Claude Code passes less: no limits, context percentage or duration"
full_sample="$sample"
sample=$(jq 'del(.rate_limits, .context_window.used_percentage, .cost)' <<<"$full_sample")
rendered=$(render)
sample="$full_sample"
echo "$rendered"
expect "$rendered" "25%"
grep -q "⏱" <<<"$rendered" && fail "no duration should be shown when none is known"
[ "$(grep -c "99%" <<<"$rendered")" = "2" ] || fail "without limits on stdin, the 5-hour and 7-day limits should come from the usage API"
reject "$(grep "99%" <<<"$rendered")" "⟳"
expect "$rendered" "58%"

echo "Extra usage in a currency without a known symbol"
jq '.extra_usage.currency = "CHF" | .extra_usage.decimal_places = 0 | .extra_usage.used_credits = 12 | .extra_usage.monthly_limit = 100' \
    "$cache/statusline-usage-cache.json" > "$cache/chf.json" && mv "$cache/chf.json" "$cache/statusline-usage-cache.json"
date +%s > "$cache/statusline-usage-attempt"
rendered=$(render)
expect "$rendered" "CHF 12/CHF 100"

echo "Version, cost, indicators and pace"
full_sample="$sample"
near_reset=$(( $(date +%s) + 4 * 3600 ))
sample=$(jq --argjson reset "$near_reset" '
    .version = "9.8.7"
    | .cost.total_cost_usd = 7.116
    | .thinking = { enabled: true }
    | .fast_mode = true
    | .exceeds_200k_tokens = true
    | .session_name = "Billing \\n refactor"
    | .rate_limits.five_hour = { used_percentage: 80, resets_at: $reset }' <<<"$full_sample")
rendered=$(render)
echo "$rendered"
for expected in "Sample Model v9.8.7" '$7.12' "● high ✦ ↯ fast"; do
    expect "$rendered" "$expected"
done
# 80% used one hour into a five-hour window projects to 400%, give or take
# the seconds this check takes to run.
grep -qE "current .* 80% .*↗ (39[0-9]|400)%" <<<"$rendered" || fail "a limit that is running out should carry a pace note near 400%"
reject "$rendered" "Billing"
reject "$rendered" "▲200k"
reject "$rendered" "◂"
[ "$(grep -c "↗" <<<"$rendered")" = "1" ] || fail "only the limit that is running out should carry a pace note"

echo "Configuration file"
cat > "$config" <<JSON
{
  "segments": {
    "session_name": true, "active_limit": true, "context_200k": true,
    "cost": false, "version": false, "thinking": false, "pace": false, "extra": false, "weekly": false
  },
  "bar_width": 5
}
JSON
rendered=$(render)
echo "$rendered"
for expected in "“Billing n refactor”" "▲200k" "↯ fast" "current ●●●●○  80%" "fable   ●●○○○  58%"; do
    expect "$rendered" "$expected"
done
for hidden in "v9.8.7" '$7.12' "✦" "↗" "weekly" "extra"; do
    reject "$rendered" "$hidden"
done
[ "$(grep -c "◂" <<<"$rendered")" = "0" ] || fail "no limit is flagged active in this fixture"
jq '.limits[2].is_active = true' "$cache/statusline-usage-cache.json" > "$cache/active.json" && mv "$cache/active.json" "$cache/statusline-usage-cache.json"
date +%s > "$cache/statusline-usage-attempt"
rendered=$(render)
grep -q "fable .*◂" <<<"$rendered" || fail "the limit flagged active should carry the marker"
[ "$(grep -c "◂" <<<"$rendered")" = "1" ] || fail "only the active limit should carry the marker"

echo "Usage API turned off"
echo '{ "usage_api": false }' > "$config"
rm "$cache/statusline-usage-attempt"
rendered=$(render)
reject "$rendered" "fable"
reject "$rendered" "extra"
expect "$rendered" "80%"
[ ! -e "$cache/statusline-usage-attempt" ] || fail "the usage API must not be called when it is turned off"
date +%s > "$cache/statusline-usage-attempt"

echo "A broken configuration file falls back to the defaults"
echo '{ not json' > "$config"
rendered=$(render)
expect "$rendered" "v9.8.7"
expect "$rendered" "fable"
rm "$config"
sample="$full_sample"

echo "Git status and worktrees"
git_do() {
    git -c user.name=check -c user.email=check@example.com -c init.defaultBranch=main "$@" >/dev/null 2>&1
}
git_do init --bare "$work/remote.git"
git_do clone "$work/remote.git" "$work/project"
(
    cd "$work/project"
    git_do checkout -b main
    echo one > one.txt && git_do add . && git_do commit -m one && git_do push -u origin main
    echo two > two.txt && git_do add . && git_do commit -m two
    echo three > three.txt
    echo changed > one.txt
    git_do worktree add -b side "$work/side-tree"
)
sample=$(jq --arg cwd "$work/project" '.cwd = $cwd' <<<"$full_sample")
rendered=$(render)
echo "$rendered" | head -1
expect "$rendered" "project (main ↑1 ~2)"
sample=$(jq --arg cwd "$work/side-tree" '.cwd = $cwd' <<<"$full_sample")
rendered=$(render)
echo "$rendered" | head -1
expect "$rendered" "project ▸ side-tree (side)"
echo '{ "segments": { "git_status": false, "worktree": false } }' > "$config"
sample=$(jq --arg cwd "$work/project" '.cwd = $cwd' <<<"$full_sample")
rendered=$(render)
expect "$rendered" "project (main*)"
rm "$config"

echo "Git status is cached for a few seconds"
echo four > "$work/project/four.txt"
rendered=$(render)
expect "$rendered" "project (main ↑1 ~2)"
echo '{ "git_cache_seconds": 0 }' > "$config"
rendered=$(render)
expect "$rendered" "project (main ↑1 ~3)"
rm "$config"

echo "A jq that ends its lines with a carriage return, as on Windows"
mkdir "$work/crlf-bin"
real_jq=$(command -v jq)
cat > "$work/crlf-bin/jq" <<SHIM
#!/bin/bash
"$real_jq" "\$@" | sed $'s/\$/\\r/'
exit "\${PIPESTATUS[0]}"
SHIM
chmod +x "$work/crlf-bin/jq"
echo '{ "segments": { "active_limit": true } }' > "$config"
rendered=$(PATH="$work/crlf-bin:$PATH" render)
echo "$rendered"
for expected in "Sample Model │" "● high" "42%" "CHF 12/CHF 100 " "jan 15"; do
    expect "$rendered" "$expected"
done
grep -q "fable .*◂" <<<"$rendered" || fail "the active limit marker should survive carriage returns"
reject "$rendered" $'\r'
rm "$config"

echo "Windows paths"
sample=$(jq '.cwd = "C:\\Users\\someone\\Work\\my-project"' <<<"$full_sample")
rendered=$(render)
echo "$rendered" | head -1
expect "$rendered" "│ my-project │"
sample="$full_sample"

echo "Empty input"
[ "$(printf '' | CLAUDE_STATUSLINE_CACHE_DIR="$cache" bash "$root/bin/statusline.sh")" = "Claude" ] || fail "empty input should print 'Claude'"

echo "Packed tarball"
tarball=$(cd "$root" && npm pack --silent --pack-destination "$work")
mkdir "$work/unpacked" "$work/home"
tar -xzf "$work/$tarball" -C "$work/unpacked"
for packed in bin/install.js bin/statusline.sh LICENSE README.md CHANGELOG.md package.json; do
    [ -f "$work/unpacked/package/$packed" ] || fail "tarball is missing $packed"
done

echo "Manifest is already in the form npm publishes"
# npm rewrites entries it considers malformed (a bin path starting with ./,
# for one) and only warns, so what gets published differs from this file.
mkdir "$work/manifest"
cp "$root/package.json" "$work/manifest/package.json"
(cd "$work/manifest" && npm pkg fix >/dev/null 2>&1)
if ! diff <(jq -S . "$root/package.json") <(jq -S . "$work/manifest/package.json") >&2; then
    fail "npm would rewrite package.json on publish; run 'npm pkg fix'"
fi

echo "Install and uninstall round trip through the bin entry"
mkdir "$work/home/.claude" "$work/prefix"
echo '{"model":"keep-me"}' > "$work/home/.claude/settings.json"
npm install --silent --no-audit --no-fund --prefix "$work/prefix" "$work/$tarball"
installer="$work/prefix/node_modules/.bin/claude-statusline"
[ -x "$installer" ] || fail "the installed package exposes no claude-statusline command"

HOME="$work/home" USERPROFILE="$work/home" "$installer" >/dev/null
[ -x "$work/home/.claude/statusline.sh" ] || fail "installer did not write an executable statusline.sh"
installed=$(jq -r '.statusLine.command' "$work/home/.claude/settings.json")
[ "$installed" = 'bash "$HOME/.claude/statusline.sh"' ] || fail "installer wrote an unexpected statusLine command: $installed"
[ "$(jq -r '.model' "$work/home/.claude/settings.json")" = "keep-me" ] || fail "installer dropped an existing setting"

HOME="$work/home" USERPROFILE="$work/home" "$installer" --uninstall >/dev/null
[ ! -e "$work/home/.claude/statusline.sh" ] || fail "uninstall left statusline.sh behind"
[ "$(jq -r '.statusLine // "gone"' "$work/home/.claude/settings.json")" = "gone" ] || fail "uninstall left the statusLine setting"
[ "$(jq -r '.model' "$work/home/.claude/settings.json")" = "keep-me" ] || fail "uninstall dropped an existing setting"

echo "All checks passed"
