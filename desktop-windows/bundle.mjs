import { createHash } from "node:crypto";
import { readFileSync, realpathSync, rmSync, existsSync, mkdirSync, writeFileSync } from "node:fs";
import { dirname, join, relative, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assets, deskPath, modules, read } from "../desktop-shell/assets.mjs";

export const root = dirname(fileURLToPath(import.meta.url));
export const config = JSON.parse(read("desktop-shell/electron-builder.win.json"));
export const electronVersion = JSON.parse(read("desktop-shell/package.json")).devDependencies.electron;
export const sha256 = bytes => createHash("sha256").update(bytes).digest("hex");
export const artifacts = [config.nsis.artifactName, config.portable.artifactName];

export function clearGenerated(path) {
  if (!existsSync(path)) return;
  const local = relative(realpathSync(root), realpathSync(path)).replaceAll("\\", "/");
  if (!/^(build\/(app|recall)|artifacts\/check-[\w-]+)$/.test(local) ||
      resolve(root, local) !== resolve(path)) throw new Error("Unsafe output directory");
  rmSync(path, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}

function once(text, anchor, replacement) {
  if (text.split(anchor).length !== 2) throw new Error("Review changed desktop shell integration: " + anchor);
  return text.replace(anchor, () => replacement);
}

// Adapt only the staged copies. Keep the team's renderer, allow-list, loopback
// route checks, stdio framing, per-request timeout, replay and IPC implementation intact.
function bundledBackend() {
  let text = read("desktop-shell/backend.mjs");
  text = once(text, 'import { spawn } from "node:child_process";', 'import sidecar from "./sidecar.cjs";');
  text = once(text, 'import { fileURLToPath } from "node:url";', "");
  const oldLaunch = text.match(/  const env = \{ MOCK_MODE:[\s\S]*?stdio: \["pipe", "pipe", "inherit"\] \}\);/)?.[0];
  if (!oldLaunch) throw new Error("Review changed worker launch");
  text = once(text, oldLaunch, '  const child = sidecar.start("desktop-shell/worker.py");');
  text = once(text, 'label: "Local API"', 'label: "Offline · bundled Recall"');
  // Cold extraction, imports and Recall warm-up precede the sole ready frame.
  // A malformed frame must not promote a worker to the authenticated desk.
  text = once(text, "const key = result.ready ? 0 : result.id;", [
    "const key = result.ready === true ? 0 : result.id;",
    "      if (key === 0 && result.ready !== true) return close();",
  ].join("\n"));
  // #46 also gives the shared worker a cold-start grace period.
  const legacyTimer = "const timer = setTimeout(close, 6000);";
  const coldTimer = "const timer = setTimeout(close, key === 0 ? 30000 : 6000);";
  if (text.includes(legacyTimer) === text.includes(coldTimer)) throw Error("Review backend timing");
  text = once(text, text.includes(coldTimer) ? coldTimer : legacyTimer, coldTimer);
  return once(text, "export async function connectBackend(replay) {", [
    "export async function connectBackend() {",
    "  try { return await connect(false); }",
    "  catch { return connect(true); } // Startup only. Never replay a failed request.",
    "}",
    "async function connect(replay) {",
  ].join("\n"));
}

// Keep these adapters specific to the Windows payload. Each replacement is
// unique and fails the build if the shared source changes underneath it.
export function adaptWindowsViews(app) {
  const patch = (file, before, after) => app.set(file, once(app.get(file), before, after));
  // The controller already refreshes what for valid edits AND validation
  // cues. Don't copy the original pill date back into the review card.
  patch("desktop-shell/desk.mjs", [
    '    // The full proposal\'s "what" may still contain the original date after editing.',
    '    proposal.what = proposal.pill_text.replace(/\\?(.+)?$/, "");',
  ].join("\n"), '    if (proposal.action_type === "schedule_followup" && proposal.what) proposal.pill_text = proposal.what;');

  const css = "desktop/insights.css";
  const dock = ".ins-bar { z-index: 50; }\n.page { padding-bottom: 104px; }";
  patch(css, dock, dock + "\n" + [
    ".ins-root .done-note { bottom: 94px; animation: none; }",
    ".ins-root:has(.done-note) .page { padding-bottom: 166px; }",
  ].join("\n"));
  patch("desktop/insights.mjs", '"Watching · ready"', '"Demo · ready"');
  patch("desktop/builder.mjs", '"Live pill preview"', '"Simulated pill preview"');
  patch("desktop/builder.mjs", '"Pip live preview"', '"Pip simulation preview"');
  const welcome = "desktop/onboarding.mjs";
  patch(welcome, 'export const PRIVACY_LINE = "Password fields & private windows are always skipped · nothing leaves your machine without approval";',
    'export const PRIVACY_LINE = "Simulation only. This preview cannot read apps. Windows Watch has separate controls in Settings.";');
  patch(welcome, 'export const scopeLabel = (n) => "Watching " + n + " app" + (n === 1 ? "" : "s") + " · 100% local";',
    'export const scopeLabel = n => n + " demo app" + (n === 1 ? "" : "s") + " selected";');
  patch(welcome, 'text: "Watching " + n + " app" + (n === 1 ? "" : "s")', 'text: scopeLabel(n)');
  patch(welcome, '"Watch ON · " + s.apps.length + " app" + (s.apps.length === 1 ? "" : "s") : "Watch OFF"',
    '"Demo Watch ON" : "Demo Watch OFF"');
  patch(welcome, '"Pip · Watch "', '"Demo Watch "');
  patch(welcome, '"Step 1 · Choose where Pip may watch"', '"Step 1 · Choose demo apps"');
  patch(welcome, '"Pip only looks where you say"', '"Try Pip with sample data"');
  patch(welcome, '"Pip may watch"', '"Your demo apps"');
  patch(welcome, '"Pip may watch " + a.name : "Pip may not watch " + a.name',
    'a.name + " selected for demo" : a.name + " excluded from demo"');
  patch(welcome, '["100% local", "Passwords skipped", "Ask before acting"]',
    '["Offline demo", "Sample data", "No app access"]');
  patch(welcome, '"Three calm steps. Pip is the shepherd at the bottom — try the real thing while you set it up."',
    '"Try a scripted example. The choices here never turn on Windows Watch."');
}

