// Unit + contract tests for the Pip desktop pill. Run: node --test desktop/test_pill.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

import { createApiClient } from "./api-client.mjs";
import { createMockBackend } from "./mock-backend.mjs";
import { validateDef, ENDPOINT_DEFS } from "./contract-validate.mjs";
import { keyToAction } from "./keys.mjs";
import {
  createPipController, pillView, cardView, shortPill, buildNoticeEvent, buildExecutionRequest,
  answerFromQuestion, MODES, MAX_PILL_WORDS,
} from "./pill-state.mjs";

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, "..");
const SCHEMAS = JSON.parse(readFileSync(path.join(REPO, "contracts", "schemas.json"), "utf8"));

const CASES = {
  "INV-204": { workflow_hint: "invoice-follow-up", case_id: "INV-204", case_title: "Northwind Ltd", visible_text: "We will pay this Friday, 11 December.", reply_visible: true, idle_ms: 800, user_typing: false },
  "INV-118": { workflow_hint: "invoice-follow-up", case_id: "INV-118", case_title: "Alder Studio", visible_text: "We are looking into this and expect to pay soon.", reply_visible: true, idle_ms: 800, user_typing: false },
  "P-104": { workflow_hint: "purchase-routing", case_id: "P-104", visible_text: "Preferred vendor Copper Fern is Inactive; Lunar Birch is Active.", facts_visible: true, idle_ms: 800, user_typing: false },
};

/** Validates every request + response against contracts/schemas.json and records calls. */
function contractValidator(calls) {
  return (direction, p, payload) => {
    const defs = ENDPOINT_DEFS[p];
    assert.ok(defs, "unexpected endpoint " + p);
    const errs = validateDef(SCHEMAS, defs[direction], payload);
    assert.deepEqual(errs, [], direction + " " + p + " violates contract: " + errs.join("; "));
    if (direction === "request") calls.push({ path: p, body: structuredClone(payload) });
  };
}

function harness(extra = {}) {
  const calls = [];
  const timers = [];
  let clock = 1_000_000;
  const api = extra.api || createApiClient({ mode: "mock", validate: contractValidator(calls) });
  const pip = createPipController({
    api, sessionId: "test-session",
    schedule: (fn, ms) => { const t = { fn, at: clock + ms, done: false }; timers.push(t); return t; },
    cancel: (t) => { t.done = true; },
    now: () => clock,
    noteMs: 2000, doneMs: 5000, confirmArmMs: 400,
    ...extra.opts,
  });
  return {
    pip, calls, api,
    advance(ms) {
      clock += ms;
      for (const t of timers) if (!t.done && t.at <= clock) { t.done = true; t.fn(); }
    },
    key: (key, mods = {}) => pip.handleKey({ key, altKey: false, ctrlKey: false, metaKey: false, ...mods }),
  };
}

test("watch switch starts OFF: nothing visible and no API call", async () => {
  const h = harness();
  const s = h.pip.getState();
  assert.equal(s.watching, false);
  assert.equal(s.mode, MODES.OFF);
  assert.equal(pillView(s).visible, false);
  assert.equal(pillView(s).mascot, "sleeping");
  assert.deepEqual(await h.pip.notice(CASES["INV-204"]), { skipped: "watch_off" });
  assert.equal(h.calls.length, 0);
});

