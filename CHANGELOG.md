# Changelog

## 1.1.2

### Fixed

- The installer no longer asks for `bash` on the PATH on Windows, where Git for
  Windows keeps it off the PATH. 1.1.1 refused to install there.
- Windows paths: the folder name was shown without its separators and no git
  branch was found.
- With a `jq` built for Windows, the extra usage line showed the currency code
  instead of its symbol.
- A reset time the API reports as one second before the hour is shown as the
  hour.

### Changed

- Much faster, most of all on Windows, where a refresh took 8 to 10 seconds in
  a large repository: the script now starts a handful of programs instead of
  dozens.
- The git branch and status are reused for 5 seconds (`git_cache_seconds`).
- README: requirements per system and the systems it is tested on.

## 1.1.1

### Fixed

- The installer reported `jq`, `curl` and `git` as missing when started from
  PowerShell or cmd on Windows. It also checks for `bash` there, and suggests
  `winget` or `apt` instead of `brew` where that fits.
- On Linux, a limit without a reset time was shown as resetting at midnight.

### Changed

- The README opens with a real capture of the status line.
- The checks also run on Windows (Git Bash).

## 1.1.0

### Added

- Per-model weekly limits (a `fable` line, for example) when the plan has one,
  read from Anthropic's usage API.
- Claude Code version after the model name.
- Session cost at API prices, as reported by Claude Code.
- Indicators for extended thinking (`✦`) and fast mode (`↯ fast`).
- Git status: commits ahead of and behind the upstream branch and the number
  of changed files.
- The main repository's name when working in a linked git worktree.
- A pace warning (`↗ 140%`) on a limit that is on course to run out before it
  resets.
- Optional segments, off by default: the session name, a marker once the
  conversation passes 200,000 tokens, and a marker on the limit the usage API
  flags as active.
- A configuration file, `~/.claude/statusline.json`, to turn any segment on or
  off, set the bar width and stop calls to the usage API.
- `CLAUDE_STATUSLINE_CONFIG` and `CLAUDE_STATUSLINE_CACHE_DIR` to move the
  configuration file and the cache.

### Changed

- The usage API is now called even when Claude Code supplies the main limits,
  at most every 5 minutes, because the per-model limits and extra usage are
  only available there. Extra usage no longer goes stale during a long session.
- The context percentage is the figure Claude Code reports, and is computed
  from token counts only when that is missing.

### Fixed

- The session duration was never shown on current Claude Code versions.
- Extra usage was always shown in dollars; it now uses the account's currency.

## 1.0.7

First release as `@qodalis/claude-statusline`, identical in behaviour to
`@kamranahmedse/claude-statusline` 1.0.7.
