import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { execFileSync } from "node:child_process";
import { join, isAbsolute, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { Script } from "node:vm";
import { registerHooks } from "node:module";
import { recallAdditions } from "./stage.mjs";

const root = process.env.PIP_VERIFY_ROOT;
const load = name => import(pathToFileURL(join(root, name)));
const { default: runtime } = await load("desktop_macos/runtime.cjs");
const { default: views } = await load("desktop_macos/pages.cjs");
const { smoke } = await load("desktop_macos/smoke.mjs");
const production = runtime.command;

test("Recall #102 adds exactly three files and rejects every incomplete source", t => {
  const dir = mkdtempSync(join(tmpdir(), "pip-recall-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const engine = join(dir, "engine.py");
  const modules = ["checks", "handover", "share"];
  const legacy = "from backend.recall import cards as cardlib\nchecks = []\n";
  writeFileSync(engine, legacy);
  writeFileSync(join(dir, "other.py"), "");
  assert.deepEqual(recallAdditions(dir), []);
  for (const name of modules) {
    writeFileSync(engine, "from backend.recall import " + name + " as lib\n");
    assert.throws(() => recallAdditions(dir), /Incomplete Recall source/);
  }
  for (let mask = 1; mask < 8; mask++) {
    modules.forEach((name, i) => {
      const file = join(dir, name + ".py");
      if (mask & (1 << i)) writeFileSync(file, "");
      else rmSync(file, { force: true });
    });
    for (const source of [legacy, "from backend.recall import (\n    checks, handover, share,\n)\n"]) {
      writeFileSync(engine, source);
      if (mask < 7) assert.throws(() => recallAdditions(dir), /Incomplete Recall source/);
      else assert.deepEqual(recallAdditions(dir), modules.map(name => "backend/recall/" + name + ".py"));
    }
  }
});

// Substitute only the test host interpreter on non-native staging. A packaged
// Mac separately runs the same smoke with NO substitution, on a system-only PATH.
runtime.command = (...args) => {
  const [, argv, options] = production(...args);
  if (process.platform === "win32") options.env.SystemRoot = process.env.SystemRoot;
  return [process.env.PIP_VERIFY_PYTHON, argv, options];
};

test("packaged launcher has an absolute Python, no host environment, isolated stdlib and no bytecode", () => {
  const [exe, args, opts] = production("desk");
  assert.equal(exe, resolve(root, "../python/bin/python3.13"));
  assert.ok(isAbsolute(exe));
  assert.deepEqual(args.slice(0, 5), ["-I", "-S", "-B", "-X", "utf8"]);
  assert.deepEqual(opts.env, { PATH: "/usr/bin:/bin:/usr/sbin:/sbin", MOCK_MODE: "true", PIP_DB_PATH: ":memory:" });
  const result = JSON.parse(execFileSync(...runtime.command("smoke")));
  assert.ok(result.ready && result.mock && !result.watch && result.playbooks === 2);
});

test("staged Electron scripts parse and no profiles, env files or dev dependencies ship", () => {
  for (const name of readdirSync(root, { recursive: true })) {
    assert.doesNotMatch(name, /(?:^|[\\/])(?:node_modules|\.env|\.git|\.venv|__pycache__|test|tests|profile)(?:[\\/.]|$)/);
    if (name.endsWith(".cjs")) new Script(readFileSync(join(root, name), "utf8"), { filename: name });
  }
});
test("all three offline pages use external scripts, locked mock mode and a strict resource allowlist", async () => {
  for (const page of views.pages) {
    const url = views.pageURL(page);
    const r = views.resource(url);
    assert.equal(r.status, 200);
    assert.match(r.headers.get("content-security-policy"), /connect-src 'none'/);
    const html = await r.text();
    assert.match(html, /src="\/access.mjs"/);
    assert.doesNotMatch(html, /<script[^>]*>\s*[^<\s]/);
    assert.match(html, /Mac Watch off/);
    assert.match(html, /Screen Recording/);
    assert.equal(views.resource(url.replace("mock", "live")).status, 403);
    assert.equal(views.resource(url, "POST").status, 403);
  }
  for (const path of ["../.env", "desktop_macos/main.cjs", "desktop/.git", "desktop/insights.html", "desktop-shell/desk.mjs"])
    assert.equal(views.resource("pip://local/" + path).status, 403);
  for (const name of views.modules) assert.equal(views.resource("pip://local/desktop/" + name).status, 200);
});
test("desktop practice INV-204 on 7 Dec offers 14 Dec on the staged local Recall service", smoke);

function fixture(options = {}) {
  const calls = [];
  const ctrl = runtime.watchController({
    check: async () => ({ checked: true, accessibility: true, screen: false }),
    confirm: async selected => { calls.push(["confirm", selected]); return true; },
    changed() {}, signal: s => calls.push(["signal", s]),
    start: (names, signal, failed) => {
      calls.push(["start", names]);
      setImmediate(() => signal("synthetic"));
      return () => calls.push(["stop"]);
    }, ...options,
  });
  return { ctrl, calls };
}
test("no auto-start or arbitrary apps, permission required, cancel never spawns", async () => {
  const { ctrl, calls } = fixture();
  assert.equal(ctrl.status().phase, "off");
  for (const invalid of [[], ["Mail", "Other"], ["Mail,Safari"], "Safari", ["mail"], ["*"], null])
    assert.equal(await ctrl.enable(invalid), false);
  assert.deepEqual(calls, []);
  for (const options of [{ check: async () => ({ checked: true, screen: true }) }, { confirm: async () => false }]) {
    const f = fixture(options);
    assert.equal(await f.ctrl.enable(["Mail"]), false);
    assert.ok(!f.calls.some(([k]) => k === "start"));
  }
});
test("stopping while a dialog is open invalidates the consent and cannot restart", async () => {
  let answer;
  const { ctrl, calls } = fixture({ confirm: () => new Promise(resolve => { answer = resolve; }) });
  const pending = ctrl.enable(["Numbers"]);
  await new Promise(resolve => setImmediate(resolve));
  ctrl.stop();
  answer(true);
  assert.equal(await pending, false);
  assert.deepEqual(calls, [["signal", null]]);
});
test("only confirmed apps reach Watch, stop kills once, late results are discarded", async () => {
  const { ctrl, calls } = fixture();
  await ctrl.enable(["TextEdit"]);
  assert.equal(await ctrl.enable(["Safari"]), false);
  ctrl.stop();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(calls, [["confirm", ["TextEdit"]], ["start", ["TextEdit"]], ["stop"], ["signal", null]]);
});

// Execute the shared contract tests against the staged modules, including both
// invoice approval and draft-only flows for Python and the JS replay.
const shared = new URL("../desktop-shell/test/service.test.mjs", import.meta.url);
const redirect = registerHooks({ resolve(id, context, next) {
  if (context.parentURL === shared.href && id.startsWith("../") && !id.includes("/testing/")) {
    return next(pathToFileURL(resolve(root, "desktop-shell/test", id)).href, context);
  }
  return next(id, context);
} });
try { await import(shared); }
finally { redirect.deregister(); }