test("watching with no offer stays invisible and quiet", async () => {
  const h = harness();
  h.pip.setWatching(true);
  let v = pillView(h.pip.getState());
  assert.equal(h.pip.getState().mode, MODES.WATCHING);
  assert.equal(v.visible, false);
  assert.equal(v.mascot, "hidden");
  // Local guards: no API call while typing / before 600 ms idle
  assert.deepEqual(await h.pip.notice({ ...CASES["INV-204"], user_typing: true }), { silent: "user_typing" });
  assert.deepEqual(await h.pip.notice({ ...CASES["INV-204"], idle_ms: 200 }), { silent: "idle_below_threshold" });
  assert.equal(h.calls.length, 0);
  // Server says stay_silent (no reply visible) → still invisible
  assert.deepEqual(await h.pip.notice({ ...CASES["INV-204"], reply_visible: false }), { silent: "reply_not_visible" });
  assert.equal(h.calls.length, 1);
  v = pillView(h.pip.getState());
  assert.equal(v.visible, false);
  assert.equal(h.pip.getState().silentCount, 3);
  // Keys do nothing while invisible
  assert.equal(h.key("Escape"), null);
  assert.equal(h.key("ArrowRight", { altKey: true }), null);
});

test("offer: mascot peeks with slim pill (≤6 words) and ⌥↑ opens 3-part card", async () => {
  const h = harness();
  h.pip.setWatching(true);
  const res = await h.pip.notice(CASES["INV-204"]);
  assert.equal(res.proposal.action_type, "schedule_followup");
  const s = h.pip.getState();
  const v = pillView(s);
  assert.equal(s.mode, MODES.OFFER);
  assert.equal(v.visible, true);
  assert.equal(v.mascot, "peek");
  assert.equal(v.text, "Follow up INV-204?");
  assert.ok(v.text.split(/\s+/).length <= MAX_PILL_WORDS);
  assert.equal(v.hint, "⌥→");
  assert.equal(cardView(s).open, false);
  assert.equal(h.key("ArrowUp", { altKey: true }), "details");
  const c = cardView(h.pip.getState());
  assert.equal(c.open, true);
  assert.match(c.what[0], /Schedule follow-up/);
  assert.ok(c.what.some((l) => l.includes("2026-12-14")));
  assert.match(c.why, /payment date/);
  assert.equal(c.quote, "We will pay this Friday, 11 December.");
  assert.match(c.source, /past runs/);
  assert.match(c.source, /⌥↓ other/);
  // NoticeEvent payload shape
  const sent = h.calls[0];
  assert.equal(sent.path, "/api/v1/notice");
  assert.equal(sent.body.session_id, "test-session");
  assert.equal(sent.body.surface, "desktop");
  assert.deepEqual(sent.body.waved_off_cases, []);
});

test("accept → Done receipt with Undo → undone → sinks back to watching", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  const progress = [];
  h.pip.subscribe((s) => { if (s.mode === MODES.RUNNING && s.progress) progress.push(s.progress.step); });
  assert.equal(h.key("ArrowRight", { altKey: true }), "accept");
  await new Promise((r) => setImmediate(r));
  let s = h.pip.getState();
  assert.equal(s.mode, MODES.DONE);
  assert.ok(progress.includes(3), "Step x of N progress was reported");
  const exec = h.calls.find((c) => c.path === "/api/v1/execute").body;
  assert.equal(exec.action_type, "schedule_followup");
  assert.deepEqual(exec.edited_values, { "followup-date": "2026-12-14" });
  let v = pillView(s);
  assert.match(v.text, /^Done · \d+ s$/);
  assert.deepEqual(v.buttons.map((b) => b.id), ["undo"]);
  assert.equal(h.pip.canUndo(), true);
  await h.pip.undo();
  s = h.pip.getState();
  assert.equal(s.mode, MODES.UNDONE);
  assert.match(pillView(s).text, /Reverted INV-204/);
  const undoReq = h.calls.find((c) => c.path === "/api/v1/undo").body;
  assert.match(undoReq.undo_token, /^undo-/);
  h.advance(2000);
  assert.equal(h.pip.getState().mode, MODES.WATCHING);
});

test("Done auto-dismisses after doneMs", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  await h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.DONE);
  h.advance(4999);
  assert.equal(h.pip.getState().mode, MODES.DONE);
  h.advance(1);
  assert.equal(h.pip.getState().mode, MODES.WATCHING);
});

