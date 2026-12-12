import assert from "node:assert/strict";
import { test } from "node:test";
import { serve } from "../service.mjs";
import { connectBackend, pythonPaths } from "../local-backend.mjs";
import { delimiter, dirname } from "node:path";
import { connectLocal } from "../local-client.mjs";
import { buildExecutionRequest, mockNotice } from "../../browser/api-client.js";

const invoice = "INV-204", date = "2026-12-17";
const notice = { case_id: invoice, surface: "desktop", workflow_hint: "invoice-follow-up",
  reply_visible: true, visible_text: "We will pay this Friday, 11 December.", idle_ms: 650, user_typing: false };
const step = (label, i) => ({ index: i + 1, label, status: "done" });
const receipt = {
  case_id: invoice, run_id: "r1", status: "done", executor_mode: "browser", mock_mode: false,
  execution_path: "browser_screen",
  steps: ["Save follow-up", "Verified on screen"].map(step),
  record: { date, body: "", result: "Follow-up on " + date, run_id: "r1" },
  receipt_text: "Follow-up on " + date, undo_token: "private-token",
};
const restored = { ...receipt, status: "undone", undo_token: null, receipt_text: "Restored Open",
  steps: [...receipt.steps, step("Restored previous invoice", 2)], record: { date: "", body: "", result: "Open" } };
const approval = proposal => buildExecutionRequest(proposal, { "followup-date": date });

async function setup(t, overrides = {}, actionTimeoutMs) {
  const calls = [], reads = [];
  const api = await serve({
    label: "Local API",
    call: async () => { calls.push(["mock"]); throw new Error("Unexpected simulation"); },
    close() {},
    async openBrowser() {
      const runs = new Map();
      return {
        health: { mock_mode: false, capabilities: { executor_mode: "browser", browser: { browser_ready: true } } },
        async call(path, body) {
          if (path.startsWith("/api/v1/runs/")) {
            reads.push(path);
            const stored = runs.get(path.split("/").pop());
            return overrides.read ? overrides.read(stored) : stored;
          }
          const route = path.split("/").pop();
          calls.push([route, body]);
          if (route === "execute" || route === "undo") {
            const result = overrides[route] ? await overrides[route](body) : route === "execute" ? receipt : restored;
            runs.set(result.run_id, structuredClone(result));
            return result;
          }
          if (overrides[route]) return overrides[route](body);
          if (route === "notice") return { ...mockNotice(body), proposal_id: "private-id" };
          if (route === "cancel") return { cancelled: true };
          throw new Error("Unexpected route");
        },
        close() {},
      };
    },
  });
  t.after(() => api.close());
  const fetchImpl = (url, opts) => fetch(url, { ...opts, headers: {
    ...opts.headers, "X-Pip-Session": api.keys.desk, origin: api.origin,
  } });
  const client = await connectLocal({ baseUrl: api.origin, fetchImpl, actionTimeoutMs });
  const send = (route, body, revision = 1, session = client.sessionId) => fetchImpl(api.origin + "/api/v1/" + route, {
    method: "POST", headers: { "Content-Type": "application/json", "X-Pip-Local": session, "X-Pip-Revision": String(revision) },
    body: JSON.stringify(body),
  });
  const event = { ...notice, session_id: client.sessionId };
  const offer = async () => approval((await client.postNotice(event)).proposal);
  return { api, calls, reads, client, event, offer, send };
}

test("Python discovery ignores relative entries and deduplicates installed interpreters in PATH order", () => {
  const installed = pythonPaths();
  assert.ok(installed.length);
  const directories = installed.map(file => '"' + dirname(file) + '"');
  assert.deepEqual(pythonPaths(["", ".", "relative", ...directories, ...directories].join(delimiter)), installed);
  assert.deepEqual(pythonPaths(""), []);
});

test("portable replay cannot open a worker or load the opt-in module", async t => {
  const api = await serve(await connectBackend(true));
  t.after(() => api.close());
  const get = path => fetch(api.origin + path, { headers: { "X-Pip-Session": api.keys.desk } });
  assert.match(await (await get("/desk.html")).text(), /id="local-open" hidden/);
  for (const path of ["/api/v1/health", "/desktop-shell/local-client.mjs", "/desktop-shell/local-run.mjs"]) {
    assert.equal((await get(path)).status, 403);
  }
});

test("unavailable, simulated and non-browser health cannot opt in", async () => {
  await assert.rejects(connectLocal({ baseUrl: "https://example.invalid" }), /loopback/);
  for (const health of [null, { mock_mode: true }, { browser_ready: false }, { executor_mode: "cua" }]) {
    const fetchImpl = async () => health ? Response.json({ session_id: "s", mock_mode: false,
      executor_mode: "browser", browser_ready: true, ...health }) : new Response(null, { status: 503 });
    await assert.rejects(connectLocal({ baseUrl: "http://127.0.0.1:1234", fetchImpl }), /unavailable/);
  }
});

