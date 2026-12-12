// Unit + contract tests for the Pip desktop pill. Run: node --test desktop/test_pill.mjs
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync, mkdtempSync, symlinkSync, unlinkSync, rmdirSync } from "node:fs";
import { tmpdir } from "node:os";
import { spawn, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";

import { mountPip } from "./pip-ui.mjs";
import { createFakeDocument } from "../browser/testing/fake-dom.mjs";
import { createApiClient } from "./api-client.mjs";
import { createMockBackend } from "./mock-backend.mjs";
import { validateDef, ENDPOINT_DEFS } from "./contract-validate.mjs";
import { keyToAction } from "./keys.mjs";
import { decideOffline, resolveToday, isoOf, GENERATED, portableSource, toNumber } from "./offline-rules.mjs";
import { renderBlock, spliceBlock, spliced, TARGETS } from "./gen-routines.mjs";
import {
  humanReason, learnedText, notesView, panelView, createWebSpeech,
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
    // Outcome reports are a best-effort side channel: validated like everything else, but kept out of the main call log.
    if (direction === "request") (p === "/api/v1/outcome" ? (calls.outcomes ||= []) : calls).push({ path: p, body: structuredClone(payload) });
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

test("only hosts with a panel controller mount History and Routines", () => {
  for (const supported of [false, true]) {
    const { pip } = harness();
    const doc = createFakeDocument();
    const controller = supported ? pip : { ...pip, togglePanel: undefined };
    const ui = mountPip(controller, { doc, win: {}, listenKeys: false });
    assert.equal(doc.querySelectorAll(".pip-tools").length, Number(supported));
    assert.equal(doc.querySelectorAll(".pip-panel").length, Number(supported));
    if (supported) {
      pip.togglePanel("history");
      assert.equal(ui.panel.hidden, false);
      pip.closePanel();
      assert.equal(ui.panel.hidden, true);
    }
    ui.destroy();
    assert.equal(doc.querySelectorAll(".pip-tools").length, 0);
  }
});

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
  assert.equal(v.text, "Follow up Mon 14 Dec?", "text comes from the routine card: the real next workday, not a fixed date");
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
  assert.equal(cardView(h.pip.getState()).what[0], "Prepare reminder draft");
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


// ---- issue #42: fallback mock derives from backend/recall/routines/*.json -----------------------------------------
const noticeEv = (text, extra = {}) => buildNoticeEvent({ workflow_hint: "invoice-follow-up", case_id: "INV-204", case_title: "Northwind Ltd", visible_text: text, reply_visible: true, idle_ms: 800, user_typing: false, ...extra }, { sessionId: "s" });
const mockNotice = (text, extra, opts) => createMockBackend(opts).handle("/api/v1/notice", noticeEv(text, extra));

test("offline generation preserves LF and CRLF targets and detects a changed decision block", () => {
  const block = renderBlock();
  assert.ok(!block.includes("\r"));
  for (const eol of ["\n", "\r\n"]) {
    const source = "before\r\n" + block.replace(/\n/g, eol) + "\nafter";
    const stale = source.replace("const GENERATED =", "const GENERATED = null ||");
    assert.notEqual(stale, source);
    assert.equal(spliceBlock(source, block), source);
    assert.equal(spliceBlock(stale, block), source);
  }
});

test("offline generator CLI checks the files even through a directory junction", () => {
  const tmp = mkdtempSync(path.join(tmpdir(), "pip-generator-"));
  const link = path.join(tmp, "desktop");
  try {
    symlinkSync(HERE, link, process.platform === "win32" ? "junction" : "dir");
    const result = spawnSync(process.execPath, [path.join(link, "gen-routines.mjs"), "--check"], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr + result.stdout);
    assert.match(result.stdout, /offline rules are up to date/);
  } finally {
    unlinkSync(link);
    rmdirSync(tmp);
  }
});

test("offline rules inside both mocks are in sync with desktop/offline-rules.mjs + backend/recall/routines/*.json (run node desktop/gen-routines.mjs)", () => {
  const block = renderBlock();
  for (const file of TARGETS) assert.equal(readFileSync(file, "utf8"), spliced(file, block), path.relative(REPO, file) + " has a stale generated block");
  assert.deepEqual(GENERATED.cards.map((c) => c.id), ["invoice-follow-up", "log-new-orders", "purchase-routing"]);
  assert.ok(block.includes(JSON.stringify(GENERATED)), "embedded cards are the backend cards");
  assert.ok(!/\bfetch\(|localhost|127\.0\.0\.1|mailto:|WebSocket|XMLHttpRequest|sendBeacon|https?:\/\/|[\w.+-]+@[\w.-]+\.[a-z]+/i.test(block), "the demo-site bundle check forbids these strings");
});

test("no new served module: every import of a shipped file is already in the fixed file lists (server ASSETS, chrome-extension, desktop-shell, demo-site)", () => {
  const server = readFileSync(path.join(REPO, "backend", "api", "server.py"), "utf8");
  const assets = new Set([...server.matchAll(/"(\/(?:browser|desktop)\/[^"]+)"/g)].map((m) => m[1]));
  for (const rel of ["browser/api-client.js", "browser/pip-browser.js", "browser/notice.js", "browser/ghost-overlay.js", "desktop/pill-state.mjs", "desktop/pip-ui.mjs",
    "desktop/mock-backend.mjs", "desktop/api-client.mjs", "desktop/keys.mjs"]) {
    const src = readFileSync(path.join(REPO, rel), "utf8");
    for (const m of src.matchAll(/^import [^;]*? from "(\.[^"]+)";/gms)) {
      const target = "/" + path.relative(REPO, path.resolve(REPO, path.dirname(rel), m[1])).replaceAll("\\", "/");
      assert.ok(assets.has(target), rel + " imports " + target + ", which no static allowlist ships");
    }
  }
  // the exact import graph of the two files bundled by demo-site / chrome-extension must not grow
  assert.deepEqual([...readFileSync(path.join(REPO, "desktop/pill-state.mjs"), "utf8").matchAll(/^import .* from "([^"]+)"/gm)].map((m) => m[1]), ["./keys.mjs"]);
  assert.deepEqual([...readFileSync(path.join(REPO, "desktop/mock-backend.mjs"), "utf8").matchAll(/^import /gm)], []);
  assert.deepEqual([...readFileSync(path.join(REPO, "browser/api-client.js"), "utf8").matchAll(/^import /gm)], []);
});

test("card regexes run on browsers without regex modifiers (Safari before 26, Node 20)", () => {
  assert.equal(portableSource("(?i:ab|c\\d)\\s*(?:x)"), "(?:[aA][bB]|[cC]\\d)\\s*(?:x)");
  assert.equal(portableSource("\\(?i:a"), "\\(?i:a", "an escaped parenthesis is not a group");
  const strings = (v) => typeof v === "string" ? [v] : v && typeof v === "object" ? Object.values(v).flatMap(strings) : [];
  const sources = strings(GENERATED).filter((s) => s.includes("(?i:"));
  assert.ok(sources.length >= 5);
  for (const s of sources) {
    const out = portableSource(s);
    assert.doesNotMatch(out, /\(\?i:/, s);
    new RegExp(out);
  }
});

test("reply dates and amounts match the Python engine (shared backend/tests/recall_shared.json)", () => {
  const { today, cases, amounts, notes } = JSON.parse(readFileSync(path.join(REPO, "backend", "tests", "recall_shared.json"), "utf8"));
  for (const { says, followup } of cases) {
    const p = decideOffline({ session_id: "d", surface: "browser", workflow_hint: "invoice-follow-up", case_id: "INV-204", case_title: "Fern Workshop",
      visible_text: says, idle_ms: 900, user_typing: false, reply_visible: true }, { today });
    const date = p.action_type === "schedule_followup" ? p.ghost_fields[0].value : null;
    assert.equal(date, followup, says);
  }
  for (const [note, expected] of notes) {
    const p = decideOffline({ session_id: "d", surface: "browser", workflow_hint: "invoice-follow-up", case_id: "INV-204", case_title: "Fern Workshop",
      visible_text: "We will pay on 11 December.", idle_ms: 900, user_typing: false, reply_visible: true, user_note: note }, { today });
    assert.equal(p.ghost_fields[0].value, expected || "2026-12-14", note);
  }
  for (const [raw, expected] of amounts) assert.equal(toNumber(raw), expected, raw);
});

test("offline rules reproduce EVERY example of every active routine card (no hardcoded regexes)", () => {
  let n = 0;
  const dir = path.join(REPO, "backend", "recall", "routines");
  const fullCards = readdirSync(dir).filter((f) => f.endsWith(".json")).sort().map((f) => JSON.parse(readFileSync(path.join(dir, f), "utf8")));
  for (const card of fullCards.filter((c) => c.status === "active")) {
    for (const opt of card.options) for (const ex of opt.examples || []) {
      const hint = card.where.workflow_hint;
      const known = ["invoice-follow-up", "purchase-routing"].includes(hint);
      const ev = { session_id: "ex", surface: known && card.where.surfaces.includes("browser") ? "browser" : "desktop", workflow_hint: known ? hint : "unknown",
        case_id: ex.case_id, case_title: ex.case_title || ex.case_id, visible_text: ex.says, idle_ms: 900, user_typing: false };
      if (card.limits && card.limits.screen_flag) ev[card.limits.screen_flag] = true;
      const p = decideOffline(ev, { today: ex.today || "2026-12-11" });
      const q = createMockBackend({ today: ex.today || "2026-12-11" }).handle("/api/v1/notice", ev); // the copy embedded in the mock
      const norm = (x) => JSON.stringify({ ...x, proposal_id: "", run_id: "" });
      assert.equal(norm(q), norm(p), "embedded mock matches the source engine: " + ex.case_id + " " + ex.says.slice(0, 40));
      const want = card.options.find((o) => o.id === ex.expect);
      const label = card.id + "/" + ex.expect + " " + JSON.stringify(ex.says).slice(0, 60);
      assert.deepEqual(validateDef(SCHEMAS, "Proposal", p), [], label);
      if (want.action.type === "none" || (want.always_ask && !want.safe_when_unsure)) {
        assert.equal(p.decision, "stay_silent", label);
        if (want.action.type === "none" && !want.catch_all) assert.equal(p.reason_silent, want.action.silent_reason, label);
      } else {
        assert.equal(p.decision, want.operator_must_confirm ? "ask_mid_run" : "offer", label);
        assert.equal(p.action_type, want.action.type, label);
        if (want.always_ask) assert.equal(p.kind, "question", label);
        if (want.action.type === "route_purchase") assert.match(p.what, new RegExp(want.action.queue), label);
        if (ex.followup) assert.equal(p.ghost_fields[0].value, ex.followup, label);
      }
      n++;
    }
  }
  assert.ok(n >= 20, "examples checked: " + n);
});

test("fallback mock: 'We paid this on Tuesday' stays silent, resend stays silent, dates are parsed", () => {
  const paid = mockNotice("We paid this on Tuesday, can you check?");
  assert.equal(paid.decision, "stay_silent");
  assert.equal(paid.reason_silent, "payment_already_made");
  assert.equal(paid.why, "says already paid");
  assert.equal(humanReason(paid), "says already paid");
  assert.deepEqual(validateDef(SCHEMAS, "Proposal", paid), []);
  const resend = mockNotice("Can you resend the invoice? We can't find it.");
  assert.equal(resend.reason_silent, "not_a_payment_reply");
  assert.deepEqual(validateDef(SCHEMAS, "Proposal", resend), []);
  assert.equal(mockNotice("Please resend the invoice, then we will pay on 18 December.").reason_silent, "not_a_payment_reply");
  const dated = mockNotice("We will pay on 18 December.");
  assert.equal(dated.ghost_fields[0].value, "2026-12-21");
  assert.match(dated.what, /Mon 21 Dec/);
  assert.equal(mockNotice("We will pay this Friday, 11 December.").ghost_fields[0].value, "2026-12-14");
  assert.equal(mockNotice("We will pay on 2 December.").reason_silent, "date_in_past");
  assert.equal(isoOf(resolveToday("2026-12-14")), "2026-12-14");
  assert.equal(mockNotice("We will pay this Friday, 11 December.", {}, { today: "2026-12-15" }).reason_silent, "date_in_past", "today is injectable");
  const q = mockNotice("We will pay next week.");
  assert.equal(q.kind, "question");
  assert.ok(q.alternatives.length >= 1);
  assert.ok(q.pill_text.endsWith("⌥→"), "ONE accept key in every pill: " + q.pill_text);
  assert.ok(![paid, resend, dated, q].some((p) => /⌥↑/.test(p.pill_text)));
});

test("fallback mock: purchase routing facts come from the card + case records", () => {
  const m = createMockBackend();
  const ask = (id, text = "") => m.handle("/api/v1/notice", buildNoticeEvent({ workflow_hint: "purchase-routing", case_id: id, visible_text: text, facts_visible: true, idle_ms: 800, user_typing: false }, { sessionId: "s" }));
  assert.equal(ask("P-104").decision, "ask_mid_run");
  assert.match(ask("P-104").what, /Vendor review/);
  assert.equal(ask("P-101").decision, "offer");
  assert.match(ask("P-101").what, /Purchasing/);
  assert.match(ask("P-103").what, /Budget review/);
  assert.equal(ask("P-104", "").evidence_quote === null || typeof ask("P-104").evidence_quote === "string", true);
});

// ---- issue #42: silence is invisible, History keeps it ----------------------------------------------------------------
test("held back: stay_silent never shows a note or pill; it is written to History only and readable in the panel", async () => {
  const h = harness();
  h.pip.setWatching(true);
  const res = await h.pip.notice({ ...CASES["INV-204"], case_id: "INV-342", case_title: "Linden Supply", visible_text: "We paid this on Tuesday, can you check?" });
  assert.deepEqual(res, { silent: "payment_already_made" });
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.WATCHING);
  assert.equal(pillView(s).visible, false);
  assert.equal(cardView(s).open, false);
  assert.deepEqual(notesView(s), [], "no 'held back' note");
  assert.deepEqual(s.history.map((e) => [e.case_id, e.text]), [["INV-342", "stayed quiet: says already paid"]]);
  assert.equal(panelView(s).open, false);
  h.pip.togglePanel("history");
  const pv = panelView(h.pip.getState());
  assert.equal(pv.open, true);
  assert.deepEqual(pv.history.map((e) => e.text), ["INV-342 · stayed quiet: says already paid"]);
  // Local guards and "screen not ready" are not decisions Pip made: nothing to log.
  await h.pip.notice({ ...CASES["INV-204"], user_typing: true });
  await h.pip.notice({ ...CASES["INV-204"], reply_visible: false });
  assert.equal(h.pip.getState().history.length, 1);
  // Resend request: also silent + logged.
  await h.pip.notice({ ...CASES["INV-204"], case_id: "INV-322", visible_text: "Can you resend the invoice? We can't find it." });
  assert.equal(h.pip.getState().history[0].text, "stayed quiet: asks for the invoice, no payment promise");
  assert.equal(h.pip.getState().mode, MODES.WATCHING);
});

// ---- issue #42: question pill, learned/done notes, repeat prompt -----------------------------------------------------------
const VAGUE_NEXT_WEEK = { ...CASES["INV-118"], visible_text: "We will pay next week." };

test("question pill: medium-sure offer is a question with clickable choices (safe default + alternatives)", async () => {
  const h = harness();
  h.pip.setWatching(true);
  const { proposal } = await h.pip.notice(VAGUE_NEXT_WEEK);
  assert.equal(proposal.kind, "question");
  const v = pillView(h.pip.getState());
  assert.equal(v.text, "No exact day. Draft reminder?");
  assert.equal(v.hint, "⌥→");
  assert.deepEqual(v.choices.map((c) => c.label), ["Yes", "Schedule follow-up"]);
  assert.equal(v.choices[0].primary, true);
  assert.deepEqual(v.buttons.map((b) => b.id), ["wave_off"]);
  // alternative chosen: runs that alternative immediately
  const r = await h.pip.choose(0);
  assert.equal(h.calls.find((c) => c.path === "/api/v1/execute").body.action_type, "schedule_followup");
  assert.equal(h.pip.getState().mode, MODES.DONE);
  assert.ok(r.receipt);

  const h2 = harness();
  h2.pip.setWatching(true);
  await h2.pip.notice(VAGUE_NEXT_WEEK);
  await h2.pip.choose(-1); // safe default = the draft, which still waits for Confirm & Send
  assert.equal(h2.calls.find((c) => c.path === "/api/v1/execute").body.action_type, "draft_reminder");
  assert.equal(h2.pip.getState().mode, MODES.CONFIRM_SEND);
  assert.deepEqual((await harness().pip.choose(5)), { ignored: "off" });
});

test("learned note: 'Learned: … · Undo' is a quiet note (no pill, no mascot) and Undo reports undo_learning", async () => {
  const learnedP = { proposal_id: "p", decision: "stay_silent", reason_silent: "learned", workflow_id: "invoice-follow-up", case_id: "INV-342", action_type: "none", pill_text: "", what: "Learned: already paid -> stay quiet", why: "", kind: "learned_note", learned_id: "L1" };
  assert.deepEqual(validateDef(SCHEMAS, "Proposal", learnedP), []);
  const calls = [];
  const api = createApiClient({ mode: "mock", validate: contractValidator(calls) });
  const h = harness({ api });
  h.pip.setWatching(true);
  assert.deepEqual(h.pip.present(learnedP), { note: "learned" });
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.WATCHING);
  assert.equal(pillView(s).visible, false);
  assert.equal(pillView(s).mascot, "hidden");
  assert.deepEqual(notesView(s), [{ id: s.notes[0].id, kind: "learned", text: "Learned: already paid -> stay quiet", undo: "Undo" }]);
  assert.equal(learnedText({ what: "already paid -> stay quiet" }), "Learned: already paid -> stay quiet");
  assert.deepEqual(await h.pip.undoNote(s.notes[0].id), { undone: "learned" });
  assert.deepEqual(h.pip.getState().notes, []);
  assert.deepEqual(calls.outcomes.map((c) => [c.body.kind, c.body.learned_id]), [["undo_learning", "L1"]]);
  assert.match(h.pip.getState().history[0].text, /undid: already paid/);
  // fades on its own
  h.pip.present({ ...learnedP, learned_id: "L2" });
  assert.equal(h.pip.getState().notes.length, 1);
  h.advance(12001);
  assert.equal(h.pip.getState().notes.length, 0);
});

test("done-on-its-own note: 'Done: follow-up Mon 14 Dec · Undo' with a working Undo", async () => {
  const h = harness();
  h.pip.setWatching(true);
  const r = await h.api.execute({ proposal_id: "p", workflow_id: "invoice-follow-up", case_id: "INV-204", action_type: "schedule_followup", edited_values: { "followup-date": "2026-12-14" } });
  h.pip.noteDone({ text: "follow-up Mon 14 Dec", undo_token: r.undo_token, case_id: "INV-204" });
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.WATCHING, "no pop-up");
  assert.deepEqual(notesView(s).map((n) => [n.text, n.undo]), [["Done: follow-up Mon 14 Dec", "Undo"]]);
  assert.deepEqual(await h.pip.undoNote(s.notes[0].id), { undone: "done" });
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/undo").length, 1);
  assert.deepEqual(h.pip.getState().notes, []);
  h.pip.noteDone({ text: "something", case_id: "INV-1" });
  assert.equal(notesView(h.pip.getState())[0].undo, "", "no Undo without an undo token");
});

test("repeat prompt: 'Same for the other 3?' asks first, nothing runs as a batch; no 'Save as routine?' pop-up", async () => {
  const targets = [{ case_id: "INV-301", label: "Acme" }, { case_id: "INV-302", label: "Birch" }, { case_id: "INV-303", label: "Cedar" }];
  const repeat = { proposal_id: "p-r", decision: "offer", workflow_id: "invoice-follow-up", case_id: "INV-204", action_type: "schedule_followup", pill_text: "Same for the other 3? ⌥→", what: "Schedule follow-up", why: "Same as INV-204", kind: "repeat_offer", repeat_targets: targets, ghost_fields: [], alternatives: [] };
  assert.deepEqual(validateDef(SCHEMAS, "Proposal", repeat), []);
  const seen = [];
  const calls = [];
  const h = harness({ api: createApiClient({ mode: "mock", validate: contractValidator(calls) }), opts: { reportOutcomes: true, onRepeat: (t) => seen.push(...t.map((x) => x.case_id)) } });
  h.pip.setWatching(true);
  h.pip.present(repeat);
  let v = pillView(h.pip.getState());
  assert.equal(v.text, "Same for the other 3?");
  assert.equal(v.hint, "⌥→");
  assert.deepEqual(v.buttons.map((b) => b.id), ["accept", "wave_off"]);
  assert.ok(!/save as/i.test(JSON.stringify(v) + JSON.stringify(cardView({ ...h.pip.getState(), detailsOpen: true }))), "no 'Save as routine?' pop-up");
  assert.match(cardView({ ...h.pip.getState(), detailsOpen: true }).what.join(" "), /Cases: Acme, Birch, Cedar/);
  assert.equal(h.key("ArrowRight", { altKey: true }), "accept");
  await new Promise((r) => setImmediate(r));
  assert.deepEqual(seen, ["INV-301", "INV-302", "INV-303"]);
  assert.equal(calls.filter((c) => c.path === "/api/v1/execute").length, 0, "nothing runs as a batch");
  assert.deepEqual(calls.outcomes.map((c) => [c.body.kind, c.body.detail]), [["accepted", "repeat"]]);
  assert.equal(h.pip.getState().mode, MODES.WATCHING);
  assert.deepEqual(h.pip.getState().notes.map((n) => n.text), ["OK, checking the other 3 one by one"]);
  // "No"
  h.pip.present({ ...repeat, case_id: "INV-205" });
  await h.pip.waveOff();
  assert.equal(calls.outcomes.at(-1).body.kind, "waved_off");
});

test("one accept key everywhere: pills for follow-up, draft, question and purchase all advertise ⌥→", async () => {
  for (const c of [CASES["INV-204"], CASES["INV-118"], VAGUE_NEXT_WEEK, CASES["P-104"]]) {
    const h = harness();
    h.pip.setWatching(true);
    await h.pip.notice(c);
    const v = pillView(h.pip.getState());
    assert.equal(v.hint === "⌥→" || v.hint.startsWith("⌥→ yes"), true, c.case_id + " hint " + v.hint);
    assert.ok(!/⌥[↑↓←]/.test(v.text), "pill text carries no key hint: " + v.text);
    assert.equal(h.key("ArrowUp", { altKey: true }), "details");
    assert.equal(h.pip.getState().mode, MODES.OFFER, "⌥↑ never accepts");
    assert.equal(h.key("Enter"), null);
    assert.equal(h.key("Tab"), null);
    assert.equal(h.key("ArrowRight", { altKey: true }), "accept");
  }
  assert.ok(createMockBackend().handle("/api/v1/notice", noticeEv("We will pay this Friday, 11 December.")).pill_text.endsWith("⌥→"));
});

// ---- issue #42: typed (and optional voice) user_note ------------------------------------------------------------------
test("⌥Space typed note is sent as user_note with the next notice; the offer updates before anything runs", async () => {
  const h = harness();
  h.pip.setWatching(true);
  const { proposal: first } = await h.pip.notice(CASES["INV-204"]);
  assert.equal(first.ghost_fields[0].value, "2026-12-14");
  assert.equal(h.key(" ", { altKey: true }), "note");
  h.pip.addNote("set it for Wednesday");
  await new Promise((r) => setImmediate(r));
  const notices = h.calls.filter((c) => c.path === "/api/v1/notice");
  assert.equal(notices.length, 2);
  assert.equal(notices[1].body.user_note, "set it for Wednesday");
  assert.equal(notices[1].body.in_reply_to, first.proposal_id);
  assert.deepEqual(validateDef(SCHEMAS, "NoticeEvent", notices[1].body), []);
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/execute").length, 0, "nothing ran yet");
  const s = h.pip.getState();
  assert.equal(s.mode, MODES.OFFER);
  assert.equal(s.proposal.ghost_fields[0].value, "2026-12-16", "Wed 16 Dec: Pip shows what it understood");
  const c = cardView(s);
  assert.equal(c.open, true);
  assert.match(c.why, /Your note: "set it for Wednesday"/);
  assert.match(c.what[0], /Wed 16 Dec/);
  await h.pip.accept();
  const exec = h.calls.find((x) => x.path === "/api/v1/execute").body;
  assert.equal(exec.edited_values["followup-date"], "2026-12-16");
  assert.equal(exec.edited_values.operator_note, undefined, "an understood note is not applied twice");
});

test("typed note on a draft adds one line; unclear notes stay a question and still reach the executor; 'not now' cancels", async () => {
  const h = harness();
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-118"]);
  h.pip.addNote("also mention the 5% late fee");
  await new Promise((r) => setImmediate(r));
  assert.match(h.pip.getState().proposal.ghost_fields[0].value, /The 5% late fee\.\n\nBest regards/);
  assert.equal(h.pip.getState().proposal.requires_send_confirmation, true, "a note never removes the send confirmation");
  await h.pip.accept();
  assert.equal(h.pip.getState().mode, MODES.CONFIRM_SEND);

  const h2 = harness();
  h2.pip.setWatching(true);
  await h2.pip.notice(CASES["INV-204"]);
  h2.pip.addNote("mention the 5% late fee"); // a follow-up has no draft: Pip asks back instead of guessing
  await h2.pip.accept();
  assert.equal(h2.calls.find((x) => x.path === "/api/v1/execute").body.edited_values.operator_note, "mention the 5% late fee");

  const h3 = harness();
  h3.pip.setWatching(true);
  await h3.pip.notice(CASES["INV-204"]);
  h3.pip.addNote("not now");
  await new Promise((r) => setImmediate(r));
  assert.equal(h3.pip.getState().mode, MODES.WAVED_OFF);
  assert.equal(h3.calls.filter((c) => c.path === "/api/v1/execute").length, 0);
  assert.ok(h3.pip.getState().history.some((e) => /cancelled by note/.test(e.text)));

  const h4 = harness();
  h4.pip.setWatching(true);
  await h4.pip.notice(CASES["INV-204"]);
  h4.pip.addNote("send it right away without asking"); // Pip never drops Confirm & Send
  await new Promise((r) => setImmediate(r));
  assert.equal(h4.pip.getState().proposal.kind, "question");
});

test("optional voice: a recogniser feeds the same typed-note path; without speech support only typing is offered", async () => {
  assert.equal(createWebSpeech({}), null, "no Web Speech API: no mic");
  let result;
  const fakeRec = class { start() { this.onresult({ results: [[{ transcript: "set it for Wednesday" }]] }); this.onend(); } stop() {} };
  const speech = createWebSpeech({ webkitSpeechRecognition: fakeRec });
  assert.equal(speech.supported, true);
  speech.start((t) => { result = t; }, () => {});
  assert.equal(result, "set it for Wednesday");

  const h = harness({ opts: { speech } });
  h.pip.setWatching(true);
  await h.pip.notice(CASES["INV-204"]);
  assert.equal(h.pip.speechAvailable, true);
  h.pip.startNote();
  h.pip.startNote(); // second ⌥Space toggles listening
  await new Promise((r) => setImmediate(r));
  assert.equal(h.pip.getState().listening, false, "the fake recogniser answered at once");
  assert.equal(h.calls.filter((c) => c.path === "/api/v1/notice").at(-1).body.user_note, "set it for Wednesday");
  assert.equal(pillView({ ...h.pip.getState(), listening: true }).mascot, "listening");
  assert.equal(harness().pip.speechAvailable, false);
});

// ---- issue #42: Routines view (plain sentences, suggested "new, asks first", learned with Undo, delete) -----------------
test("Routines view: plain-sentence cards from the cards, suggested routines marked and deletable, learned items with Undo", async () => {
  const mock = createMockBackend();
  const calls = [];
  const api = createApiClient({ mode: "mock", mock, validate: contractValidator(calls) });
  const h = harness({ api });
  mock.addSuggestedRoutine({ id: "suggested-1", title: "Follow up when customer names a date", summary: "Ask me first: on.", rules: ["When a customer names a date → set a follow-up for the next workday."] });
  mock.addLearned({ id: "L9", name: "already paid -> stay quiet", routine_id: "invoice-follow-up", learned_from: "INV-342", status: "pending" });
  h.pip.togglePanel("routines");
  await new Promise((r) => setImmediate(r));
  let pv = panelView(h.pip.getState());
  assert.equal(pv.tab, "routines");
  assert.deepEqual(pv.routines.map((r) => r.id), ["invoice-follow-up", "log-new-orders", "purchase-routing", "suggested-1"]);
  const inv = pv.routines[0];
  assert.equal(inv.summary, "Ask me first: on.");
  assert.ok(inv.rules.every((r) => /^When .+ → .+\.$/.test(r)), inv.rules.join("\n"));
  assert.ok(inv.rules.some((r) => /set a follow-up for the next workday/.test(r)));
  assert.equal(inv.badge, "");
  assert.equal(inv.deletable, false);
  assert.deepEqual(inv.learned.map((l) => [l.id, l.pending]), [["L9", true]]);
  const sug = pv.routines[3];
  assert.equal(sug.badge, "new, asks first");
  assert.equal(sug.deletable, true);

  await h.pip.undoLearning("L9", "INV-342");
  pv = panelView(h.pip.getState());
  assert.deepEqual(pv.routines[0].learned, [], "an undone learned item leaves the card");
  assert.deepEqual(calls.outcomes.map((c) => [c.body.kind, c.body.learned_id]), [["undo_learning", "L9"]]);

  assert.deepEqual(await h.pip.deleteRoutine("suggested-1"), { ok: true, source: "mock" });
  assert.deepEqual(panelView(h.pip.getState()).routines.map((r) => r.id), ["invoice-follow-up", "log-new-orders", "purchase-routing"]);
  h.pip.togglePanel("routines");
  assert.equal(panelView(h.pip.getState()).open, false);
});

test("routines/outcome calls never flip a live session to the mock (main's server has no such routes yet)", async () => {
  const seen = [];
  const fetchImpl = async (url, init) => {
    seen.push({ url, method: init.method });
    if (/\/api\/v1\/notice$/.test(url)) return { ok: true, json: async () => createMockBackend().handle("/api/v1/notice", JSON.parse(init.body)) };
    return { ok: false, status: 404 };
  };
  const auto = createApiClient({ mode: "auto", fetchImpl });
  const out = await auto.outcome({ session_id: "s", case_id: "c", kind: "accepted" });
  assert.deepEqual(out, { ok: true });
  const r = await auto.routines();
  assert.equal(r.source, "mock");
  assert.ok(r.items.length >= 3);
  assert.equal(seen.find((x) => x.url.endsWith("/api/v1/routines")).method, "GET");
  await auto.notice(noticeEv("We will pay this Friday, 11 December."));
  assert.equal(auto.lastSource, "live", "a 404 on /outcome or /routines is not sticky");
  assert.equal(auto.mode, "auto");
  const live = createApiClient({ mode: "live", fetchImpl });
  await assert.rejects(live.routines(), /HTTP 404/);
  assert.deepEqual(await live.deleteRoutine("x"), { ok: false, reason: "no_endpoint" });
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
  await h.pip.notice({ ...CASES["INV-118"], case_id: LONG_REF, visible_text: "We are looking into this and expect to pay soon. " + LONG_REF + "-ACCRUAL-ADJUSTMENT" });
  const s = h.pip.getState();
  const v = pillView(s);
  assert.equal(s.mode, MODES.OFFER);
  assert.ok(v.text.includes(LONG_REF), "full unbroken reference stays in the label");
  assert.equal(v.badge, "Simulated");
  assert.deepEqual(v.buttons.map((b) => b.label), ["Run", "Not now"]);
  h.key("ArrowUp", { altKey: true });
  assert.ok(cardView(h.pip.getState()).quote.includes(LONG_REF));
});