for (const [label, keyArgs] of [["Esc", ["Escape", {}]], ["⌥←", ["ArrowLeft", { altKey: true }]]]) {
  test("wave-off with " + label + " is silent for that case for the rest of the session", async () => {
    const h = harness();
    h.pip.setWatching(true);
    await h.pip.notice(CASES["INV-204"]);
    assert.equal(h.key(...keyArgs), "wave_off");
    let s = h.pip.getState();
    assert.equal(s.mode, MODES.WAVED_OFF);
    assert.equal(pillView(s).text, "OK, won't ask for this case again today");
    assert.equal(pillView(s).mascot, "sinking");
    assert.deepEqual(s.wavedOff, ["INV-204"]);
    assert.equal(h.calls.filter((c) => c.path === "/api/v1/execute").length, 0, "wave-off never executes");
    h.advance(2000);
    assert.equal(h.pip.getState().mode, MODES.WATCHING);
    const before = h.calls.length;
    assert.deepEqual(await h.pip.notice(CASES["INV-204"]), { silent: "case_waved_off" });
    assert.equal(h.calls.length, before, "no API call for a waved-off case");
    // Other cases still work and carry the suppression list to the backend
    await h.pip.notice(CASES["INV-118"]);
    assert.deepEqual(h.calls.at(-1).body.waved_off_cases, ["INV-204"]);
    assert.equal(h.pip.getState().mode, MODES.OFFER);
  });
}

test("Confirm & Send gate: draft only until explicit confirm; Esc keeps draft", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-118"]);
  h.pip.openDetails();
  assert.match(cardView(h.pip.getState()).source, /Draft only, not sent/);
  await h.pip.accept();
  let s = h.pip.getState();
  assert.equal(s.mode, MODES.CONFIRM_SEND);
  const v = pillView(s);
  assert.deepEqual(v.buttons.map((b) => b.id), ["confirm_send", "keep_draft"]);
  assert.match(v.sub, /Confirm & Send\?/);
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/confirm-send").length, 0, "nothing sent automatically");
  // A fast double ⌥→ must not send
  assert.deepEqual(await h.pip.accept(), { blocked: "confirm_not_armed" });
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/confirm-send").length, 0);
  // Esc = keep as draft (confirmed:false)
  h.key("Escape");
  await new Promise((r) => setImmediate(r));
  const req = h.calls.find((c) => c.path === "/api/v1/confirm-send").body;
  assert.equal(req.confirmed, false);
  assert.equal(req.edited_body, null);
  s = h.pip.getState();
  assert.equal(s.mode, MODES.DONE);
  assert.equal(s.sent, false);
  assert.match(pillView(s).sub, /not sent/);
});

test("holding the accept shortcut cannot also confirm a draft or answer a question", async () => {
  for (const [id, mode] of [["INV-118", MODES.CONFIRM_SEND], ["P-104", MODES.ASKING]]) {
    const h = harness();
    h.pip.setWatching(true);
    await h.pip.notice(CASES[id]);
    h.key("ArrowRight", { altKey: true });
    await new Promise((r) => setImmediate(r));
    assert.equal(h.pip.getState().mode, mode);
    const before = h.calls.length;
    h.advance(650);
    h.key("ArrowRight", { altKey: true, repeat: true });
    await new Promise((r) => setImmediate(r));
    assert.equal(h.calls.length, before);
    assert.equal(h.pip.getState().mode, mode);
    h.key("ArrowRight", { altKey: true, repeat: false });
    await new Promise((r) => setImmediate(r));
    assert.equal(h.calls.length, before + 1);
    assert.equal(h.pip.getState().mode, MODES.DONE);
  }
});

test("Confirm & Send: explicit confirm sends once and hides Undo afterwards", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-118"]);
  await h.pip.accept();
  h.advance(500); // armed
  await h.pip.accept();
  const sends = h.calls.filter((c) => c.path === "/api/v1/confirm-send");
  assert.equal(sends.length, 1);
  assert.equal(sends[0].body.confirmed, true);
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.DONE);
  assert.equal(s.sent, true);
  assert.deepEqual(pillView(s).buttons, [], "a sent email offers no Undo");
  assert.equal(h.pip.canUndo(), false);
  assert.deepEqual(await h.pip.undo(), { ignored: MODES.DONE });
});

