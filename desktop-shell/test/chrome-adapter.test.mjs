import { test } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { result } from "./chrome-fixtures.mjs";
import { desktop } from "./chrome-main-fixture.mjs";

// Separate opt-in contract check. The override is only available to this test.
// The client below substitutes for the host and Chrome, including their receipts.
test("real #34 adapter ↔ main IPC with a synthetic client", { timeout: 15000 }, async t => {
  const require = createRequire(import.meta.url);
  const { startBridge } = require(process.env.PIP_TEST_CHROME_ADAPTER || "../../chrome-extension/bridge/desktop.cjs");
  const root = fileURLToPath(new URL("../artifacts/", import.meta.url));
  mkdirSync(root, { recursive: true });
  const dir = mkdtempSync(join(root, "receiver-"));
  const sessionFile = join(dir, "session.json");
  const disconnected = Promise.withResolvers();
  const d = await desktop(t, () => ({
    startBridge: hooks => startBridge({ ...hooks, sessionFile, onView(view) {
      hooks.onView(view);
      if (view === null) disconnected.resolve();
    } }),
  }), { platform: "linux", args: ["--connect-chrome-practice"] });
  t.after(() => rmdirSync(dir));
  assert.ok(d.item.checked);
  const { port, token } = JSON.parse(readFileSync(sessionFile, "utf8"));
  const request = (path, body) => fetch("http://127.0.0.1:" + port + path, {
    method: body ? "POST" : "GET", headers: { authorization: "Bearer " + token },
    body: body && JSON.stringify(body), redirect: "error", signal: AbortSignal.timeout(6000),
  });
  async function connect() {
    const response = await request("/link");
    assert.equal(response.status, 200);
    const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
    let buffer = "";
    async function read() {
      while (!buffer.includes("\n")) {
        const { done, value } = await reader.read();
        assert.ok(!done);
        buffer += value;
      }
      const end = buffer.indexOf("\n");
      const msg = JSON.parse(buffer.slice(0, end));
      buffer = buffer.slice(end + 1);
      return msg;
    }
    const { ready: session } = await read();
    return { read, close: () => reader.cancel(), session };
  }
  const send = async (client, revision, mode, date = "2026-12-11") =>
    (await request("/view", { session: client.session, revision, mode, date, caseId: "INV-204",
      field: "followup-date", valid: true, source: "Offline mock" })).status;
  const a = await connect();
  assert.equal((await request("/link")).status, 409);
  assert.equal(await send(a, 1, "offer"), 204);
  d.present();
  const stale = d.latest().revision;
  await a.close();
  await disconnected.promise;
  assert.ok(!d.overlay.isVisible());

  const b = await connect();
  assert.notEqual(a.session, b.session);
  assert.equal(await send(a, 1, "offer"), 409);
  assert.equal(await send(b, 1, "offer"), 204);
  d.present();
  assert.ok(d.latest().revision > stale);
  d.act("waveOff", stale);
  d.act("accept");
  assert.deepEqual(await b.read(), { session: b.session, caseId: "INV-204", revision: 1, action: "accept" });
  assert.equal(await send(b, 2, "review"), 204);
  d.present();
  const beforeReply = d.latest().revision;
  assert.equal(d.latest().state.proposal.evidence_quote, undefined);
  // The tab invalidates the first reply immediately. Only bounded metadata
  // for the next date crosses the wire, never either reply's words.
  assert.equal((await request("/view", { session: b.session, revision: 3, mode: "idle" })).status, 204);
  assert.ok(!d.overlay.isVisible());
  assert.equal(await send(b, 4, "offer", "2026-12-16"), 204);
  d.present();
  d.act("waveOff", beforeReply);
  d.act("accept");
  assert.deepEqual(await b.read(), { session: b.session, caseId: "INV-204", revision: 4, action: "accept" });
  assert.equal(await send(b, 5, "review", "2026-12-16"), 204);
  d.present();
  assert.equal(d.latest().state.proposal.evidence_quote, undefined);
  assert.equal(d.latest().state.proposal.ghost_fields[0].value, "2026-12-16");
  d.act("accept", beforeReply);
  const beforeEdit = d.latest().revision;
  assert.equal(await send(b, 6, "review", "2026-12-17"), 204);
  d.present();
  assert.equal(d.latest().state.proposal.ghost_fields[0].value, "2026-12-17");
  d.act("waveOff", beforeEdit);
  d.act("accept");
  d.act("accept");
  assert.deepEqual(await b.read(), { session: b.session, caseId: "INV-204", revision: 6, action: "accept" });
  const activity = () => d.desk.messages.filter(([name]) => name === "pip:chrome-activity");
  assert.deepEqual(activity(), []);
  assert.equal(await send(b, 7, "done", "2026-12-16"), 409); // receipt for the unedited value
  assert.deepEqual(activity(), []);
  assert.equal(await send(b, 7, "done", "2026-12-17"), 204);
  assert.equal(await send(b, 7, "done", "2026-12-17"), 409);
  assert.equal(d.latest().state.simulated, true);
  assert.deepEqual(activity(), [["pip:chrome-activity", result]]);
  d.focus(true);
  assert.equal(existsSync(sessionFile), false);
  assert.equal(d.overlay.isVisible(), false);
  d.paint(1);
  d.present();
  d.act("toggleWatching");
  assert.deepEqual(d.desk.messages.at(-1), ["pip:action", "toggleWatching", 1]);
});
