// Visible smoke test of the built ZIP on a Mac. It opens Pip windows and takes focus:
// run it only on a desktop nobody is using. Not part of verify-replay.mjs.
//   node desktop-macos/smoke.mjs [--dir <empty temp folder>] [--keep]
// 1. Extracts dist/Pip-macOS-<arch>.zip into a fresh folder and checks the signature.
// 2. Plain launch: the extracted binary with only HOME and PATH=/usr/bin:/bin, ~8 s, then quit.
// 3. Driven run (needs desktop-shell dev dependencies for playwright-core): setup, Watch off
//    by default, INV-204 edited date, one approval, Simulated receipt, Undo; INV-118 Keep draft.
// The app always gets a throwaway --user-data-dir, never your real profile.
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readdirSync, realpathSync, rmSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as delay } from "node:timers/promises";
import { exeName, here, names, shell } from "./bundle.mjs";

if (process.platform !== "darwin") throw new Error("Run the smoke test on a Mac.");
const argv = process.argv.slice(2);
const keep = argv.includes("--keep");
const dirArg = argv.includes("--dir") ? resolve(argv[argv.indexOf("--dir") + 1]) : null;
const zip = join(here, "dist", names(process.arch).zip);
if (!existsSync(zip)) throw new Error("Missing " + zip + ". Run node desktop-macos/build-replay.mjs first.");

let root;
if (dirArg) {
  mkdirSync(dirArg, { recursive: true });
  if (readdirSync(dirArg).length) throw new Error("--dir must be empty: " + dirArg);
  root = dirArg;
} else root = mkdtempSync(join(tmpdir(), "pip-smoke-"));
// macOS temp folders sit behind a symlink (/var -> /private/var); the app reports its real path.
root = realpathSync(root);
const results = [];
const step = (name, ok, note = "") => {
  results.push({ name, ok });
  console.log((ok ? "PASS " : "FAIL ") + name + (note ? " - " + note : ""));
};

