import assert from "node:assert/strict";
import { test } from "node:test";
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { once, EventEmitter } from "node:events";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { startBridge } from "../bridge/desktop.cjs";
import identity from "../bridge/identity.cjs";
const { origin } = identity;
import { validAction, validView } from "../bridge/protocol.mjs";
import { cardView, pillView } from "../../desktop/pill-state.mjs";

const offer = { revision: 1, mode: "offer", caseId: "INV-204", field: "followup-date",
  date: "2026-12-14", valid: true, source: "Local mock API" };
const host = fileURLToPath(new URL("../bridge/host.cjs", import.meta.url));

test("only typed synthetic views and known desktop actions cross the boundary", () => {
  const view = { ...offer, session: randomUUID() };
  assert.ok(validView(view));
  for (const patch of [{ session: "old" }, { caseId: "unknown" }, { field: "email" },
    { date: "text" }, { draft: "private" }, { reply: "private" }, { evidence_quote: "private" },
    { url: "https://pip-desk.pages.dev/" }, { revision: -1 },
    { source: "real" }, { mode: "confirm_send" }, { field: "reminder-draft" }]) {
    assert.equal(validView({ ...view, ...patch }), false);
  }
  const action = { session: view.session, caseId: view.caseId, revision: 1, action: "accept" };
  assert.ok(validAction(action));
  assert.equal(validAction({ ...action, action: "send" }), false);
  assert.equal(validAction({ ...action, value: "private" }), false);
});

test("real stdio host, one link, desktop review, reconnect replay, edited receipt and cleanup",
  { timeout: 15000 }, async t => {
  const dir = mkdtempSync(join(tmpdir(), "pip-bridge-"));
  const sessionFile = join(dir, "session.json");
  const events = new EventEmitter(), activity = [], children = [];
  const options = { sessionFile, onView: v => events.emit("view", v), onActivity: item => activity.push(item) };
  const bridge = await startBridge(options);
  t.after(() => {
    for (const p of children) if (p.exitCode === null) p.kill();
    bridge.close();
    rmSync(dir, { recursive: true, force: true });
  });
  const wait = async (e, type) => (await once(e, type, { signal: AbortSignal.timeout(4000) }))[0];
  function launch(caller = origin + "/") {
    const child = spawn(process.execPath, [host, caller], {
      windowsHide: true, env: { ...process.env, PIP_BRIDGE_SESSION: sessionFile }
    });
    children.push(child);
    let bytes = Buffer.alloc(0);
    child.stdout.on("data", data => {
      bytes = Buffer.concat([bytes, data]);
      while (bytes.length >= 4 && bytes.length >= 4 + bytes.readUInt32LE()) {
        const size = bytes.readUInt32LE() + 4;
        child.emit("frame", JSON.parse(bytes.toString("utf8", 4, size)));
        bytes = bytes.subarray(size);
      }
    });
    return child;
  }
  const config = JSON.parse(readFileSync(sessionFile));
  await assert.rejects(startBridge({ ...options, transport: "loopback" }), /EEXIST/);
  const url = "http://127.0.0.1:" + config.port + "/link";
  assert.equal((await fetch(url)).status, 403);
  const headers = { origin, authorization: "Bearer " + config.token };
  assert.equal((await fetch(url, { headers })).status, 403, "no test transport in native mode");
  assert.equal(await wait(launch("chrome-extension://other/"), "exit"), 1);

  async function review() {
    const p = launch();
    const { ready: session } = await wait(p, "frame");
    const send = async patch => {
      const result = wait(events, "view");
      const data = Buffer.from(JSON.stringify({ ...offer, session, ...patch }));
      const header = Buffer.alloc(4);
      header.writeUInt32LE(data.length);
      p.stdin.write(header.subarray(0, 2));
      p.stdin.write(Buffer.concat([header.subarray(2), data]));
      return result;
    };
    const first = await send({});
    assert.equal("evidence_quote" in first.state.proposal, false);
    assert.equal(pillView(first.state).badge, "Simulated");
    assert.equal(bridge.act("accept", 1), false);
    assert.equal(bridge.act("accept", 1, first.binding.replace("204", "118")), false);
    const frame = wait(p, "frame");
    assert.equal(bridge.act("accept", 1, first.binding), true);
    assert.equal(bridge.act("accept", 1, first.binding), false);
    assert.deepEqual(await frame, { session, action: "accept", caseId: offer.caseId, revision: 1 });
    const view = await send({ mode: "review", revision: 2 });
    assert.ok(cardView(view.state).open);
    return { p, send, view };
  }

  const a = await review();
  await wait(launch(), "exit"); // a competing tab cannot steal the stream
  const gone = wait(events, "view");
  a.p.stdin.end();
  assert.equal(await gone, null);
  const b = await review();
  assert.equal(a.view.revision, b.view.revision);
  assert.notEqual(a.view.binding, b.view.binding);
  const accept = v => bridge.act("accept", v.revision, v.binding);
  assert.equal(accept(a.view), false, "delayed click from disconnected tab");
  const date = "2026-12-17";
  const updated = await b.send({ mode: "review", revision: 3, date });
  assert.equal(accept(b.view), false, "pre-edit click");
  assert.equal(accept(updated), true);
  assert.equal(accept(updated), false);
  const done = await b.send({ mode: "done", revision: 4, date });
  assert.equal(done.state.receipt.receipt_text, "Follow-up on " + date);
  assert.deepEqual(activity, [{ caseId: "INV-204", title: "Saved in Chrome", detail: "Simulated · Follow-up on " + date }]);
  bridge.pause();
  assert.equal(accept(updated), false);
  const c = await review();
  const rejected = wait(events, "view");
  c.p.stdin.write(Buffer.from([0xff, 0xff, 0xff, 0xff]));
  assert.equal(await rejected, null);
  assert.equal(accept(c.view), false);
  bridge.close();
  assert.equal(existsSync(sessionFile), false);
});