test("only the current authenticated desktop session, invoice, revision and date can execute", async t => {
  const { api, calls, offer, event, send } = await setup(t);
  assert.equal((await fetch(api.origin + "/api/v1/health", { headers: { "X-Pip-Session": api.keys.overlay } })).status, 403);
  for (const change of [{ session_id: "elsewhere" }, { surface: "browser" }, { case_id: "INV-118" },
    { screenshot_b64: "no" }, { tab_id: 1 }, { app: "Chrome" }]) assert.ok(!(await send("notice", { ...event, ...change })).ok);
  const request = await offer();
  assert.notEqual(request.proposal_id, "private-id");
  assert.equal((await send("execute", request, 2)).status, 409);
  assert.equal((await send("execute", request, 1, "other")).status, 403);
  for (const change of [{ action_type: "draft_reminder" }, { case_id: "INV-118" }, { executor_mode: "mock" },
    { executor_mode: "cua" }, { proposal_id: "stale" }, { active_case_id: "INV-118" },
    { edited_values: { "followup-date": "2026-02-31" } }, { edited_values: { "followup-date": date, extra: "x" } }]) {
    assert.ok(!(await send("execute", { ...request, ...change })).ok);
  }
  assert.equal((await send("confirm-send", { confirmed: true, run_id: "r1" })).status, 400);
  assert.deepEqual(calls.map(([name]) => name), ["notice"]);
});

test("a repeat suggestion from Recall never grants a local single-invoice approval", async t => {
  for (const change of [{ kind: "repeat_offer" }, { repeat_targets: [{ case_id: invoice, label: invoice }] }]) {
    const { send, calls, event } = await setup(t, {
      notice: body => ({ ...mockNotice(body), proposal_id: "advisory", ...change }),
    });
    assert.equal((await send("notice", event)).status, 409);
    assert.deepEqual(calls.map(([name]) => name), ["notice", "cancel"]);
  }
});

test("concurrent approvals and Undo each forward once and private handles stay in the service", async t => {
  const { api, send, calls, reads, offer } = await setup(t);
  const request = await offer();
  const once = async (path, body) => {
    const responses = await Promise.all([send(path, body), send(path, body)]);
    assert.deepEqual(responses.map(r => r.status).sort(), [200, 409]);
    return responses.find(r => r.ok).json();
  };
  const saved = await once("execute", request);
  assert.notEqual(saved.undo_token, "private-token");
  for (const key of [api.keys.desk, api.keys.overlay]) {
    const read = await fetch(api.origin + "/api/v1/runs/" + saved.run_id, { headers: { "X-Pip-Session": key } });
    assert.equal(read.status, 403, "the stored run and its Undo token are private to the worker");
  }
  assert.equal(saved.record.date, date);
  assert.equal(calls[1][1].active_case_id, invoice);
  assert.equal(calls[1][1].proposal_id, "private-id");
  const undone = await once("undo", { undo_token: saved.undo_token });
  assert.equal(undone.status, "undone");
  assert.deepEqual(undone.record, restored.record);
  assert.deepEqual(calls[2][1], { undo_token: "private-token" });
  assert.deepEqual(calls.map(([name]) => name), ["notice", "execute", "undo"]);
  assert.deepEqual(reads, ["/api/v1/runs/r1", "/api/v1/runs/r1"]);
});

test("an acknowledgement alone cannot verify a save or Undo if the stored run disagrees", async t => {
  for (const phase of ["done", "undone"]) {
    const { send, calls, client, offer } = await setup(t, {
      read: stored => stored.status !== phase ? stored : phase === "done" ? undefined : receipt,
    });
    const request = await offer();
    const saved = await client.postExecute(request);
    const outcome = phase === "done" ? saved : await client.postUndo({ undo_token: saved.receipt.undo_token });
    assert.equal(outcome.receipt.status, "failed");
    assert.match(outcome.receipt.receipt_text, /unknown/);
    assert.equal((await send("execute", request)).status, 409);
    assert.equal(calls.filter(([route]) => route === "execute").length, 1);
    assert.equal(calls.filter(([route]) => route === "undo").length, phase === "done" ? 0 : 1);
  }
});

test("case changes during read-back discard the delayed result", { timeout: 5000 }, async t => {
  const started = Promise.withResolvers(), delayed = Promise.withResolvers();
  const { send, calls, offer } = await setup(t, {
    read: () => { started.resolve(); return delayed.promise; },
  });
  const saving = send("execute", await offer());
  await started.promise;
  assert.ok((await send("cancel", {})).ok);
  delayed.resolve(receipt);
  assert.equal((await saving).status, 409);
  assert.deepEqual(calls.map(([name]) => name), ["notice", "execute", "cancel"]);
});