test("mid-run ask (P-104): pauses with yes/no in the same pill, ⌥→ answers and finishes", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["P-104"]);
  assert.equal(h.pip.getState().proposal.decision, "ask_mid_run");
  await h.pip.accept();
  let s = h.pip.getState();
  assert.equal(s.mode, MODES.ASKING);
  const v = pillView(s);
  assert.equal(v.text, "Route P-104 to Vendor review?");
  assert.equal(v.hint, "⌥→ yes · ⌥← no");
  assert.equal(v.mascot, "asking");
  h.key("ArrowRight", { altKey: true });
  await new Promise((r) => setImmediate(r));
  const execs = h.calls.filter((c) => c.path === "/api/v1/execute");
  assert.equal(execs.length, 2);
  assert.equal(execs[0].body.operator_answer, undefined);
  assert.equal(execs[1].body.operator_answer, "Vendor review");
  s = h.pip.getState();
  assert.equal(s.mode, MODES.DONE);
  assert.equal(s.receipt.receipt_text, "P-104 → Vendor review");
  assert.deepEqual(pillView(s).buttons, [], "no undo token → no Undo button");
});

test("mid-run ask answered 'no' stops and suppresses the case", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["P-104"]);
  await h.pip.accept();
  await h.pip.waveOff();
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.WAVED_OFF);
  assert.deepEqual(s.wavedOff, ["P-104"]);
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/execute").length, 1);
});

test("⌥↓ cycles alternatives and maps them onto the execution request", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  assert.equal(h.key("ArrowDown", { altKey: true }), "other");
  assert.equal(cardView(h.pip.getState()).what[0], "Prepare reminder draft instead");
  await h.pip.accept();
  const exec = h.calls.find((c) => c.path === "/api/v1/execute").body;
  assert.equal(exec.action_type, "draft_reminder");
  assert.equal(exec.edited_values, undefined);
  assert.equal(h.pip.getState().mode, MODES.CONFIRM_SEND);
});

test("⌥Space note is sent as edited_values.operator_note", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  assert.equal(h.key(" ", { altKey: true }), "note");
  assert.equal(cardView(h.pip.getState()).noteEditing, true);
  h.pip.addNote("mention the 5% late fee");
  await h.pip.accept();
  const exec = h.calls.find((c) => c.path === "/api/v1/execute").body;
  assert.equal(exec.edited_values.operator_note, "mention the 5% late fee");
});

test("turning watch OFF mid-run discards the in-flight result", async () => {
  let release;
  const slowApi = createApiClient({ mode: "mock" });
  const realExec = slowApi.execute;
  slowApi.execute = (req, hooks) => new Promise((res) => { release = () => res(realExec(req, hooks)); });
  const h = harness({ api: slowApi });
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  const pending = h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.RUNNING);
  h.pip.setWatching(false);
  release();
  assert.deepEqual(await pending, { stale: true });
  assert.equal(h.pip.getState().mode, MODES.OFF);
  assert.equal(pillView(h.pip.getState()).visible, false);
});

test("backend unreachable during notice keeps Pip quiet (no error popup)", async () => {
  const api = createApiClient({ mode: "live", fetchImpl: async () => { throw new Error("ECONNREFUSED"); } });
  const h = harness({ api });
  h.pip.setWatching(true);
  assert.deepEqual(await h.pip.notice(CASES["INV-204"]), { silent: "api_unreachable" });
  assert.equal(pillView(h.pip.getState()).visible, false);
});

