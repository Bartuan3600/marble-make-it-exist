import assert from "node:assert/strict";
import { test } from "node:test";
import { once, EventEmitter } from "node:events";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { createInterface } from "node:readline";
import { PassThrough } from "node:stream";
import { setTimeout as delay } from "node:timers/promises";
import { adaptWindowsViews, application, config, electronVersion, recall } from "../bundle.mjs";
import { createWatch, validApps } from "../sidecar.cjs";
import { read } from "../../desktop-shell/assets.mjs";
import { serve } from "../../desktop-shell/service.mjs";
import { connectBackend } from "../../desktop-shell/backend.mjs";

test("the staged application includes all three previews under a script-only CSP and the shared overlay", () => {
  const app = application();
  for (const screen of ["builder", "onboarding", "insights"]) {
    const stem = "desktop/" + screen;
    assert.doesNotMatch(app.get(stem + ".html"), /<script[^>]*>[^<]+/);
    assert.ok(app.get(stem + ".boot.mjs").includes("./" + screen + ".mjs"));
    for (const ext of ["mjs", "css"]) assert.ok(app.has(stem + "." + ext));
  }
  assert.ok(app.has("desktop/pip-live.mjs"));
  assert.match(app.get("desktop-shell/main.cjs"), /bindWindows\(desk, service.origin\)/);
  assert.match(app.get("desktop-shell/backend.mjs"), /sidecar.start\("desktop-shell\/worker.py"\)/);
  assert.doesNotMatch(app.get("desktop-shell/backend.mjs"), /process.env|python.exe|inherit/);
  assert.ok(recall().has("backend/watch/windows.py"));
  for (const key of [...app.keys(), ...recall().keys()]) {
    assert.doesNotMatch(key, /(?:^|\/)(?:\.|tests?\/|node_modules\/|artifacts\/|profiles?\/|build\/|dist\/)/);
  }
  assert.equal(config.publish, null);
  assert.equal(config.win.signExecutable, false);
  assert.deepEqual(config.win.target, ["nsis", "portable"]);
  assert.equal(config.nsis.allowElevation, false);
  assert.equal(config.portable.requestExecutionLevel, "user");
  assert.match(electronVersion, /^\d+\.\d+\.\d+$/);
});

const trio = ["checks", "handover", "share"].map(name => "backend/recall/" + name + ".py");
const imports = ["checks", "handover", "share"].map(name => "from backend.recall import " + name + " as " + name + "lib");
test("the current worker packages the complete Recall 4 dependency set", () => {
  const sources = recall();
  for (const file of trio) assert.equal(sources.get(file), read(file));
});

function stagedRecall(engine, mask) {
  return recall(file => {
    if (file === "backend/recall/engine.py") return engine;
    if (!trio.includes(file)) return read(file);
    if (mask & (1 << trio.indexOf(file))) return "# fixture " + file;
    throw Object.assign(new Error("Absent " + file), { code: "ENOENT" });
  });
}

test("the legacy Recall payload stays unchanged and the complete #102 group adds exactly three files", () => {
  const legacy = stagedRecall("def choose_tier(checks): pass", 0);
  assert.equal(legacy.size, 50);
  for (const engine of ["", imports.join("\n")]) {
    const staged = stagedRecall(engine, 7);
    assert.deepEqual([...staged.keys()].filter(file => !legacy.has(file)), trio);
    for (const file of trio) assert.equal(staged.get(file), "# fixture " + file);
  }
  const actual = recall();
  const required = actual.get("backend/recall/engine.py").includes(imports[0]);
  if (required) for (const file of trio) assert.equal(actual.get(file), read(file));
});

test("Recall staging rejects every partial group and a missing group required by the engine", () => {
  for (const engine of ["", imports.join("\n")]) {
    for (let mask = 1; mask < 7; ++mask) {
      assert.throws(() => stagedRecall(engine, mask), /Incomplete Recall package/);
    }
  }
  for (const engine of [...imports, "from backend.recall.share import routine",
      "from backend.recall import (\n    handover as handoverlib,\n)"]) {
    assert.throws(() => stagedRecall(engine, 0), /missing checks, handover, share/);
  }
  assert.throws(() => recall(file => {
    if (file === trio[0]) throw Object.assign(new Error("Unreadable"), { code: "EACCES" });
    return read(file);
  }), /Unreadable/);
});