test("cancellation invalidates an offer, a delayed notice and an in-flight save", async t => {
  for (const phase of ["offered", "notice", "execute"]) {
    const started = Promise.withResolvers(), delayed = Promise.withResolvers();
    const { send, offer, calls, event } = await setup(t, {
      [phase]: () => { started.resolve(); return delayed.promise; },
    });
    const request = phase === "notice" ? null : await offer();
    const pending = phase === "offered" ? null : send(phase, request || event);
    if (pending) await started.promise;
    assert.ok((await send("cancel", {})).ok);
    delayed.resolve(phase === "notice" ? { ...mockNotice(event), proposal_id: "private-id" } : receipt);
    if (pending) assert.equal((await pending).status, 409);
    if (request) assert.equal((await send("execute", request)).status, 409);
    assert.deepEqual(calls.at(-1), ["cancel", { proposal_id: "private-id" }]);
  }
});

test("closing the service cancels its pending proposal", async t => {
  const { api, calls, offer } = await setup(t);
  await offer();
  api.close();
  assert.deepEqual(calls.at(-1), ["cancel", { proposal_id: "private-id" }]);
});

test("leaving the local desk revokes the session even for a new notice", async t => {
  const { send, offer, event, calls } = await setup(t);
  const request = await offer();
  assert.ok((await send("cancel", { close: true })).ok);
  assert.equal((await send("execute", request)).status, 403);
  assert.equal((await send("notice", event, 2)).status, 403);
  assert.deepEqual(calls.map(([name]) => name), ["notice", "cancel"]);
});

test("mismatched and simulated receipts never become verified or trigger a replay", async t => {
  for (const change of [{ record: { ...receipt.record, date: "2026-12-14" } }, { status: "failed" },
    { execution_path: "mock" }, { execution_path: "browser_dom" }, { execution_path: undefined },
    { case_id: "INV-118" }, { mock_mode: true, executor_mode: "mock" }, { steps: [] },
    { receipt_text: "Follow-up on 2026-12-14" }, { undo_token: null }]) {
    const { calls, client, offer } = await setup(t, { execute: () => ({ ...receipt, ...change }) });
    const reply = await client.postExecute(await offer());
    assert.equal(reply.receipt.status, "failed");
    assert.match(reply.receipt.receipt_text, /outcome unknown/);
    assert.deepEqual(calls.map(([name]) => name), ["notice", "execute", "cancel"]);
  }
});

test("Undo must match the saved run and exact prior record, even on failure it cannot be retried", async t => {
  for (const change of [{ run_id: "other" }, { execution_path: "mock" }, { record: { ...restored.record, date } }]) {
    const { client, calls, offer, send } = await setup(t, { undo: () => ({ ...restored, ...change }) });
    const saved = await client.postExecute(await offer());
    const body = { undo_token: saved.receipt.undo_token };
    assert.equal((await client.postUndo(body)).receipt.status, "failed");
    assert.equal((await send("undo", body)).status, 409);
    assert.equal(calls.filter(([name]) => name === "undo").length, 1);
  }
});

test("a second save must have a fresh run ID and Undo can restore a non-empty date", async t => {
  const next = "2026-12-18", result = "Follow-up on " + next;
  for (const replay of [true, false]) {
    const run_id = replay ? "r1" : "r2";
    const { client, offer } = await setup(t, {
      execute: body => body.edited_values["followup-date"] === date ? receipt : {
        ...receipt, run_id, receipt_text: result, record: { date: next, body: "", result, run_id }, undo_token: "second",
      },
      undo: () => ({ ...restored, run_id, record: receipt.record, receipt_text: "Restored " + receipt.record.result }),
    });
    assert.equal((await client.postExecute(await offer())).receipt.status, "done");
    const request = await offer();
    request.edited_values["followup-date"] = next;
    const saved = await client.postExecute(request);
    if (replay) assert.equal(saved.receipt.status, "failed");
    else {
      assert.equal(saved.receipt.record.date, next);
      const undo = await client.postUndo({ undo_token: saved.receipt.undo_token });
      assert.equal(undo.receipt.status, "undone");
      assert.deepEqual(undo.receipt.record, receipt.record);
    }
  }
});

test("a timeout is unknown, cancels the worker and never retries the save or falls back", { timeout: 5000 }, async t => {
  const delayed = Promise.withResolvers(), cancelled = Promise.withResolvers();
  const { calls, client, offer, send } = await setup(t, {
    execute: () => delayed.promise, cancel: () => cancelled.resolve(),
  }, 150);
  const request = await offer();
  const result = await client.postExecute(request);
  assert.equal(result.source, "error");
  assert.match(result.receipt.receipt_text, /outcome unknown/);
  await cancelled.promise;
  delayed.resolve(receipt);
  assert.equal((await send("execute", request)).status, 409);
  assert.deepEqual(calls.map(([name]) => name), ["notice", "execute", "cancel"]);
});
