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

echo "Render from sample input"
reset_at=$(( $(date +%s) + 3600 ))
sample=$(cat <<JSON
{
  "model": { "display_name": "Sample Model" },
  "cwd": "$root",
  "effort": { "level": "high" },
  "context_window": {
    "context_window_size": 200000,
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
rendered=$(printf '%s' "$sample" | HOME="$work" bash "$root/bin/statusline.sh" | sed $'s/\x1b\\[[0-9;]*m//g')
echo "$rendered"
for expected in "Sample Model" "25%" "high" "current" "42%" "weekly" "73%"; do
    grep -qF -- "$expected" <<<"$rendered" || fail "status line is missing '$expected'"
done

echo "Empty input"
[ "$(printf '' | bash "$root/bin/statusline.sh")" = "Claude" ] || fail "empty input should print 'Claude'"

echo "Packed tarball"
tarball=$(cd "$root" && npm pack --silent --pack-destination "$work")
mkdir "$work/unpacked" "$work/home"
tar -xzf "$work/$tarball" -C "$work/unpacked"
for packed in bin/install.js bin/statusline.sh LICENSE README.md package.json; do
    [ -f "$work/unpacked/package/$packed" ] || fail "tarball is missing $packed"
done

echo "Install and uninstall round trip"
mkdir "$work/home/.claude"
echo '{"model":"keep-me"}' > "$work/home/.claude/settings.json"
HOME="$work/home" node "$work/unpacked/package/bin/install.js" >/dev/null
[ -x "$work/home/.claude/statusline.sh" ] || fail "installer did not write an executable statusline.sh"
installed=$(jq -r '.statusLine.command' "$work/home/.claude/settings.json")
[ "$installed" = 'bash "$HOME/.claude/statusline.sh"' ] || fail "installer wrote an unexpected statusLine command: $installed"
[ "$(jq -r '.model' "$work/home/.claude/settings.json")" = "keep-me" ] || fail "installer dropped an existing setting"

HOME="$work/home" node "$work/unpacked/package/bin/install.js" --uninstall >/dev/null
[ ! -e "$work/home/.claude/statusline.sh" ] || fail "uninstall left statusline.sh behind"
[ "$(jq -r '.statusLine // "gone"' "$work/home/.claude/settings.json")" = "gone" ] || fail "uninstall left the statusLine setting"
[ "$(jq -r '.model' "$work/home/.claude/settings.json")" = "keep-me" ] || fail "uninstall dropped an existing setting"

echo "All checks passed"