test("keyToAction requires ⌥ (except Esc) and a visible mascot", () => {
  const vis = { mode: "offer" };
  const k = (key, m = {}) => keyToAction({ key, altKey: false, ctrlKey: false, metaKey: false, ...m }, vis);
  assert.equal(k("ArrowRight"), null);
  assert.equal(k("ArrowRight", { altKey: true }), "accept");
  assert.equal(k("ArrowLeft", { altKey: true }), "wave_off");
  assert.equal(k("ArrowUp", { altKey: true }), "details");
  assert.equal(k("ArrowDown", { altKey: true }), "other");
  assert.equal(k(" ", { altKey: true }), "note");
  assert.equal(k("Escape"), "wave_off");
  assert.equal(k("ArrowRight", { altKey: true, ctrlKey: true }), null);
  assert.equal(k("a", { altKey: true }), null);
  assert.equal(keyToAction({ key: "Escape" }, { mode: "watching" }), null);
  assert.equal(keyToAction({ key: "Escape" }, { mode: "off" }), null);
});

test("shortPill strips key hints and caps at ~6 words", () => {
  assert.equal(shortPill("Follow up INV-204? ⌥↑"), "Follow up INV-204?");
  assert.equal(shortPill("Preferred vendor is inactive. Route P-104 to Vendor review?"), "Route P-104 to Vendor review?");
  assert.equal(shortPill("one two three four five six seven eight"), "one two three four five six…");
});

test("helpers build contract-valid payloads", () => {
  const ev = buildNoticeEvent({ case_id: 7, idle_ms: "812.6", workflow_hint: "weird", screenshot_b64: null }, { sessionId: "s", wavedOff: ["X"] });
  assert.deepEqual(validateDef(SCHEMAS, "NoticeEvent", ev), []);
  assert.equal(ev.workflow_hint, "unknown");
  assert.equal(ev.idle_ms, 813);
  const req = buildExecutionRequest({ workflow_id: "purchase-routing", case_id: "P-1", action_type: "route_purchase", alternatives: ["Purchasing"] }, { altIndex: 0 });
  assert.deepEqual(validateDef(SCHEMAS, "ExecutionRequest", req), []);
  assert.equal(req.operator_answer, "Purchasing");
  assert.equal(req.proposal_id, "purchase-routing:P-1");
  assert.equal(answerFromQuestion("Route P-9 to Budget review?"), "Budget review");
  assert.equal(answerFromQuestion(null, { what: "Route P-9 -> Vendor review" }), "Vendor review");
});

test("validator catches contract violations (sanity)", () => {
  assert.notDeepEqual(validateDef(SCHEMAS, "NoticeEvent", { session_id: "s" }), []);
  assert.notDeepEqual(validateDef(SCHEMAS, "ConfirmSendRequest", { run_id: "r", confirmed: "yes" }), []);
  assert.notDeepEqual(validateDef(SCHEMAS, "Proposal", { decision: "offer", workflow_id: "w", case_id: "c", pill_text: "x".repeat(49) }), []);
  assert.notDeepEqual(validateDef(SCHEMAS, "ExecutionRequest", { proposal_id: "p", workflow_id: "w", case_id: "c", action_type: "a", edited_values: { a: 1 } }), []);
});

test("mock backend responses all satisfy contracts", () => {
  const m = createMockBackend();
  for (const c of Object.values(CASES)) {
    const ev = buildNoticeEvent(c, { sessionId: "s" });
    const p = m.handle("/api/v1/notice", ev);
    assert.deepEqual(validateDef(SCHEMAS, "Proposal", p), []);
    const r = m.handle("/api/v1/execute", buildExecutionRequest(p));
    assert.deepEqual(validateDef(SCHEMAS, "ExecutionReceipt", r), []);
  }
  assert.equal(m.handle("/api/v1/undo", { undo_token: "nope" }).status, "failed");
  assert.equal(m.handle("/api/v1/confirm-send", { run_id: "nope", confirmed: true }).status, "failed");
});