try {
  execFileSync("ditto", ["-x", "-k", zip, join(root, "extracted")]);
  const appPath = join(root, "extracted", "Pip.app");
  const exe = join(appPath, "Contents/MacOS", exeName);
  execFileSync("codesign", ["--verify", "--deep", "--strict", appPath]);
  step("extract ZIP to a fresh folder, codesign --verify --deep --strict", true, appPath);

  // ---- Plain launch, no Node or Python on PATH ----
  {
    const profile = mkdtempSync(join(root, "profile-plain-"));
    const env = { HOME: process.env.HOME, PATH: "/usr/bin:/bin" };
    assert.throws(() => execFileSync("/usr/bin/which", ["node"], { env, stdio: "ignore" }));
    const child = spawn(exe, ["--user-data-dir=" + profile], { env, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    child.stdout.on("data", d => { output += d; });
    child.stderr.on("data", d => { output += d; });
    let exited = null;
    child.on("exit", (code, signal) => { exited = { code, signal }; });
    await delay(8000);
    const alive = exited === null;
    const crash = /FATAL|Could not start|Unable to find helper|crash|Segmentation|Abort/i.test(output);
    child.kill("SIGTERM");
    for (let i = 0; i < 50 && exited === null; i++) await delay(100);
    if (exited === null) child.kill("SIGKILL");
    console.log("---- app output (8 s) ----\n" + (output.trim() || "(empty)") + "\n--------------------------");
    step("plain launch (env: HOME + PATH=/usr/bin:/bin) stays up 8 s, no crash in output", alive && !crash,
      alive ? "pid " + child.pid + " quit with SIGTERM" : "exited early " + JSON.stringify(exited));
  }

  // ---- Driven run ----
  let electron;
  try { ({ _electron: electron } = createRequire(join(shell, "package.json"))("playwright-core")); } catch { /* optional */ }
  if (!electron) {
    console.log("SKIP driven run: run `cd desktop-shell && npm ci --prefer-offline` for playwright-core.");
  } else {
    await driven(electron, exe, root, "INV-204", flow204);
    await driven(electron, exe, root, "INV-118", flow118);
  }
} finally {
  if (keep) console.log("Kept " + root);
  else rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
const failed = results.filter(r => !r.ok);
console.log("\n" + (results.length - failed.length) + " passed, " + failed.length + " failed");
if (failed.length) process.exit(1);

async function driven(electron, exe, root, label, flow) {
  const profile = mkdtempSync(join(root, "profile-" + label + "-"));
  const env = { HOME: process.env.HOME, PATH: "/usr/bin:/bin", TMPDIR: profile + "/" };
  let app;
  const errors = [];
  try {
    app = await electron.launch({ executablePath: exe, args: ["--user-data-dir=" + profile], env, cwd: root, timeout: 25000 });
    const info = await app.evaluate(({ app }) => ({
      packaged: app.isPackaged, program: process.execPath, mock: process.env.MOCK_MODE, path: process.env.PATH,
      privateConfig: Object.keys(process.env).some(k => /TOKEN|SECRET|API_KEY|LANGFUSE|OPENAI/i.test(k)),
    }));
    assert.deepEqual(info, { packaged: true, program: exe, mock: "true", path: env.PATH, privateConfig: false });
    step(label + ": packaged app, MOCK_MODE=true, PATH=/usr/bin:/bin, no private config", true);
    const attach = page => {
      page.setDefaultTimeout(8000);
      page.on("pageerror", e => errors.push(e.message));
    };
    app.on("window", attach);
    for (const page of app.windows()) attach(page);
    await app.firstWindow();
    if (app.windows().length < 2) await app.waitForEvent("window", { timeout: 8000 });
    for (const page of app.windows()) await page.waitForURL(/\/(desk|overlay)\.html$/);
    const desk = app.windows().find(page => page.url().endsWith("/desk.html"));
    const overlay = app.windows().find(page => page.url().endsWith("/overlay.html"));
    const requests = [];
    desk.on("request", r => {
      if (r.method() === "POST") requests.push({ path: new URL(r.url()).pathname, body: r.postDataJSON() });
    });
    const mode = value => overlay.locator('.pip-dock[data-mode="' + value + '"]').waitFor({ state: "attached" });
    await mode("off");
    await desk.locator("#welcome").waitFor();
    await focus(app);
    await flow({ app, desk, overlay, requests, mode });
    assert.deepEqual(errors, []);
    step(label + ": no page errors", true);
  } catch (error) {
    step(label + ": driven run", false, error.message.split("\n").slice(0, 4).join(" | "));
  } finally {
    await app?.close().catch(() => {});
  }
}

async function focus(app) {
  // A shell-launched macOS app is not frontmost; the desk must hold focus for the pill to show.
  await app.evaluate(({ app, BrowserWindow }) => {
    app.focus({ steal: true });
    BrowserWindow.getAllWindows().find(w => w.isFocusable()).focus();
  });
  for (let i = 0; i < 40; i++) {
    if (await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find(w => w.isFocusable()).isFocused())) return;
    await delay(50);
  }
  throw new Error("Desk window did not get focus");
}

// Same steps as desktop-shell/test/app.test.mjs "desk → desktop offer → inline edit → one mock receipt → undo".
async function flow204({ desk, overlay, requests, mode }) {
  await desk.getByRole("button", { name: "Set up Pip" }).click();
  await desk.getByRole("button", { name: "Continue" }).click();
  await desk.getByText("Click only").click();
  await desk.getByRole("button", { name: "Try a practice run" }).click();
  step("INV-204: setup (Set up Pip, privacy Continue, Click only, Try a practice run)", true);
  assert.match(await desk.locator("footer").innerText(), /MOCK_MODE=true · Offline replay/);
  step("INV-204: footer labels MOCK_MODE=true · Offline replay", true);
  assert.equal(await overlay.getByRole("switch").count(), 1);
  await desk.getByText(/INV-204/).click();
  await desk.locator("#read").click();
  await desk.waitForTimeout(760);
  assert.equal(requests.length, 0);
  step("INV-204: Watch off by default (read reply, no request)", true);
  await overlay.getByRole("switch").click();
  await mode("watching");
  await desk.locator("#read").dblclick();
  await mode("offer");
  assert.equal(requests.length, 1);
  assert.equal(requests[0].body.surface, "desktop");
  assert.equal(requests[0].body.case_id, "INV-204");
  assert.equal(await overlay.locator(".pip-pill:visible").count(), 1);
  // Since #74 the offer pill shows the replay's pill_text ("Follow up Mon 14 Dec?"), not the case id,
  // so the shared app.test.mjs check for /INV-204/ in .pip-text no longer holds on main.
  const pillText = (await overlay.locator(".pip-pill:visible .pip-text").innerText()).trim();
  assert.ok(pillText.length > 0, "empty offer pill");
  step("INV-204: enable Watch, read reply -> one notice request (case INV-204), one pill offer", true, JSON.stringify(pillText));
  await overlay.locator(".pip-mascot").click();
  await desk.locator("#date.pip-ghost-active").waitFor();
  await desk.locator("#date").fill("2026-12-17");
  await overlay.getByText(/Follow-up date: 2026-12-17/i).waitFor();
  step("INV-204: edit suggested date to 2026-12-17, pill shows the edit", true);
  await overlay.locator('[data-action="accept"]').click();
  await mode("done");
  assert.equal(requests.length, 2);
  assert.equal(requests[1].path, "/api/v1/execute");
  assert.equal(requests[1].body.edited_values["followup-date"], "2026-12-17");
  assert.match(await overlay.locator(".pip-pill").innerText(), /2026-12-17/);
  assert.equal(await overlay.locator(".pip-badge").innerText(), "Simulated");
  assert.equal(await desk.locator("#status").innerText(), "Status: Open");
  step("INV-204: approve once -> one execute, receipt badge Simulated, edited date in receipt", true);
  await overlay.locator('[data-action="undo"]').click();
  await mode("undone");
  assert.equal(await desk.locator("#date").inputValue(), "");
  assert.deepEqual(requests.map(r => r.path), ["/api/v1/notice", "/api/v1/execute", "/api/v1/undo"]);
  step("INV-204: Undo restores the empty date field", true);
  await desk.getByRole("button", { name: "Finish tour" }).click();
  const origin = new URL(desk.url()).origin;
  assert.equal(new URL(origin).hostname, "127.0.0.1");
  step("INV-204: Finish tour; all windows served from 127.0.0.1 loopback", true);
}

// Draft-only path from app.test.mjs "wave-off, draft-only and preferences".
async function flow118({ app, desk, overlay, requests, mode }) {
  await desk.getByText("Skip to home").click();
  await desk.getByText("Open practice desk").click();
  await desk.locator("#practice").waitFor();
  await focus(app);
  await overlay.getByRole("switch").click();
  await mode("watching");
  await desk.locator("#queue button").filter({ hasText: "118" }).click();
  await desk.locator("#read").click();
  await mode("offer");
  await desk.keyboard.press("Alt+ArrowUp");
  await desk.locator("#body.pip-ghost-active").waitFor();
  await desk.locator("#body").fill("Practice only");
  await overlay.locator('[data-action="accept"]').click();
  await mode("confirm_send");
  assert.equal(await overlay.locator('[data-action="confirm_send"]').count(), 0);
  await overlay.getByText("Keep draft").click();
  await mode("done");
  assert.equal(requests.filter(r => r.path.endsWith("execute")).length, 1);
  assert.equal(requests.at(-2).body.edited_values["reminder-draft"], "Practice only");
  assert.equal(requests.at(-1).path, "/api/v1/confirm-send");
  assert.equal(requests.at(-1).body.confirmed, false);
  step("INV-118: edited reminder, Keep draft -> confirm-send with confirmed=false, no send button", true);
}
