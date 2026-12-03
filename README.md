# @qodalis/claude-statusline

A status line for [Claude Code](https://claude.com/claude-code) that shows the
model, how full the context window is, where you are working and how much of
your rate limits you have used.

![demo](./.github/demo.png)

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

Restart Claude Code to see it. Run the same command again to update to the
latest version.

## What it shows

```
Fable 5.2 │ ✍️ 25% │ my-project (main*) │ ⏱ 1h12m │ ● high

current ●●●●○○○○○○  42% ⟳ 2:00pm
weekly  ●●●●●●●○○○  73% ⟳ dec 9, 9:00am
extra   ●○○○○○○○○○ $22.07/$100.00 ⟳ jan 1
```

| Part                | Meaning                                                                    |
| ------------------- | -------------------------------------------------------------------------- |
| `Fable 5.2`         | The model the session is using                                             |
| `✍️ 25%`            | Share of the context window in use                                         |
| `my-project (main*)` | Current folder and git branch; `*` marks uncommitted changes               |
| `⚡`                | Shown before the folder when Claude Code runs with `--dangerously-skip-permissions` |
| `⏱ 1h12m`           | How long the session has been running                                      |
| `● high`            | The effort level, read live from the session                               |
| `current`           | Usage of the 5-hour rate limit and when it resets                          |
| `weekly`            | Usage of the 7-day rate limit and when it resets                           |
| `extra`             | Extra-usage credits spent this month, shown only when extra usage is on    |

Percentages turn orange at 50%, yellow at 70% and red at 90%.

## Requirements

- [jq](https://jqlang.github.io/jq/) to read the session data
- curl to fetch rate limits when Claude Code does not supply them
- git for the branch name
- Node.js 18 or later, only to run the installer

On macOS:

```bash
brew install jq
```

## Rate limits and your credentials

Claude Code passes the rate limits to the status line, and the script uses
those. When they are missing, it reads your Claude Code OAuth token (from
`CLAUDE_CODE_OAUTH_TOKEN`, the macOS Keychain, `~/.claude/.credentials.json` or
`secret-tool` on Linux) and asks `https://api.anthropic.com/api/oauth/usage`
for them. The token is sent to Anthropic's API and nowhere else. The answer is
cached in `/tmp/claude/statusline-usage-cache.json` for 60 seconds.

## Uninstall

```bash
npx @qodalis/claude-statusline --uninstall
```

If the installer backed up a previous status line, this restores it. Otherwise
it removes the script and the `statusLine` setting.

## Development

The package is two files: `bin/statusline.sh`, the script Claude Code runs, and
`bin/install.js`, the installer.

```bash
git clone https://github.com/qodalis-solutions/claude-statusline.git
cd claude-statusline
npm test
```

`npm test` needs no dependencies and makes no network calls. It checks the
syntax of both files, renders a status line from sample input, and installs and
uninstalls the packed tarball in a throwaway home directory.

To try a change in your own Claude Code, point the status line at your working
copy:

```bash
ln -sf "$PWD/bin/statusline.sh" ~/.claude/statusline.sh
```

Claude Code pipes the session data to the script as JSON on stdin and shows
whatever it prints. See the
[status line documentation](https://code.claude.com/docs/en/statusline) for the
fields available.

## Releasing

Publishing runs from GitHub Actions on every push to `main`. It publishes to
npm when the version in `package.json` is not on npm yet, so a release is a
version bump merged to `main`. Pull requests and other branches run `npm test`
on Linux and macOS.

## Credits

Forked from [nilbuild/claude-statusline](https://github.com/nilbuild/claude-statusline)
by Kamran Ahmed.

## License

MIT