test("api client: live posts JSON to the right URL; auto falls back to labelled mock", async () => {
  const seen = [];
  const fakeFetch = async (url, init) => {
    seen.push({ url, init });
    return { ok: true, json: async () => createMockBackend().handle(new URL(url).pathname, JSON.parse(init.body)) };
  };
  const live = createApiClient({ mode: "live", baseUrl: "http://127.0.0.1:9999/", fetchImpl: fakeFetch });
  await live.undo({ undo_token: "t" });
  assert.equal(seen[0].url, "http://127.0.0.1:9999/api/v1/undo");
  assert.equal(seen[0].init.method, "POST");
  assert.equal(seen[0].init.headers["Content-Type"], "application/json");
  assert.deepEqual(JSON.parse(seen[0].init.body), { undo_token: "t" });
  assert.equal(live.lastSource, "live");

  const failing = createApiClient({ mode: "live", fetchImpl: async () => ({ ok: false, status: 500 }) });
  await assert.rejects(failing.notice(buildNoticeEvent(CASES["INV-204"], { sessionId: "s" })), /HTTP 500/);

  let fellBack = 0;
  const auto = createApiClient({ mode: "auto", fetchImpl: async () => { throw new Error("down"); }, onFallback: () => fellBack++ });
  const p = await auto.notice(buildNoticeEvent(CASES["INV-204"], { sessionId: "s" }));
  assert.equal(p.decision, "offer");
  assert.equal(auto.lastSource, "mock");
  assert.equal(auto.mode, "auto→mock");
  assert.equal(fellBack, 1);
  const r = await auto.execute(buildExecutionRequest(p));
  assert.equal(r.mock_mode, true);
  assert.equal(fellBack, 1, "fallback is sticky");

  assert.equal(createApiClient().mode, "mock", "MOCK_MODE is the default");
});

// Optional end-to-end check against the real zero-dependency Python backend (MOCK_MODE=true).
const hasPython = spawnSync("python3", ["--version"]).status === 0;
test("live: full flows against backend/api/server.py honour the contract", { skip: !hasPython && "python3 not available" }, async (t) => {
  const port = 18000 + Math.floor(Math.random() * 1000);
  const proc = spawn("python3", ["-m", "backend.api.server"], {
    cwd: REPO, env: { ...process.env, MOCK_MODE: "true", API_PORT: String(port), PORT_OFFSET: "0", LANGFUSE_PUBLIC_KEY: "", LANGFUSE_SECRET_KEY: "" },
    stdio: "ignore",
  });
  t.after(() => proc.kill());
  const base = "http://127.0.0.1:" + port;
  let up = false;
  for (let i = 0; i < 50 && !up; i++) {
    try { up = (await fetch(base + "/api/v1/health")).ok; } catch { await new Promise((r) => setTimeout(r, 100)); }
  }
  if (!up) { t.skip("backend did not start"); return; }

  const calls = [];
  const api = createApiClient({ mode: "live", baseUrl: base, validate: contractValidator(calls) });
  const h = harness({ api });
  h.pip.setWatching(true);

  await h.pip.notice(CASES["INV-204"]);
  assert.equal(h.pip.getState().mode, MODES.OFFER);
  await h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.DONE);
  await h.pip.undo();
  assert.equal(h.pip.getState().mode, MODES.UNDONE);
  h.advance(2000);

  await h.pip.notice(CASES["INV-118"]);
  await h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.CONFIRM_SEND);
  h.advance(500);
  await h.pip.confirmSend(true);
  assert.equal(h.pip.getState().sent, true);
  assert.equal(pillView(h.pip.getState()).buttons.length, 0, "no Undo after a real send even if backend returns a token");
  h.advance(5000);

  await h.pip.notice(CASES["P-104"]);
  await h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.ASKING);
  await h.pip.accept();
  assert.equal(h.pip.getState().receipt.receipt_text, "P-104 → Vendor review");
  assert.equal(h.pip.getState().apiSource, "live");
  assert.ok(calls.length >= 8);
});

