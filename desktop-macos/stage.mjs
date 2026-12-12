import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, lstatSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assets, deskPath, modules } from "../desktop-shell/assets.mjs";
import pages from "./runtime/pages.cjs";

export const here = dirname(fileURLToPath(import.meta.url));
export const root = dirname(here);
const upstream = "docs/marble-reference/upstream/";
const shell = ["assets.mjs", "backend.mjs", "service.mjs", "desk-preload.cjs", "overlay-preload.cjs",
  "shell.html", "overlay.html", "worker.py"];
const mac = ["runtime.cjs", "main.cjs", "worker.py", "watch.py", "tray.png", "pages.cjs", "smoke.mjs",
  "access.mjs", "access.css", "preload.cjs"];
const python = {
  api: ["events", "server"],
  store: ["playbooks"],
  telemetry: ["langfuse_client"],
  executor: ["browser_adapter", "cua_adapter", "desk", "invoice", "runner"],
  watch: ["__main__", "core", "cli", "offers", "axtext", "macos"],
  recall: ["backtest", "budget", "cards", "dates", "diary", "edits", "engine", "learning", "llm",
    "notes", "plain", "privacy", "repeat", "stats", "suggest", "trust"],
};
const data = {
  "invoice-follow-up": ["demo-01", "demo-02"],
  "purchase-routing": ["P-101", "P-102", "P-103", "P-104"],
};
const files = new Set([
  ...modules, deskPath, "contracts/schemas.json", "desktop/contract-validate.mjs", "desktop/mock-backend.mjs",
  ...shell.map(name => "desktop-shell/" + name),
  ...pages.modules.map(name => "desktop/" + name),
  ...pages.pages.map(name => "desktop/" + name + ".html"),
  "backend/__init__.py",
  ...Object.entries(python).flatMap(([pkg, names]) => ["__init__", ...names].map(name => "backend/" + pkg + "/" + name + ".py")),
  ...["invoice-follow-up", "log-new-orders", "purchase-routing"].map(n => "backend/recall/routines/" + n + ".json"),
  upstream + "app/purchase/cases.json",
  ...Object.entries(data).flatMap(([name, ids]) => ["workflow", ...ids.map(id => "rollouts/" + id)]
    .map(p => upstream + "data/" + name + "/" + p + ".json")),
]);

export function sourceSHA(explicit) {
  const local = existsSync(join(root, ".git")) &&
    execFileSync("git", ["rev-parse", "HEAD"], { cwd: root, encoding: "utf8" }).trim();
  if (local && explicit && !local.startsWith(explicit)) throw Error("Source SHA does not match HEAD");
  const source = local || explicit;
  if (!/^[a-f0-9]{7,40}$/.test(source || "")) throw Error("For an archive supply --source-sha <source commit>");
  return source;
}
function read(file) {
  if (!lstatSync(file).isFile()) throw Error("Expected an ordinary file: " + file);
  return readFileSync(file, "utf8").replaceAll("\r\n", "\n");
}