test("the authenticated practice API refuses OS notices, remote origins and capture", async t => {
  const api = await serve(await connectBackend(true));
  t.after(() => api.close());
  assert.match(api.origin, /^http:\/\/127\.0\.0\.1:\d+$/);
  const post = (body, origin = api.origin) => fetch(api.origin + "/api/v1/notice", {
    method: "POST", headers: { "content-type": "application/json", "X-Pip-Session": api.keys.desk, origin },
    body: JSON.stringify(body),
  });
  const base = { surface: "desktop", session_id: "fixture", case_id: "INV-204",
    workflow_hint: "invoice-follow-up", idle_ms: 2000, user_typing: false };
  assert.equal((await post({ ...base, workflow_hint: "unknown", app: "fixture" })).status, 400);
  assert.equal((await post({ ...base, screenshot_b64: "a" })).status, 400);
  assert.equal((await post(base, "https://invalid.example")).status, 403);
  assert.equal((await fetch(api.origin + "/desk.html")).status, 403);
});

function worker() {
  const child = new EventEmitter();
  Object.assign(child, { stdin: new PassThrough(), stdout: new PassThrough(), killed: false,
    kill() { this.killed = true; } });
  return child;
}

test("Windows view adapters reject missing or duplicate shared anchors", () => {
  const files = ["desktop-shell/desk.mjs", "desktop/insights.css", "desktop/insights.mjs",
    "desktop/onboarding.mjs", "desktop/builder.mjs"];
  const original = new Map(files.map(file => [file,
    readFileSync(new URL("../../" + file, import.meta.url), "utf8").replaceAll("\r\n", "\n")]));
  const staged = application();
  for (const file of files) {
    assert.notEqual(staged.get(file), original.get(file));
    for (const altered of ["", original.get(file).repeat(2)]) {
      const inputs = new Map(original);
      inputs.set(file, altered);
      assert.throws(() => adaptWindowsViews(inputs), /Review changed desktop shell integration/);
    }
  }
  assert.match(staged.get("desktop-shell/desk.mjs"), /proposal\.pill_text = proposal\.what/);
  assert.doesNotMatch(staged.get("desktop-shell/desk.mjs"), /proposal\.what = proposal\.pill_text/);
  assert.doesNotMatch(staged.get("desktop/onboarding.mjs"), /private windows are always skipped|Watching "/);
  assert.doesNotMatch(staged.get("desktop/insights.mjs"), /Watching · ready/);
});

// Evaluate the actual staged transport with fake pipes and an explicit clock.
// No worker, network, OS Watch or real-time waits are needed for failure paths.
function transport() {
  const child = worker(), timers = new Map();
  let now = 0, replays = 0;
  const source = application().get("desktop-shell/backend.mjs")
    .replace(/^import .*;$/gm, "").replace("export async function", "async function");
  const connect = runInNewContext(source + "\nconnectBackend;", {
    sidecar: { start: () => child }, createInterface,
    createMockBackend() { ++replays; return { handle() { assert.fail("Unexpected replay request"); } }; },
    setTimeout(fn, ms) { const id = {}; timers.set(id, { at: now + ms, fn }); return id; },
    clearTimeout(id) { timers.delete(id); },
  });
  return {
    child, connect, replays: () => replays,
    tick(ms) {
      now += ms;
      for (const [id, timer] of timers) if (timer.at <= now) { timers.delete(id); timer.fn(); }
    },
  };
}

test("a cold ready frame survives six seconds, ordinary calls still fail closed at six seconds", async () => {
  const { child, connect, tick, replays } = transport();
  const opening = connect();
  tick(7000);
  assert.equal(child.killed, false);
  child.stdout.write('{"ready":true}\n');
  const api = await opening;
  assert.equal(api.label, "Offline · bundled Recall");
  const answer = api.call("/api/v1/notice", {});
  child.stdout.write('{"id":1,"status":200,"body":{"decision":"stay_silent"}}\n');
  assert.equal((await answer).decision, "stay_silent");
  const pending = api.call("/api/v1/execute", {});
  tick(5999);
  assert.equal(child.killed, false);
  tick(1);
  assert.equal(child.killed, true);
  await assert.rejects(pending, /stopped/);
  assert.throws(() => api.call("/api/v1/execute", {}), /unavailable/);
  assert.equal(replays(), 0);
});

test("a stalled or invalid initial handshake tears down the worker and labels the fallback", async () => {
  for (const problem of ["stall", "bad-ready", "invalid-json", "exit"]) {
    const { child, connect, tick, replays } = transport();
    const opening = connect();
    if (problem === "stall") {
      tick(29999);
      assert.equal(child.killed, false);
      tick(1);
    } else if (problem === "exit") child.emit("exit", 1);
    else child.stdout.write(problem === "bad-ready" ? '{"id":0,"ready":false}\n' : 'invalid\n');
    const api = await opening;
    assert.equal(child.killed, true);
    assert.equal(api.label, "Offline replay");
    assert.equal(replays(), 1);
    api.close();
  }
});

test("no Watch worker until consent and a valid nonblank allow-list", () => {
  const watch = createWatch(assert.fail, assert.fail);
  for (const name of ["", " ", "*", "Chrome,,Slack", "Chrome, ", "X.exe.", "../Chrome", "foo\nbar",
      "file:///example", "Chrome.exe -p", "Chrome,Bitwarden.exe", "CREDENTIALUIBROKER", "KeePassXC", "Foo,".repeat(16) + "Foo", null, 3]) {
    assert.equal(validApps(name), false, String(name));
    assert.equal(watch.enable({ apps: name, consent: true }), false);
  }
  assert.equal(watch.enable({ apps: "Chrome" }), false);
  assert.equal(watch.enable({ consent: false, apps: "Chrome" }), false);
  assert.equal(validApps("Outlook,Chrome.exe, Excel ,Slack"), true);
});

test("one poll at a time, status only, no stale replies after stop", async t => {
  const child = worker(), changes = [];
  const watch = createWatch((...state) => changes.push(state), () => child, 5);
  t.after(() => watch.stop());
  const consent = { apps: "Sample", consent: true };
  assert.ok(watch.enable(consent));
  assert.equal(watch.enable(consent), false);
  assert.deepEqual(JSON.parse(child.stdin.read().toString()), consent);
  const poll = once(child.stdin, "readable");
  child.stdout.write("ready\n");
  await poll;
  await delay(20);
  assert.equal(child.stdin.read().toString(), "poll\n");
  child.stdout.write("suggestion\n");
  assert.deepEqual(changes.at(-1), ["on", 1, 1]);
  watch.stop();
  assert.ok(child.killed);
  child.stdout.write("private reply\n");
  child.emit("exit", 1);
  assert.deepEqual(changes.at(-1), ["off", 0, 0]);
  assert.doesNotMatch(JSON.stringify(changes), /private reply|Sample/);
});

test("malformed status or worker failure stops Watch without disclosing output", () => {
  for (const fault of ["error", "exit", "bad-line"]) {
    const child = worker(), changes = [];
    const watch = createWatch((...args) => changes.push(args), () => child);
    watch.enable({ apps: "Sample", consent: true });
    if (fault === "bad-line") child.stdout.write("private reply\n");
    else child.emit(fault, new Error("private reply"));
    assert.deepEqual(changes.at(-1), ["unavailable", 0, 0]);
    assert.ok(child.killed);
    assert.doesNotMatch(JSON.stringify(changes), /private reply/);
  }
});

test("private child environments isolate practice date, credentials, stores and PATH", () => {
  const calls = [];
  const mock = { exports: {} };
  const env = { SystemRoot: "System", TEMP: "Temp", PATH: "developer-tools",
    PIP_TODAY: "1999-01-01", PIP_DIARY_PATH: "disallowed", SYNTHETIC_PRIVATE_KEY: "fixture" };
  runInNewContext(readFileSync(new URL("../sidecar.cjs", import.meta.url), "utf8"), {
    module: mock, process: { env, resourcesPath: "fixture" },
    require(name) {
      if (name === "node:child_process") return { spawn: (...args) => calls.push(args) };
      if (name === "node:path") return { join: (...parts) => parts.join("/") };
      if (name === "node:readline") return {};
      assert.fail(name);
    },
  });
  mock.exports.start("desktop-shell/worker.py");
  mock.exports.start("watch_worker.py");
  assert.equal(calls[0][2].env.PIP_TODAY, "2026-12-07");
  assert.ok(!Object.hasOwn(calls[1][2].env, "PIP_TODAY"));
  for (const [file, args, options] of calls) {
    assert.equal(file, "fixture/recall/runtime/python.exe");
    assert.ok(args.includes("-I") && args.includes("-S") && args.includes("-B"));
    assert.ok(options.windowsHide);
    assert.equal(options.stdio[2], "ignore");
    assert.equal(options.env.PATH, "System/System32");
    assert.equal(options.env.MOCK_MODE, "true");
    assert.equal(options.env.PIP_DIARY_PATH, ":memory:");
    assert.ok(!Object.hasOwn(options.env, "SYNTHETIC_PRIVATE_KEY"));
  }
});

test("only the focused desk can ask to start Watch. Hiding, suspension and lock stop it", () => {
  const mock = { exports: {} };
  const ipcMain = new EventEmitter(), powerMonitor = new EventEmitter(), app = new EventEmitter();
  const ses = { setPermissionRequestHandler() {}, setPermissionCheckHandler() {}, on() {},
    webRequest: { onBeforeRequest() {} }, protocol: { handle() {} } };
  let enabled = 0, stopped = 0, focused = true, destroyed = false, crashed = false, reports = 0;
  runInNewContext(readFileSync(new URL("../windows.cjs", import.meta.url), "utf8"), {
    module: mock, require(name) {
      if (name === "electron") return { app, powerMonitor, ipcMain, session: { fromPartition: () => ses },
        protocol: { registerSchemesAsPrivileged() {} } };
      if (name === "./sidecar.cjs") return { createWatch: report => ({
        enable() { ++enabled; return true; }, stop() { ++stopped; report("off", 0, 0); },
      }) };
      if (["node:path", "node:fs"].includes(name)) return {};
      assert.fail(name);
    },
  });
  const origin = "http://127.0.0.1:1234";
  const desk = Object.assign(new EventEmitter(), {
    webContents: Object.assign(new EventEmitter(), {
      mainFrame: { url: origin + "/desk.html" },
      isDestroyed: () => destroyed, isCrashed: () => crashed,
      send(channel) {
        assert.equal(channel, "windows:state");
        assert.ok(!destroyed && !crashed, "Watch reported to an unavailable desk");
        ++reports;
      },
    }),
    isDestroyed: () => false, isVisible: () => true, isMinimized: () => false, isFocused: () => focused,
  });
  mock.exports(desk, origin);
  const event = { sender: desk.webContents, senderFrame: desk.webContents.mainFrame };
  const config = { apps: "Sample", consent: true };
  ipcMain.emit("windows:watch", { ...event, sender: {} }, config);
  ipcMain.emit("windows:watch", { ...event, senderFrame: { ...event.senderFrame } }, config);
  focused = false;
  ipcMain.emit("windows:watch", event, config);
  assert.equal(enabled, 0);
  focused = true;
  ipcMain.emit("windows:watch", event, config);
  assert.equal(enabled, 1);
  const previous = stopped;
  for (const type of ["hide", "minimize", "closed"]) desk.emit(type);
  powerMonitor.emit("suspend");
  powerMonitor.emit("lock-screen");
  ipcMain.emit("windows:watch", event, null);
  assert.ok(reports > 0);
  const sent = reports;
  crashed = true;
  desk.webContents.emit("render-process-gone");
  // A normal close destroys webContents before the BrowserWindow goes away.
  crashed = false;
  destroyed = true;
  app.emit("before-quit");
  assert.equal(stopped - previous, 8);
  assert.equal(reports, sent);
});