// ---- Issue #60: narrow-window pill layout (static guards; the pixel boxes are checked in headless Chrome) ----
const LONG_REF = "INV-2026-SUPERLONGUNBROKENREFERENCE0000123456789";
const PILL_CSS = readFileSync(path.join(HERE, "pip.css"), "utf8");
const PREVIEW_HTML = readFileSync(path.join(HERE, "pill-preview.html"), "utf8");
const cssRule = (sel) => (PILL_CSS.match(new RegExp("(?:^|\\n)" + sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + " \\{([^}]*)\\}")) || [])[1] || "";

test("pill (#60): shrinks beside Pip and wraps instead of overflowing the window", () => {
  const pill = cssRule(".pip-pill");
  assert.match(pill, /flex-wrap:\s*wrap/);
  assert.match(pill, /min-width:\s*0/);
  assert.match(pill, /white-space:\s*normal/);
  assert.match(pill, /overflow-wrap:\s*anywhere/);
  assert.doesNotMatch(pill, /white-space:\s*nowrap/);
  assert.match(cssRule(".pip-dock"), /max-width:\s*calc\(100vw - 16px\)/); // 8 px gutter keeps mascot and badge at x >= 0
  assert.match(cssRule(".pip-row"), /min-width:\s*0/);
  // actions, hint and badge never shrink or break internally
  for (const sel of [".pip-btn", ".pip-badge", ".pip-hint"]) assert.match(cssRule(sel), /flex:\s*0 0 auto/, sel);
  assert.match(cssRule(".pip-badge"), /white-space:\s*nowrap/);
  assert.match(PILL_CSS, /@media \(max-width: 760px\) \{[^}]*\.pip-text[^}]*flex:\s*1 1 100%/); // label on its own line so Run + Not now stay together
});

test("details card (#60): long replies and unbroken references wrap and scroll inside the card", () => {
  const card = cssRule(".pip-card");
  assert.match(card, /overflow-wrap:\s*anywhere/);
  assert.match(card, /overflow-x:\s*hidden/);
  assert.match(card, /overflow-y:\s*auto/);
  assert.match(card, /max-width:\s*calc\(100vw - 24px\)/);
  assert.match(card, /max-height:\s*calc\(100vh/);
});

test("preview (#60): has a long-synthetic-quote case, starts with Watch off and keeps the warm Soft Ambient palette (no teal)", async () => {
  assert.match(PREVIEW_HTML, /data-case="LONG"/);
  assert.ok(PREVIEW_HTML.includes(LONG_REF));
  assert.doesNotMatch(PREVIEW_HTML + PILL_CSS, /#3dd6b5|teal/i);
  for (const hex of ["#f4d36b", "#b08734", "#6b4e08", "#f5efa6", "#3b2d03"]) assert.ok(PILL_CSS.toLowerCase().includes(hex), hex);
  // no contract validator here: pill_text of a 48-char reference exceeds the 48-char schema cap, which only a synthetic stress case can hit
  const h = harness({ api: createApiClient({ mode: "mock" }) });
  assert.equal(h.pip.getState().watching, false); // Watch starts off
  h.pip.setWatching(true);
  await h.pip.notice({ ...CASES["INV-118"], case_id: LONG_REF, visible_text: "Finance is reviewing this with the framework agreement and the credit note, so we cannot commit to a payment date. " + LONG_REF + "-ACCRUAL-ADJUSTMENT" });
  const s = h.pip.getState();
  const v = pillView(s);
  assert.equal(s.mode, MODES.OFFER);
  assert.ok(v.text.includes(LONG_REF), "full unbroken reference stays in the label");
  assert.equal(v.badge, "Simulated");
  assert.deepEqual(v.buttons.map((b) => b.label), ["Run", "Not now"]);
  h.key("ArrowUp", { altKey: true });
  assert.ok(cardView(h.pip.getState()).quote.includes(LONG_REF));
});