// #102 introduced these together. A partial export must fail at build time,
// before the practice shell could conceal a failed Python import with replay.
export function recallAdditions(dir) {
  const modules = ["checks", "handover", "share"];
  const missing = modules.filter(name => !existsSync(join(dir, name + ".py")));
  if (!missing.length) return modules.map(name => "backend/recall/" + name + ".py");
  if (missing.length === modules.length) {
    // The earlier engine uses a local variable called "checks". Inspect imports only.
    const engine = read(join(dir, "engine.py")).replaceAll(/\\\n/g, " ");
    const imports = engine.match(/^[ \t]*(?:from[ \t]+[\w.]+[ \t]+)?import[ \t]+(?:\([^)]*\)|[^\n#]+)/gm) || [];
    const names = new Set(imports.join(" ").match(/\w+/g));
    if (!modules.some(name => names.has(name))) return [];
  }
  throw Error("Incomplete Recall source. Missing " + missing.map(name => name + ".py").join(", "));
}

function replaceOnce(body, pattern, replacement) {
  const after = body.replace(pattern, () => replacement);
  if (body === after) throw Error("Shared shell changed. Review Mac integration: " + pattern);
  return after;
}

// Preserve the shared stdio framing, timeouts, mock-only worker and replay. Only
// change the process launcher in the staged copy. No PATH-searching code ships.
function pinBackend(body) {
  body = replaceOnce(body, 'import { fileURLToPath } from "node:url";',
    'import runtime from "../desktop_macos/runtime.cjs";');
  body = replaceOnce(body, /  const env = \{ MOCK_MODE:[\s\S]*?stdio: \["pipe", "pipe", "inherit"\] \}\);/,
    '  const child = spawn(...runtime.command("desk"));');
  return replaceOnce(body, 'label: "Local API"', 'label: "Offline · Local Recall"');
}

export function payload(source, base) {
  const meta = JSON.parse(read(join(root, "desktop-shell/package.json")));
  if (meta.devDependencies.electron !== "45.7.0") throw Error("Review Electron pin before updating");
  assets("Offline replay"); // Shared upstream synthetic HTML digest guard.
  const entries = new Map();
  const extra = recallAdditions(join(root, "backend/recall"));
  for (const name of [...files, ...extra]) {
    let body = read(join(root, name));
    if (base && (modules.includes(name) || name === deskPath || /^desktop-shell\/(shell|overlay)\.html$/.test(name))) {
      // #38 may supply the previously packaged, unmodified shared UI. Never
      // inherit its main process, binaries, runtime, local data or launchers.
      const candidate = read(join(resolve(base), "Contents/Resources/app", name));
      if (candidate !== body) throw Error("Review #38 baseline drift: " + name);
      body = candidate;
    }
    if (name === "desktop-shell/backend.mjs") body = pinBackend(body);
    if (name === "desktop-shell/desk.mjs") {
      // The shared controller already refreshes "what" for edited and invalid
      // values. Do not overwrite that heading with the original proposal date.
      body = replaceOnce(body, /    \/\/ The full proposal's "what"[^\n]*\n    proposal\.what = [^\n]+;/,
        '    if (proposal.action_type === "schedule_followup" && proposal.what) proposal.pill_text = proposal.what;');
    }
    if (name === "desktop-shell/desk-preload.cjs") body +=
      '\nipcRenderer.on("pip:guide", () => document.querySelector("nav [data-go=guide]")?.click());\n';
    if (name === "desktop-shell/overlay-preload.cjs") body +=
      '\nipcRenderer.on("pip:paint", (_, view) => document.body.classList.toggle("live", view.live === true));\n';
    if (name === "desktop-shell/overlay.css") body +=
      '\n.pip-tools, .live .pip-watch, .live .pip-hint, .live [data-action=accept] {display:none!important}\n';
    if (/^desktop\/\w+\.html$/.test(name)) {
      body = replaceOnce(body, /<script type="module">[\s\S]*?<\/script>/,
        '<script type="module" src="/access.mjs"></script>');
      body = replaceOnce(body, "</head>", '<link rel="stylesheet" href="/access.css">\n</head>');
      body = replaceOnce(body, /<noscript>/, read(join(here, "runtime/access.html")) + "\n  <noscript>");
    }
    if (name === "desktop/onboarding.mjs") {
      body = replaceOnce(body, /export const PRIVACY_LINE = .*;/,
        'export const PRIVACY_LINE = "Simulation only · No real app access. Mac Watch has separate controls above.";');
      body = replaceOnce(body, /export const scopeLabel = .*;/,
        'export const scopeLabel = n => n + " demo app" + (n === 1 ? "" : "s") + " selected";');
    }
    if (name === "desktop/insights.mjs") body = replaceOnce(body, '"Watching · ready"', '"Demo · ready"');
    entries.set(name, Buffer.from(body));
  }
  for (const name of mac) {
    const file = join(here, "runtime", name);
    entries.set("desktop_macos/" + name, name.endsWith(".png") ? readFileSync(file) : Buffer.from(read(file)));
  }
  entries.set("package.json", Buffer.from(JSON.stringify({
    name: "pip-companion", type: "module", productName: "Pip", version: meta.version, main: "desktop_macos/main.cjs", source,
  }, null, 2) + "\n"));
  return entries;
}
export function stage(target, source, base) {
  const manifest = {};
  for (const [file, body] of payload(source, base)) {
    const path = join(target, file);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, body, { flag: "wx" });
    manifest[file] = createHash("sha256").update(body).digest("hex");
  }
  return manifest;
}
