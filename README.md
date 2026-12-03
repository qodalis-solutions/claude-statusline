# @qodalis/claude-statusline

[![Build & Test](https://github.com/qodalis-solutions/claude-statusline/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/qodalis-solutions/claude-statusline/actions/workflows/build.yml)
[![npm](https://img.shields.io/npm/v/@qodalis/claude-statusline)](https://www.npmjs.com/package/@qodalis/claude-statusline)

A status line for [Claude Code](https://claude.com/claude-code) that shows the
model, how full the context window is, where you are working, what the session
has cost and how much of your rate limits you have used, including limits that
apply to a single model. Every part can be turned on or off.

![The status line: model, version, context, folder and git status, duration, cost and effort on the first line, then the current, weekly, per-model and extra usage limits as coloured bars](./.github/demo.png)

## Contents

- [Install](#install)
- [Requirements](#requirements)
- [What it shows](#what-it-shows)
- [Configuration](#configuration)
- [Rate limits and your credentials](#rate-limits-and-your-credentials)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)
- [Development](#development)
- [Releasing](#releasing)

## Install

```bash
npx @qodalis/claude-statusline
```

The installer:

1. checks that `jq`, `curl` and `git` are available,
2. backs up an existing `~/.claude/statusline.sh` to `statusline.sh.bak`,
3. copies the status line script to `~/.claude/statusline.sh`,
4. sets `statusLine` in `~/.claude/settings.json`, leaving every other setting
   as it was.

On Windows the folder is `%USERPROFILE%\.claude`.

Restart Claude Code to see it.

To update, run the same command again. Your configuration file is never
touched. The backup is overwritten on every run, so after an update it holds
the version you had before.

## Requirements

The status line needs `jq`, `curl` and `git`; the installer also needs Node.js
18 or later. Install whatever is missing for your system, then run the
[install](#install) command.

### macOS

```bash
brew install jq
```

`curl` and `git` come with the Xcode command line tools
(`xcode-select --install`).

### Linux

```bash
sudo apt install jq curl git      # Debian, Ubuntu
sudo dnf install jq curl git      # Fedora
```

### Windows

```powershell
winget install Git.Git
winget install jqlang.jq
```

Open a new terminal afterwards so the tools are found. `curl` is part of
Windows. Claude Code runs the status line with the Git Bash that comes with
Git for Windows; you can run the installer from PowerShell, cmd or Git Bash.

### Tested on

| System | Shell | Status |
| --- | --- | --- |
| macOS | bash 3.2, the system shell | ✅ |
| Linux (Ubuntu) | bash 5 | ✅ |
| Windows | Git Bash, bash 5; installer from PowerShell | ✅ |

The same checks run on all three systems for every change; see
[Development](#development).

## What it shows

Each part is a segment with a name. The name is what you use in the
[configuration](#configuration) to turn the part on or off.

### First line

| Example | Meaning | Segment | Default |
| --- | --- | --- | --- |
| `Fable 5.2` | The model the session is using | `model` | on |
| `v2.1.326` | The Claude Code version | `version` | on |
| `✍️ 25%` | Share of the context window in use | `context` | on |
| `▲200k` | Added after the percentage once the conversation passes 200,000 tokens | `context_200k` | off |
| `my-project` | The current folder. `⚡` in front of it means Claude Code runs with `--dangerously-skip-permissions` | `directory` | on |
| `main-repo ▸ my-project` | In a linked git worktree, the main repository is named first | `worktree` | on |
| `(main)` | The git branch | `git` | on |
| `↑1 ↓2 ~3` | Commits ahead of and behind the upstream branch, and the number of changed files. When off, `*` marks uncommitted changes | `git_status` | on |
| `“name”` | The session name, when the session has one, cut to 30 characters | `session_name` | off |
| `⏱ 1h12m` | How long the session has been running | `duration` | on |
| `$7.12` | What the session would have cost at API prices | `cost` | on |
| `● high` | The effort level, read live from the session | `effort` | on |
| `✦` | Extended thinking is on | `thinking` | on |
| `↯ fast` | Fast mode is on | `fast_mode` | on |

The session cost is the estimate Claude Code reports. It is always in US
dollars, and on a subscription plan it is not an amount you are charged.

### Limit lines

| Example | Meaning | Segment | Default |
| --- | --- | --- | --- |
| `current` | Usage of the 5-hour rate limit and when it resets | `current` | on |
| `weekly` | Usage of the 7-day rate limit and when it resets | `weekly` | on |
| `fable` | Usage of a weekly limit that applies to one model. Shown only when your plan has such a limit; the label is the model's name | `model_limits` | on |
| `extra` | Extra-usage credits spent this month against your monthly limit, in your account's currency. Shown only when extra usage is enabled on the account | `extra` | on |
| `↗ 140%` | Pace warning: at the rate so far, usage would reach 140% by the reset, so the limit will run out first | `pace` | on |
| `◂` | Marks the limit that the usage API flags as active | `active_limit` | off |

Percentages and bars turn orange at 50%, yellow at 70% and red at 90%.

The pace warning appears only when the projection reaches 100%, at least 10% of
the limit is used and a tenth of the window has passed (30 minutes for the
5-hour limit, about 17 hours for the weekly ones). It assumes you keep going at
the same rate around the clock, so early in a week it reads high.

## Configuration

Without a configuration file, every segment marked "on" above is shown. To
change that, create `~/.claude/statusline.json`:

```json
{
  "segments": {
    "cost": false,
    "version": false,
    "session_name": true
  },
  "bar_width": 10,
  "usage_api": true,
  "git_cache_seconds": 5
}
```

| Key | Meaning | Default |
| --- | --- | --- |
| `segments` | `true` or `false` per segment, using the names in the tables above. Segments you leave out keep their default | all defaults |
| `bar_width` | Number of dots in the limit bars, from 4 to 40 | `10` |
| `usage_api` | `false` stops every call to Anthropic's usage API. The per-model limits and extra usage then disappear, and the main limits show only when Claude Code supplies them | `true` |
| `git_cache_seconds` | How long the git branch and status are reused before `git status` runs again. `0` runs it on every refresh | `5` |

The file is read on every refresh, so changes apply without restarting Claude
Code. A file that is not valid JSON is ignored and the defaults are used.

Some examples:

```json
{ "segments": { "current": false, "weekly": false, "model_limits": false, "extra": false } }
```

shows the first line only.

```json
{ "segments": { "git_status": false, "worktree": false, "thinking": false, "cost": false, "version": false } }
```

gives the first line a shorter form: model, context, folder and branch,
duration and effort.

Two environment variables change where files live:

| Variable | Meaning | Default |
| --- | --- | --- |
| `CLAUDE_STATUSLINE_CONFIG` | Path of the configuration file | `~/.claude/statusline.json` |
| `CLAUDE_STATUSLINE_CACHE_DIR` | Folder for the cached usage API answer | `/tmp/claude` |

## Rate limits and your credentials

Claude Code passes the 5-hour and 7-day limits to the status line, and the
script uses those. Per-model weekly limits and extra usage are not passed, so
the script reads your Claude Code OAuth token (from `CLAUDE_CODE_OAUTH_TOKEN`,
the macOS Keychain, `~/.claude/.credentials.json` or `secret-tool` on Linux)
and asks `https://api.anthropic.com/api/oauth/usage` for them. The same answer
fills in the 5-hour and 7-day limits when Claude Code does not supply them. The
token is sent to Anthropic's API and nowhere else.

The answer is cached in `/tmp/claude/statusline-usage-cache.json` and refreshed
at most every 5 minutes, or every minute while Claude Code is not supplying the
main limits. A per-model limit or the extra-usage figure can therefore lag by
up to 5 minutes.

Set `"usage_api": false` in the configuration to make no such calls at all.

## Troubleshooting

**No limit lines.** Claude Code supplies the main limits only on subscription
plans and only after the first response in a session. Before that they come
from the usage API, which needs `curl` and a logged-in Claude Code.

**No per-model or extra line.** They appear only when your plan has a
per-model weekly limit or extra usage enabled, and only when the usage API can
be reached. Check that `usage_api` is not `false`.

**The status line is blank or shows only `Claude`.** Run it by hand to see the
error:

```bash
echo '{"model":{"display_name":"Test"}}' | bash ~/.claude/statusline.sh
```

**A change to the configuration has no effect.** Check that the file is valid
JSON with `jq . ~/.claude/statusline.json`; a file that does not parse is
ignored.

**The status line feels slow.** Almost all of the time goes to `git status`,
which takes seconds in a very large repository or one with many submodules,
more so on Windows. Its result is reused for 5 seconds; raise
`git_cache_seconds` to run it less often, or turn the `git` segment off to
skip git altogether.

**The branch or the changed-file count is a few seconds behind.** That is the
git cache; set `git_cache_seconds` to `0` to turn it off.

## Uninstall

```bash
npx @qodalis/claude-statusline --uninstall
```

If a backup from an earlier install exists, this restores it. Otherwise it
removes the script and the `statusLine` setting. Your configuration file, if
you created one, is left in place; delete `~/.claude/statusline.json` yourself.

## Development

The package is two files: `bin/statusline.sh`, the script Claude Code runs, and
`bin/install.js`, the installer.

```bash
git clone https://github.com/qodalis-solutions/claude-statusline.git
cd claude-statusline
npm test
```

`npm test` needs no dependencies beyond the requirements above and makes no
network calls. It checks the syntax of both files, renders status lines from
sample input (every segment, the configuration file, the usage API fallback,
git status and worktrees in a throwaway repository), and installs and
uninstalls the packed tarball in a throwaway home directory.

GitHub Actions runs these checks on Linux, macOS and Windows for every pull
request and on `main`, and on Windows also installs and uninstalls from PowerShell.
GitHub's macOS runners are sometimes unavailable for long stretches, so the
macOS job is allowed to fail without failing the build.

The script has to run on bash 3.2, which is what macOS ships, and it starts as
few programs as it can because starting one is slow on Windows: helpers return
their result in `$REPLY` instead of printing it, and each JSON document is read
with a single `jq` call.

To try a change in your own Claude Code, copy your working copy over the
installed script:

```bash
cp bin/statusline.sh ~/.claude/statusline.sh
```

The image at the top of this page is real output. `scripts/demo.js` runs the
script against a throwaway git repository and sample session data and writes
the coloured result as an HTML page, which is then captured with headless
Chrome:

```bash
node scripts/demo.js demo.html
chrome --headless --screenshot=.github/demo.png --window-size=860,214 \
    --force-device-scale-factor=2 --hide-scrollbars demo.html
```

Claude Code pipes the session data to the script as JSON on stdin and shows
whatever it prints. See the
[status line documentation](https://code.claude.com/docs/en/statusline) for the
fields available.

## Releasing

Publishing runs from GitHub Actions on every push to `main`. It publishes to
npm when the version in `package.json` is not on npm yet, so a release is a
version bump merged to `main`, with an entry in [CHANGELOG.md](CHANGELOG.md).

## Credits

Forked from [nilbuild/claude-statusline](https://github.com/nilbuild/claude-statusline)
by Kamran Ahmed.

## License

MIT
