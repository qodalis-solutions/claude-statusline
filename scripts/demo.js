#!/usr/bin/env node
// Renders the status line against a throwaway git repository and sample
// session data, and writes the coloured result as an HTML page. The README
// image is a screenshot of that page:
//
//   node scripts/demo.js demo.html
//   chrome --headless --screenshot=.github/demo.png --window-size=860,214 \
//       --force-device-scale-factor=2 --hide-scrollbars demo.html
//
// Makes no network calls: the usage API answer comes from a prepared cache.

const { execFileSync } = require("child_process");
const fs = require("fs");
const os = require("os");
const path = require("path");

const out = process.argv[2];
if (!out) {
  console.error("usage: node scripts/demo.js <output.html>");
  process.exit(1);
}

const work = fs.mkdtempSync(path.join(os.tmpdir(), "statusline-demo-"));
const project = path.join(work, "my-project");
const cache = path.join(work, "cache");
const git = (cwd, ...args) =>
  execFileSync(
    "git",
    ["-c", "user.name=demo", "-c", "user.email=demo@example.com", "-c", "init.defaultBranch=main", ...args],
    { cwd, stdio: "ignore" },
  );

// A repository one commit ahead of its upstream, with three changed files.
git(work, "init", "--bare", "remote.git");
git(work, "clone", path.join(work, "remote.git"), project);
git(project, "checkout", "-b", "main");
fs.writeFileSync(path.join(project, "README.md"), "demo\n");
git(project, "add", ".");
git(project, "commit", "-m", "first");
git(project, "push", "-u", "origin", "main");
fs.writeFileSync(path.join(project, "app.js"), "// app\n");
git(project, "add", ".");
git(project, "commit", "-m", "second");
fs.writeFileSync(path.join(project, "README.md"), "demo, edited\n");
fs.writeFileSync(path.join(project, "notes.txt"), "notes\n");
fs.writeFileSync(path.join(project, "todo.txt"), "todo\n");

const now = Math.floor(Date.now() / 1000);
const day = 86400;
// 73% used a little over half-way through the week projects to about 140%.
const weeklyReset = now + Math.round(7 * day * (1 - 73 / 140));
const iso = (epoch) => new Date(epoch * 1000).toISOString().replace("Z", "+00:00");

fs.mkdirSync(cache);
fs.writeFileSync(
  path.join(cache, "statusline-usage-cache.json"),
  JSON.stringify({
    five_hour: { utilization: 42 },
    seven_day: { utilization: 73 },
    extra_usage: {
      is_enabled: true,
      monthly_limit: 10000,
      used_credits: 2207,
      utilization: 22.07,
      currency: "EUR",
      decimal_places: 2,
    },
    limits: [
      {
        kind: "weekly_scoped",
        percent: 29,
        resets_at: iso(weeklyReset),
        scope: { model: { display_name: "Fable" } },
      },
    ],
  }),
);
fs.writeFileSync(path.join(cache, "statusline-usage-attempt"), `${now}\n`);

const session = {
  model: { display_name: "Fable 5.2" },
  version: "2.1.326",
  cwd: project,
  effort: { level: "high" },
  thinking: { enabled: true },
  cost: { total_cost_usd: 7.12, total_duration_ms: 72 * 60 * 1000 },
  context_window: { context_window_size: 1000000, used_percentage: 25 },
  rate_limits: {
    five_hour: { used_percentage: 42, resets_at: now + 2 * 3600 },
    seven_day: { used_percentage: 73, resets_at: weeklyReset },
  },
};

const ansi = execFileSync("bash", [path.join(__dirname, "..", "bin", "statusline.sh")], {
  input: JSON.stringify(session),
  env: {
    ...process.env,
    HOME: work,
    CLAUDE_STATUSLINE_CACHE_DIR: cache,
    CLAUDE_STATUSLINE_CONFIG: path.join(work, "no-config.json"),
  },
}).toString();

fs.rmSync(work, { recursive: true, force: true });

// The script only emits 24-bit foreground colours, dim and reset.
const escapeHtml = (text) => text.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
let color = null;
let dim = false;
let html = "";
for (const piece of ansi.split(/(\x1b\[[0-9;]*m)/)) {
  const code = /^\x1b\[([0-9;]*)m$/.exec(piece);
  if (!code) {
    if (!piece) continue;
    const style = [color ? `color:${color}` : "", dim ? "opacity:.55" : ""].filter(Boolean).join(";");
    html += style ? `<span style="${style}">${escapeHtml(piece)}</span>` : escapeHtml(piece);
    continue;
  }
  const params = code[1].split(";");
  if (params[0] === "0" || params[0] === "") {
    color = null;
    dim = false;
  } else if (params[0] === "2" && params.length === 1) {
    dim = true;
  } else if (params[0] === "38" && params[1] === "2") {
    color = `rgb(${params[2]},${params[3]},${params[4]})`;
  }
}

fs.writeFileSync(
  out,
  `<!doctype html>
<meta charset="utf-8">
<title>claude-statusline demo</title>
<style>
  html, body { margin: 0; background: #16181d; }
  pre {
    margin: 0;
    padding: 28px 32px;
    color: #dcdcdc;
    font: 15px/1.6 "SF Mono", Menlo, Consolas, "DejaVu Sans Mono", monospace;
  }
</style>
<pre>${html}</pre>
`,
);
console.log(`Wrote ${out}`);