export function application() {
  assets("Offline replay"); // Verify the exact upstream synthetic case pack.
  const meta = JSON.parse(read("desktop-shell/package.json"));
  const app = new Map([...modules, deskPath, "contracts/schemas.json", "desktop/contract-validate.mjs",
    "desktop/mock-backend.mjs", ...["assets.mjs", "service.mjs", "overlay-preload.cjs", "shell.html",
      "overlay.html"].map(name => "desktop-shell/" + name)].map(file => [file, read(file)]));
  app.set("package.json", JSON.stringify({ name: meta.name, productName: "Pip", version: meta.version,
    description: meta.description, main: "desktop-shell/main.cjs", private: true }));
  app.set("desktop-shell/main.cjs", 'const bindWindows = require("./windows.cjs");\n' +
    once(read("desktop-shell/main.cjs"), "  bindBridge();", "  bindBridge();\n  bindWindows(desk, service.origin);"));
  app.set("desktop-shell/desk-preload.cjs", read("desktop-shell/desk-preload.cjs") + "\n" + read("desktop-windows/controls.cjs"));
  app.set("desktop-shell/backend.mjs", bundledBackend());
  for (const name of ["sidecar.cjs", "windows.cjs"]) app.set("desktop-shell/" + name, read("desktop-windows/" + name));
  for (const name of ["onboarding", "builder", "insights"]) {
    const stem = "desktop/" + name;
    const html = read(stem + ".html");
    const script = html.match(/<script type="module">([\s\S]*?)<\/script>/);
    if (!script) throw new Error("Review preview bootstrap " + name);
    app.set(stem + ".html", once(html, script[0], '<script type="module" src="./' + name + '.boot.mjs"></script>'));
    app.set(stem + ".boot.mjs", script[1]);
    for (const suffix of [".css", ".mjs"]) app.set(stem + suffix, read(stem + suffix));
  }
  adaptWindowsViews(app);
  return app;
}

export function recall(readSource = read) {
  const sources = {
    api: "server events", executor: "runner desk invoice browser_adapter cua_adapter",
    recall: "backtest budget cards dates diary edits engine learning llm notes plain privacy repeat stats suggest trust",
    store: "playbooks", telemetry: "langfuse_client", watch: "windows core axtext offers",
  };
  const upstream = "docs/marble-reference/upstream/";
  const files = ["desktop-shell/worker.py", "backend/__init__.py", upstream + "app/purchase/cases.json"];
  for (const [dir, names] of Object.entries(sources)) {
    for (const name of ["__init__", ...names.split(" ")]) files.push("backend/" + dir + "/" + name + ".py");
  }
  for (const name of ["invoice-follow-up", "purchase-routing", "log-new-orders"]) {
    files.push("backend/recall/routines/" + name + ".json");
  }
  for (const [name, ids] of Object.entries({
    "invoice-follow-up": ["demo-01", "demo-02"], "purchase-routing": ["P-101", "P-102", "P-103", "P-104"],
  })) {
    const path = upstream + "data/" + name;
    files.push(path + "/workflow.json", ...ids.map(id => path + "/rollouts/" + id + ".json"));
  }
  const code = new Map([...files.map(file => [file, readSource(file)]),
    ["watch_worker.py", readSource("desktop-windows/watch_worker.py")]]);
  // #102 added these imports together. Preserve the earlier payload only
  // when the entire group is absent and the engine does not import it.
  const additions = ["checks", "handover", "share"];
  const missing = [];
  for (const name of additions) {
    const file = "backend/recall/" + name + ".py";
    try { code.set(file, readSource(file)); }
    catch (error) {
      if (error.code !== "ENOENT") throw error;
      missing.push(name);
    }
  }
  const engine = code.get("backend/recall/engine.py");
  const imports = engine.match(/^[ \t]*(?:from|import)\s+[^\n(]*(?:\([^)]*\))?/gm) ?? [];
  const required = imports.some(line => line.split(/\W+/).some(word => additions.includes(word)));
  if (missing.length && (required || missing.length !== additions.length)) {
    throw new Error("Incomplete Recall package, missing " + missing.join(", "));
  }
  return code;
}

export function stage(target, files) {
  clearGenerated(target);
  for (const [file, contents] of files) {
    const path = join(target, file);
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(path, contents);
  }
}

export function report() {
  const outputs = artifacts.map(file => {
    const path = join(root, "dist", file);
    const bytes = readFileSync(path);
    const hash = sha256(bytes);
    console.log(path, bytes.length, "bytes · SHA-256", hash);
    return { artifact: file, path: "desktop-windows/dist/" + file, bytes: bytes.length, sha256: hash };
  });
  const result = { platform: "Windows x64", status: "Unsigned local draft", published: false, outputs };
  writeFileSync(join(root, "dist/windows-artifacts.json"), JSON.stringify(result, null, 2) + "\n");
  return result;
}
