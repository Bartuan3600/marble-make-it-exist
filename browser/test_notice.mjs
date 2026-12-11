import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { buildNoticeEvent, shouldSendNotice, createNoticeDetector, MIN_IDLE_MS } from "./notice.js";
import { createGhostSession, applyGhostFields, clearGhostFields } from "./ghost-overlay.js";
import { createPipClient, mockNotice, mockExecute, mockConfirmSend, mockUndo, failedReceipt, buildExecutionRequest } from "./api-client.js";
import { mountPipBrowser, keyAction, isTypingKey } from "./pip-browser.js";
import { createFakeClock, createDesk, key, flush } from "./testing/fake-dom.mjs";
import { createValidator } from "./testing/schema-lite.mjs";

const schemas = JSON.parse(readFileSync(fileURLToPath(new URL("../contracts/schemas.json", import.meta.url)), "utf8"));
const validate = createValidator(schemas);
const assertValid = (name, value) => assert.deepEqual(validate(name, value), [], name + " must match contracts/schemas.json");

// ---- shared fixtures -------------------------------------------------------------------------
const FRIDAY = "Thanks for checking. We will pay this Friday, 11 December.";
const VAGUE = "We are looking into this and expect to pay soon.";

const followupProposal = (caseId = "INV-204") => ({
  proposal_id: "prop-1",
  decision: "offer",
  reason_silent: null,
  workflow_id: "invoice-follow-up",
  playbook_version: 1,
  case_id: caseId,
  action_type: "schedule_followup",
  pill_text: "Follow up " + caseId + "? ⌥→",
  what: "Schedule follow-up: Mon 14 Dec (2026-12-14)",
  why: "Reply names a payment date -> follow up next workday",
  evidence_quote: FRIDAY,
  source_summary: "From 2 past runs",
  confidence: 0.93,
  ghost_fields: [{ field_id: "followup-date", label: "Follow-up date", value: "2026-12-14" }],
  requires_send_confirmation: false,
  alternatives: [],
});
const draftProposal = (caseId = "INV-118") => ({
  ...followupProposal(caseId),
  proposal_id: "prop-2",
  action_type: "draft_reminder",
  pill_text: "Draft reminder " + caseId + "? ⌥→",
  evidence_quote: VAGUE,
  requires_send_confirmation: true,
  ghost_fields: [{ field_id: "reminder-draft", label: "Reminder draft", value: "Hi Alder Studio,\n\nCould you share the payment date?\n\nBest regards," }],
});
const receiptFor = (req, status = "done") => ({
  run_id: "run-1", status, case_id: req.case_id, executor_mode: "mock", mock_mode: true,
  receipt_text: "Follow-up on " + (req.edited_values["followup-date"] || "?"), elapsed_ms: 3,
  steps: [{ index: 1, label: "Set date", status: "done" }], undo_token: "undo-1",
});

/** Fake fetch that records every call; responders can be swapped per test (may return promises). */
function makeFetch({
  notice = (b) => followupProposal(b.case_id),
  execute = (b) => receiptFor(b),
  confirm = (b) => ({ run_id: b.run_id, status: "done", case_id: "INV-118", executor_mode: "mock", mock_mode: false,
    receipt_text: b.confirmed ? "Reminder sent for INV-118" : "Kept as draft for INV-118 (not sent)", elapsed_ms: 2,
    steps: [{ index: 1, label: "x", status: "done" }], undo_token: "undo-still-there" }),
  undo = (b) => ({ run_id: "run-1", status: "undone", case_id: "INV-204", executor_mode: "mock", mock_mode: false,
    receipt_text: "Reverted INV-204 back to Open", elapsed_ms: 1, steps: [{ index: 1, label: "Restore", status: "done" }], undo_token: null }),
  fail = false,
} = {}) {
  const calls = [];
  const impl = async (url, init) => {
    const body = init.body ? JSON.parse(init.body) : null;
    calls.push({ url, body });
    if (fail) throw new TypeError("fetch failed");
    const path = new URL(url).pathname.replace(/^.*(\/api\/v1\/)/, "$1");
    const fn = { "/api/v1/notice": notice, "/api/v1/execute": execute, "/api/v1/confirm-send": confirm, "/api/v1/undo": undo }[path];
    const data = fn ? await fn(body) : null;
    return { ok: data !== null, status: data !== null ? 200 : 404, json: async () => data };
  };
  return { impl, calls, of: (p) => calls.filter((c) => new URL(c.url).pathname.endsWith(p)) };
}

function mount({ desk = createDesk(), fetchApi = makeFetch(), clock = createFakeClock(), watching = true, mockMode, ...rest } = {}) {
  const ctl = mountPipBrowser({
    doc: desk.doc, win: {}, fetchImpl: fetchApi.impl, watching, mockMode,
    now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer, ...rest,
  });
  return { ctl, desk, fetchApi, clock };
}
const q = (desk, sel) => desk.doc.querySelector(sel);
const pillEl = (desk) => q(desk, ".pip-pill");
const pillText = (desk) => pillEl(desk).children.map((c) => c.textContent).join(" ");
const pillVisible = (desk) => !pillEl(desk).hidden;
const pillButtons = (desk) => pillEl(desk).children.filter((c) => c.dataset.action).map((c) => c.dataset.action);
const pillButton = (desk, id) => pillEl(desk).children.find((c) => c.dataset.action === id);
const cardEl = (desk) => q(desk, ".pip-card");
const cardVisible = (desk) => !cardEl(desk).hidden;
const cardText = (desk) => cardEl(desk).all().map((c) => c.textContent).join(" | ");
const mode = (env) => env.ctl.getState().mode;
/** Click "Read latest reply" and let the 600 ms idle window pass. */
async function readReplyAndWait(env, ms = MIN_IDLE_MS) {
  env.desk.read.fire("click");
  await env.clock.advance(ms);
  await flush();
}
const deferred = () => { let resolve; const promise = new Promise((r) => { resolve = r; }); return { promise, resolve }; };

// ---- 1. original guard behaviour (kept) ------------------------------------------------------
test("stays silent when watching is OFF or user is typing", () => {
  assert.deepEqual(
    shouldSendNotice({ watching: false, replyVisible: true, idleMs: 900, userTyping: false, caseId: "INV-204" }),
    { allow: false, reason: "watching_off" },
  );
  assert.deepEqual(
    shouldSendNotice({ watching: true, replyVisible: true, idleMs: 900, userTyping: true, caseId: "INV-204" }),
    { allow: false, reason: "user_typing" },
  );
});

test("suppresses waved-off cases and fires once idle >= 600ms", () => {
  assert.deepEqual(
    shouldSendNotice({ watching: true, replyVisible: true, idleMs: 800, userTyping: false, caseId: "INV-118", wavedOffCases: ["INV-118"] }),
    { allow: false, reason: "case_waved_off" },
  );
  assert.deepEqual(
    shouldSendNotice({ watching: true, replyVisible: true, idleMs: 650, userTyping: false, caseId: "INV-204", wavedOffCases: ["INV-118"] }),
    { allow: true, reason: null },
  );
  const evt = buildNoticeEvent({ sessionId: "sess-1", caseId: "INV-204", caseTitle: "Fern Workshop", visibleText: "We will pay Friday.", replyVisible: true, idleMs: 650, userTyping: false });
  assert.equal(evt.surface, "browser");
  assert.equal(evt.workflow_hint, "invoice-follow-up");
  assertValid("NoticeEvent", evt);
});

test("guard: boundary at exactly 600 ms, reply must be visible, cooldown and open offer suppress", () => {
  const base = { watching: true, replyVisible: true, idleMs: 600, userTyping: false, caseId: "INV-204" };
  assert.equal(shouldSendNotice(base).allow, true);
  assert.deepEqual(shouldSendNotice({ ...base, idleMs: 599 }), { allow: false, reason: "idle_below_threshold" });
  assert.deepEqual(shouldSendNotice({ ...base, replyVisible: false }), { allow: false, reason: "reply_not_visible" });
  assert.deepEqual(shouldSendNotice({ ...base, nowMs: 100, cooldownUntil: { "INV-204": 200 } }), { allow: false, reason: "case_cooldown" });
  assert.equal(shouldSendNotice({ ...base, nowMs: 200, cooldownUntil: { "INV-204": 200 } }).allow, true);
  assert.deepEqual(shouldSendNotice({ ...base, offerActive: true }), { allow: false, reason: "offer_active" });
});

// ---- 2. detector: trigger after reply read + >= 600 ms idle ------------------------------------
function detectorEnv(extra = {}) {
  const clock = createFakeClock();
  const sent = [];
  const suppressed = [];
  const snap = { caseId: "INV-204", caseTitle: "Fern Workshop", visibleText: FRIDAY, replyVisible: true };
  const detector = createNoticeDetector({
    sessionId: "sess-test", getSnapshot: () => ({ ...snap }), send: (e) => sent.push(e),
    onSuppressed: (reason, caseId) => suppressed.push([reason, caseId]),
    now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer, watching: true, ...extra,
  });
  return { clock, sent, suppressed, snap, detector };
}

test("trigger: fires once after reply read + >= 600 ms idle with a contract-valid NoticeEvent", async () => {
  const { clock, sent, detector } = detectorEnv();
  detector.onReplyRead();
  await clock.advance(599);
  assert.equal(sent.length, 0, "must not fire before 600 ms");
  await clock.advance(1);
  assert.equal(sent.length, 1);
  const evt = sent[0];
  assertValid("NoticeEvent", evt);
  assert.equal(evt.surface, "browser");
  assert.equal(evt.case_id, "INV-204");
  assert.equal(evt.reply_visible, true);
  assert.equal(evt.user_typing, false);
  assert.ok(evt.idle_ms >= MIN_IDLE_MS);
  await clock.advance(5000);
  assert.equal(sent.length, 1, "one notice per reply read");
});

test("trigger: any user activity restarts the idle window (never under 600 ms idle)", async () => {
  const { clock, sent, detector } = detectorEnv();
  detector.onReplyRead();
  await clock.advance(400);
  detector.noteActivity({ typing: false }); // e.g. mouse move
  await clock.advance(599);
  assert.equal(sent.length, 0);
  await clock.advance(1);
  assert.equal(sent.length, 1);
  assert.ok(sent[0].idle_ms >= 600);
});

test("trigger: nothing fires while watching is OFF, and turning it OFF cancels a pending notice", async () => {
  const off = detectorEnv({ watching: false });
  off.detector.onReplyRead();
  await off.clock.advance(5000);
  assert.equal(off.sent.length, 0);
  assert.deepEqual(off.suppressed[0], ["watching_off", "INV-204"]);

  const on = detectorEnv();
  on.detector.onReplyRead();
  await on.clock.advance(300);
  on.detector.setWatching(false);
  await on.clock.advance(2000);
  assert.equal(on.sent.length, 0);
});

test("trigger: does not fire when the reply is not visible", async () => {
  const { clock, sent, suppressed, snap, detector } = detectorEnv();
  snap.replyVisible = false;
  detector.onReplyRead();
  await clock.advance(1000);
  assert.equal(sent.length, 0);
  assert.equal(suppressed.at(-1)[0], "reply_not_visible");
});

// ---- 3. suppression: typing ---------------------------------------------------------------------
test("suppression: typing during the idle window cancels the notice (user_typing)", async () => {
  const { clock, sent, suppressed, detector } = detectorEnv();
  detector.onReplyRead();
  await clock.advance(300);
  detector.noteActivity({ typing: true });
  await clock.advance(3000);
  assert.equal(sent.length, 0);
  assert.ok(suppressed.some(([r]) => r === "user_typing"));
});

test("suppression: a keystroke just before the deadline still counts as typing (user_typing flag)", async () => {
  const { clock, sent, suppressed, detector } = detectorEnv();
  detector.noteActivity({ typing: true }); // user typing in a field...
  detector.onReplyRead(); // ...then reads the reply within the typing hold window
  await clock.advance(600);
  assert.equal(sent.length, 0);
  assert.equal(suppressed.at(-1)[0], "user_typing");
  // after the typing hold passes, a fresh read fires normally
  await clock.advance(1000);
  detector.onReplyRead();
  await clock.advance(600);
  assert.equal(sent.length, 1);
  assert.equal(sent[0].user_typing, false);
});

// ---- 4. suppression: wave-off / cooldown / case switch -----------------------------------------
test("suppression: after wave-off the invoice is never noticed again, other invoices still are", async () => {
  const { clock, sent, suppressed, snap, detector } = detectorEnv();
  detector.waveOff("INV-204");
  detector.onReplyRead();
  await clock.advance(2000);
  assert.equal(sent.length, 0);
  assert.equal(suppressed.at(-1)[0], "case_waved_off");

  snap.caseId = "INV-118";
  detector.onCaseChange();
  detector.onReplyRead();
  await clock.advance(600);
  assert.equal(sent.length, 1);
  assert.deepEqual(sent[0].waved_off_cases, ["INV-204"]);
  assertValid("NoticeEvent", sent[0]);
});

test("suppression: cooldown silences an invoice until it expires", async () => {
  const { clock, sent, suppressed, detector } = detectorEnv({ cooldownMs: 10000 });
  detector.startCooldown("INV-204");
  detector.onReplyRead();
  await clock.advance(700);
  assert.equal(sent.length, 0);
  assert.equal(suppressed.at(-1)[0], "case_cooldown");
  await clock.advance(10000);
  detector.onReplyRead();
  await clock.advance(600);
  assert.equal(sent.length, 1, "fires again after the cooldown");
});

test("suppression: switching invoice cancels the pending notice; open offer blocks duplicates", async () => {
  const a = detectorEnv();
  a.detector.onReplyRead();
  await a.clock.advance(300);
  a.detector.onCaseChange();
  await a.clock.advance(2000);
  assert.equal(a.sent.length, 0);

  const b = detectorEnv();
  b.detector.onReplyRead();
  b.snap.caseId = "INV-118"; // desk switched without us hearing about it
  await b.clock.advance(600);
  assert.equal(b.sent.length, 0);
  assert.equal(b.suppressed.at(-1)[0], "case_changed");

  const c = detectorEnv();
  c.detector.setOfferActive("INV-204");
  c.detector.onReplyRead();
  await c.clock.advance(600);
  assert.equal(c.sent.length, 0);
  assert.equal(c.suppressed.at(-1)[0], "offer_active");
});

// ---- 5. ghost field rendering / accept / dismiss ------------------------------------------------
test("ghost: nothing is rendered until the offer is opened, then muted values appear in the REAL fields", () => {
  const desk = createDesk();
  const session = createGhostSession(desk.doc, followupProposal());
  assert.equal(desk.date.value, "", "no ghost before open");
  assert.equal(desk.followDetails.open, false);
  const shown = session.open();
  assert.deepEqual(shown, ["followup-date"]);
  assert.equal(desk.date.value, "2026-12-14");
  assert.equal(desk.date.classList.contains("pip-ghost-active"), true);
  assert.equal(desk.date.dataset.pipGhost, "true");
  assert.equal(desk.followDetails.open, true, "collapsed panel is opened so the ghost is visible");
});

test("ghost: reminder-draft maps to the real #body textarea", () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  const session = createGhostSession(desk.doc, draftProposal());
  session.open();
  assert.match(desk.body.value, /^Hi Alder Studio/);
  assert.equal(desk.body.classList.contains("pip-ghost-active"), true);
  assert.equal(desk.draftDetails.open, true);
});

test("ghost: accept commits un-muted values; dismiss restores the empty field and collapses the panel", () => {
  const desk = createDesk();
  const s1 = createGhostSession(desk.doc, followupProposal());
  s1.open();
  assert.deepEqual(s1.accept(), { "followup-date": "2026-12-14" });
  assert.equal(desk.date.value, "2026-12-14");
  assert.equal(desk.date.classList.contains("pip-ghost-active"), false);
  assert.equal(desk.date.dataset.pipGhost, undefined);

  const desk2 = createDesk();
  const s2 = createGhostSession(desk2.doc, followupProposal());
  s2.open();
  s2.dismiss();
  assert.equal(desk2.date.value, "");
  assert.equal(desk2.date.classList.contains("pip-ghost-active"), false);
  assert.equal(desk2.followDetails.open, false);
});

test("ghost: an inline edit overrides the ghost value (and survives dismiss as the user's own text)", () => {
  const desk = createDesk();
  const session = createGhostSession(desk.doc, followupProposal());
  session.open();
  desk.date.value = "2026-12-15"; // user edits inline
  desk.date.fire("input");
  assert.equal(desk.date.classList.contains("pip-ghost-active"), false, "edited field is no longer muted");
  assert.deepEqual(session.editedFieldIds(), ["followup-date"]);
  assert.deepEqual(session.values(), { "followup-date": "2026-12-15" });

  const d2 = createDesk();
  const s2 = createGhostSession(d2.doc, followupProposal());
  s2.open();
  d2.date.value = "2026-12-16";
  d2.date.fire("input");
  s2.dismiss();
  assert.equal(d2.date.value, "2026-12-16", "never delete what the user typed");
});

test("ghost: never clobbers text the user already wrote; missing DOM fields fall back to the ghost value", () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  desk.body.value = "my own draft";
  const s = createGhostSession(desk.doc, draftProposal());
  assert.deepEqual(s.open(), []);
  assert.equal(desk.body.value, "my own draft");
  assert.deepEqual(s.values(), { "reminder-draft": "my own draft" });

  const bare = createDesk();
  const s2 = createGhostSession(bare.doc, { ...followupProposal(), ghost_fields: [{ field_id: "unknown-field", label: "x", value: "v" }] });
  assert.deepEqual(s2.open(), []);
  assert.deepEqual(s2.values(), { "unknown-field": "v" });
});

test("ghost: legacy applyGhostFields / clearGhostFields helpers still work", () => {
  const desk = createDesk();
  assert.deepEqual(applyGhostFields(desk.doc, followupProposal().ghost_fields), ["followup-date"]);
  assert.equal(desk.date.value, "2026-12-14");
  clearGhostFields(desk.doc);
  assert.equal(desk.date.value, "");
});

// ---- 6. contract payload shape -----------------------------------------------------------------
test("contract: Proposal fixtures, mock proposals, ExecutionRequest and receipts validate against schemas.json", () => {
  assertValid("Proposal", followupProposal());
  assertValid("Proposal", draftProposal());
  for (const p of followupProposal().ghost_fields) assertValid("FieldGhost", p);

  const dated = mockNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-204", caseTitle: "Fern Workshop", visibleText: FRIDAY, replyVisible: true, idleMs: 650, userTyping: false }));
  const vague = mockNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-118", caseTitle: "Alder Studio", visibleText: VAGUE, replyVisible: true, idleMs: 650, userTyping: false }));
  assertValid("Proposal", dated);
  assertValid("Proposal", vague);
  assert.equal(dated.ghost_fields[0].field_id, "followup-date");
  assert.equal(vague.ghost_fields[0].field_id, "reminder-draft");
  assert.equal(vague.requires_send_confirmation, true);

  const req = buildExecutionRequest(dated, { "followup-date": "2026-12-14" });
  assertValid("ExecutionRequest", req);
  assert.equal(req.executor_mode, "browser");
  assertValid("ExecutionReceipt", mockExecute(req));
  assertValid("ExecutionReceipt", mockExecute(buildExecutionRequest(vague, { "reminder-draft": "x" })));

  // negative control: the validator really catches contract violations
  assert.ok(validate("NoticeEvent", { session_id: "s", surface: "desktop-ish" }).length > 0);
  assert.ok(validate("Proposal", { ...followupProposal(), pill_text: "x".repeat(49) }).length > 0);
});

test("contract: mock notice honours the same suppression rules as the backend", () => {
  const ev = (o) => buildNoticeEvent({ sessionId: "s", caseId: "INV-204", caseTitle: "Fern", visibleText: FRIDAY, replyVisible: true, idleMs: 700, userTyping: false, ...o });
  assert.equal(mockNotice(ev({ userTyping: true })).reason_silent, "user_typing");
  assert.equal(mockNotice(ev({ idleMs: 599 })).reason_silent, "idle_below_threshold");
  assert.equal(mockNotice(ev({ wavedOffCases: ["INV-204"] })).reason_silent, "case_waved_off");
  assert.equal(mockNotice(ev({ replyVisible: false })).reason_silent, "reply_not_visible");
  assertValid("Proposal", mockNotice(ev({ userTyping: true })));
});

// ---- 7. one pill on the real desk (issue #26) -----------------------------------------------
test("one desk pill: a single Watch switch and a single mascot pill, even if mounted twice; Watch starts OFF", async () => {
  const env = mount({ watching: false });
  const again = mountPipBrowser({ doc: env.desk.doc, win: {} });
  assert.equal(again, env.ctl, "second mount returns the same Pip");
  assert.equal(env.desk.doc.querySelectorAll(".pip-watch").length, 1);
  assert.equal(env.desk.doc.querySelectorAll(".pip-pill").length, 1);
  assert.equal(env.desk.doc.querySelectorAll(".pip-dock").length, 1);
  assert.equal(env.desk.doc.querySelectorAll("#pip-pill").length, 0, "the old #17 pill is gone");
  assert.equal(env.ctl.getState().watching, false);
  assert.match(q(env.desk, ".pip-watch").children[0].textContent, /Watch OFF/);
  await readReplyAndWait(env);
  assert.equal(env.fetchApi.calls.length, 0, "Watch OFF never calls the API");
  q(env.desk, ".pip-watch").fire("click");
  assert.match(q(env.desk, ".pip-watch").children[0].textContent, /Watch ON/);
  await readReplyAndWait(env);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
  assert.equal(mode(env), "offer");
  assert.equal(pillVisible(env.desk), true);
  env.ctl.destroy();
  assert.equal(env.desk.doc.querySelectorAll(".pip-pill").length, 0);
});

test("one notice per eligible read: lingering, re-reading and the open offer never re-request", async () => {
  const env = mount();
  await readReplyAndWait(env);
  await env.clock.advance(5000);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
  env.desk.read.fire("click"); // re-read withdraws the offer -> cooldown for this invoice
  await env.clock.advance(2000);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
  assert.equal(pillVisible(env.desk), false);
});

test("quiet: typing, switching cases and waving off stay quiet", async () => {
  const typing = mount();
  typing.desk.read.fire("click");
  await typing.clock.advance(300);
  key(typing.desk.body, "a");
  await typing.clock.advance(2000);
  assert.equal(typing.fetchApi.calls.length, 0, "typing in the idle window -> no request");

  const sw = mount();
  await readReplyAndWait(sw);
  assert.equal(mode(sw), "offer");
  sw.desk.qBtn.fire("click");
  assert.equal(pillVisible(sw.desk), false);
  assert.equal(mode(sw), "watching");

  const wave = mount();
  await readReplyAndWait(wave);
  key(wave.desk.read, "Escape");
  assert.equal(mode(wave), "waved_off");
  assert.deepEqual(wave.ctl.getState().wavedOff, ["INV-204"]);
  await wave.clock.advance(60000);
  await readReplyAndWait(wave);
  assert.equal(wave.fetchApi.of("/api/v1/notice").length, 1, "a waved-off invoice is never asked again");
  assert.equal(pillVisible(wave.desk), false);
});

test("late results cannot reopen the pill (typing, case switch, Watch off, re-read)", async () => {
  for (const interrupt of ["typing", "switch", "watch", "reread"]) {
    const d = deferred();
    const env = mount({ fetchApi: makeFetch({ notice: () => d.promise }) });
    await readReplyAndWait(env);
    if (interrupt === "typing") key(env.desk.body, "x");
    if (interrupt === "switch") env.desk.qBtn.fire("click");
    if (interrupt === "watch") env.ctl.setWatching(false);
    if (interrupt === "reread") env.desk.read.fire("click");
    d.resolve(followupProposal());
    await flush();
    assert.equal(pillVisible(env.desk), false, interrupt);
    assert.notEqual(mode(env), "offer", interrupt);
  }
  const d = deferred();
  const env = mount({ fetchApi: makeFetch({ execute: () => d.promise }) });
  await readReplyAndWait(env);
  const run = env.ctl.accept();
  assert.equal(mode(env), "running");
  env.desk.qBtn.fire("click");
  d.resolve(receiptFor({ case_id: "INV-204", edited_values: { "followup-date": "2026-12-14" } }));
  const out = await run;
  assert.equal(out.stale, true);
  assert.equal(pillVisible(env.desk), false);
  assert.equal(mode(env), "watching");
});

test("desk reset or replacement cancels an outstanding confirmation and pending notices", async () => {
  for (const [id, event] of [["reset", "click"], ["load", "change"]]) {
    const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
    const control = desk.doc.createElement(id === "reset" ? "button" : "input");
    control.id = id;
    desk.doc.body.append(control);
    const env = mount({ desk, fetchApi: makeFetch({
      notice: (b) => draftProposal(b.case_id),
      execute: (b) => receiptFor(b, "awaiting_send_confirmation"),
    }) });
    desk.read.fire("click");
    control.fire(event);
    await env.clock.advance(1000);
    assert.equal(env.fetchApi.calls.length, 0);
    await readReplyAndWait(env);
    await env.ctl.accept();
    assert.equal(mode(env), "confirm_send");
    control.fire(event);
    await env.clock.advance(1000);
    key(desk.body, "ArrowRight", { altKey: true });
    await flush();
    assert.equal(mode(env), "watching");
    assert.equal(env.fetchApi.of("/api/v1/confirm-send").length, 0);
  }
});

test("a receipt for another invoice cannot offer a send or undo", async () => {
  for (const status of ["done", "awaiting_send_confirmation"]) {
    const env = mount({ fetchApi: makeFetch({
      execute: (b) => ({ ...receiptFor(b, status), case_id: "INV-118" }),
    }) });
    await readReplyAndWait(env);
    await env.ctl.accept();
    assert.equal(mode(env), "error");
    assert.deepEqual(pillButtons(env.desk), []);
    assert.equal(env.fetchApi.of("/api/v1/execute").length, 1);
  }
});

test("INV-204 joined flow: quote + source, 14 Dec preview in the real date field, edit to 15 Dec, ONE execute, Undo", async () => {
  const env = mount({ fetchApi: makeFetch({ notice: (b) => ({ ...followupProposal(b.case_id), what: "Schedule follow-up: Mon 14 Dec" }) }) });
  await readReplyAndWait(env);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
  assert.match(pillText(env.desk), /Follow up INV-204\?/);
  assert.equal(env.desk.date.value, "", "nothing is written before details open");

  key(env.desk.read, "ArrowUp", { altKey: true }); // ⌥↑ details
  assert.equal(cardVisible(env.desk), true);
  assert.ok(cardText(env.desk).includes(FRIDAY), "real reply quote");
  assert.match(cardText(env.desk), /From 2 past runs/, "source");
  assert.equal(env.desk.date.value, "2026-12-14", "14 Dec previewed in the REAL date field");
  assert.equal(env.desk.date.dataset.pipGhost, "true");
  assert.equal(env.desk.followDetails.open, true);

  env.desk.date.value = "2026-12-15";
  env.desk.date.fire("input");
  assert.match(cardText(env.desk), /2026-12-15/, "card follows the edit");
  assert.equal(mode(env), "offer", "editing the ghost does not withdraw the offer");

  const tab = key(env.desk.date, "Tab");
  assert.equal(tab.defaultPrevented, false, "Tab keeps its normal meaning: ⌥→ is the ONE accept key");
  assert.equal(mode(env), "offer");
  const accept = key(env.desk.date, "ArrowRight", { altKey: true });
  assert.equal(accept.defaultPrevented, true);
  assert.equal(mode(env), "running");
  key(env.desk.date, "ArrowRight", { altKey: true, repeat: true }); // held key
  key(env.desk.date, "ArrowRight", { altKey: true }); // second approval while the run is in flight
  await flush();
  const execs = env.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1, "exactly one execute request");
  assert.equal(execs[0].body.edited_values["followup-date"], "2026-12-15");
  assertValid("ExecutionRequest", execs[0].body);
  assert.equal(env.desk.date.value, "2026-12-15");
  assert.equal(env.desk.date.dataset.pipGhost, undefined, "committed value is no longer muted");

  assert.equal(mode(env), "done");
  assert.deepEqual(pillButtons(env.desk), ["undo"], "Undo shown because the receipt has an undo_token");
  pillButton(env.desk, "undo").fire("click");
  await flush();
  assert.equal(env.fetchApi.of("/api/v1/undo").length, 1);
  assert.equal(env.fetchApi.of("/api/v1/undo")[0].body.undo_token, "undo-1");
  assertValid("UndoRequest", env.fetchApi.of("/api/v1/undo")[0].body);
  assert.equal(env.desk.date.value, "", "Undo restores the pre-run value");
  assert.equal(mode(env), "undone");
  assert.deepEqual(
    [env.fetchApi.of("/api/v1/notice").length, env.fetchApi.of("/api/v1/execute").length, env.fetchApi.of("/api/v1/undo").length, env.fetchApi.of("/api/v1/confirm-send").length],
    [1, 1, 1, 0], "request counts for the whole joined flow",
  );
});

test("INV-204: no Undo button when the receipt has no undo_token", async () => {
  const env = mount({ fetchApi: makeFetch({ execute: (b) => ({ ...receiptFor(b), undo_token: null }) }) });
  await readReplyAndWait(env);
  await env.ctl.accept();
  assert.equal(mode(env), "done");
  assert.deepEqual(pillButtons(env.desk), []);
});

test("INV-118 joined flow: editable draft in the real textarea, Keep draft / Confirm & Send, Esc keeps the draft", async () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  const env = mount({ desk, fetchApi: makeFetch({ notice: (b) => draftProposal(b.case_id), execute: (b) => ({ ...receiptFor(b, "awaiting_send_confirmation"), receipt_text: "Reminder drafted", confirm_send_prompt: "Reminder email for INV-118 is ready. Confirm & Send?" }) }) });
  await readReplyAndWait(env);
  env.ctl.openDetails();
  assert.match(desk.body.value, /Could you share the payment date/, "draft previewed in the REAL textarea");
  assert.equal(desk.draftDetails.open, true);
  desk.body.value = desk.body.value.replace("Best regards,", "Thanks, Sparsh");
  desk.body.fire("input");
  key(desk.body, "Enter");
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 0, "plain Enter in the draft is a newline, not approval");
  key(desk.body, "ArrowRight", { altKey: true });
  await flush();
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 1);
  assert.match(env.fetchApi.of("/api/v1/execute")[0].body.edited_values["reminder-draft"], /Thanks, Sparsh/);
  assert.equal(mode(env), "confirm_send");
  assert.deepEqual(pillButtons(env.desk), ["confirm_send", "keep_draft"]);

  key(desk.body, "ArrowRight", { altKey: true, repeat: true });
  key(desk.body, "ArrowRight", { altKey: true });
  await flush();
  assert.equal(env.fetchApi.of("/api/v1/confirm-send").length, 0, "a held / double key cannot approve the send");

  desk.body.value += "\nUpdated after saving.";
  desk.body.fire("input");
  key(desk.body, "Escape");
  await flush();
  const cs = env.fetchApi.of("/api/v1/confirm-send");
  assert.equal(cs.length, 1);
  assert.equal(cs[0].body.confirmed, false);
  assert.equal(cs[0].body.edited_body, desk.body.value);
  assertValid("ConfirmSendRequest", cs[0].body);
  assert.equal(mode(env), "done");
  assert.match(pillText(env.desk), /Kept as draft/);
  assert.match(desk.body.value, /Thanks, Sparsh/, "draft stays in the textarea");
});

test("INV-118: Confirm & Send click sends once and never offers Undo for a sent message", async () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  const env = mount({ desk, fetchApi: makeFetch({ notice: (b) => draftProposal(b.case_id), execute: (b) => receiptFor(b, "awaiting_send_confirmation") }) });
  await readReplyAndWait(env);
  await env.ctl.accept();
  assert.equal(mode(env), "confirm_send");
  pillButton(env.desk, "confirm_send").fire("click");
  await flush();
  assert.equal(env.fetchApi.of("/api/v1/confirm-send").length, 0, "a rapid second click on Run cannot send");
  await env.clock.advance(400);
  pillButton(env.desk, "confirm_send").fire("click");
  await flush();
  const cs = env.fetchApi.of("/api/v1/confirm-send");
  assert.equal(cs.length, 1);
  assert.equal(cs[0].body.confirmed, true);
  assert.equal(env.ctl.getState().sent, true);
  assert.deepEqual(pillButtons(env.desk), [], "backend still returns an undo_token, but a sent email has no Undo");
  assert.equal(env.ctl.canUndo(), false);
});

test("launcher API location is preserved for every endpoint", async () => {
  const fetchApi = makeFetch();
  const env = mount({ fetchApi, baseUrl: "http://10.1.2.3:9123/pip/" });
  await readReplyAndWait(env);
  await env.ctl.accept();
  await env.ctl.undo();
  const core = fetchApi.calls.filter((c) => !c.url.endsWith("/api/v1/outcome")); // outcomes are best-effort side reports
  assert.equal(core.length, 3);
  for (const c of fetchApi.calls) assert.ok(c.url.startsWith("http://10.1.2.3:9123/pip/api/v1/"), c.url);
  const w = createDesk();
  const viaWindow = mountPipBrowser({ doc: w.doc, win: { PIP_API_URL: "http://127.0.0.1:8123" }, fetchImpl: fetchApi.impl });
  assert.equal(viaWindow.client.baseUrl, "http://127.0.0.1:8123");
  viaWindow.destroy();
});

test("slow live run finishes (actions are not cut off by the short notice timeout)", async () => {
  const slow = (b) => new Promise((r) => setTimeout(() => r(receiptFor(b)), 60));
  const env = mount({ fetchApi: makeFetch({ execute: slow }), timeoutMs: 10 });
  await readReplyAndWait(env);
  const out = await env.ctl.accept();
  assert.equal(out.source, "backend");
  assert.equal(mode(env), "done");
});

test("timeout after submitting an action: no local replay, no made-up success (even in MOCK_MODE)", async () => {
  const abort = () => { const e = new Error("This operation was aborted"); e.name = "AbortError"; throw e; };
  const env = mount({ fetchApi: makeFetch({ execute: abort }), mockMode: true });
  await readReplyAndWait(env);
  const out = await env.ctl.accept();
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 1, "submitted once, never retried");
  assert.equal(out.source, "error");
  assert.equal(out.receipt.status, "failed");
  assert.equal(out.receipt.mock_mode, false);
  assert.match(out.receipt.receipt_text, /outcome unknown/);
  assertValid("ExecutionReceipt", out.receipt);
  assert.equal(mode(env), "error");
  assert.match(pillText(env.desk), /outcome unknown/);
  assert.doesNotMatch(pillText(env.desk), /Simulated|Done/);

  const realTimeout = createPipClient({ fetchImpl: (u, init) => new Promise((_, rej) => init.signal.addEventListener("abort", () => { const e = new Error("aborted"); e.name = "AbortError"; rej(e); })), actionTimeoutMs: 20 });
  const r = await realTimeout.postExecute(buildExecutionRequest(followupProposal(), {}));
  assert.equal(r.receipt.status, "failed");
  assert.match(r.receipt.receipt_text, /outcome unknown/);
});

test("simulated outcomes are labelled in the visible pill; offline runs never touch the network", async () => {
  const env = mount({ fetchApi: makeFetch({ fail: true }) });
  await readReplyAndWait(env);
  assert.equal(mode(env), "offer");
  assert.equal(env.ctl.log.find((x) => x.kind === "proposal").source, "mock-fallback");
  assert.match(pillText(env.desk), /Simulated/);
  env.ctl.openDetails();
  assert.equal(env.desk.date.value, "2026-12-14");
  const out = await env.ctl.accept();
  assert.equal(out.source, "mock-fallback");
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 0, "a simulated proposal is executed locally");
  assert.equal(mode(env), "done");
  assert.match(pillText(env.desk), /Simulated/);

  const be = mount();
  await readReplyAndWait(be);
  assert.doesNotMatch(pillText(be.desk), /Simulated/, "a real backend proposal is not labelled");
  await be.ctl.accept();
  assert.match(pillText(be.desk), /Simulated/, "backend MOCK_MODE receipt (mock_mode: true) is labelled");
});

test("offer fades when ignored (cooldown) and backend stay_silent shows nothing", async () => {
  const env = mount();
  await readReplyAndWait(env);
  await env.clock.advance(15000);
  assert.equal(pillVisible(env.desk), false);
  await readReplyAndWait(env);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1, "cooldown after fade");

  const silent = mount({ fetchApi: makeFetch({ notice: (b) => ({ ...followupProposal(b.case_id), decision: "stay_silent", reason_silent: "low_confidence", ghost_fields: [] }) }) });
  await readReplyAndWait(silent);
  assert.equal(pillVisible(silent.desk), false);
});

test("Esc in the preview closes it and restores the field; Esc on the pill waves off", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  assert.equal(env.desk.date.value, "2026-12-14");
  key(env.desk.date, "Escape");
  assert.equal(env.desk.date.value, "");
  assert.equal(cardVisible(env.desk), false);
  assert.equal(mode(env), "offer");
  key(env.desk.read, "Escape");
  assert.equal(mode(env), "waved_off");
});

// ---- 8. MOCK_MODE / offline client -----------------------------------------------------------
test("offline: invalid backend JSON is treated like an outage; mockMode:false degrades to silence", async () => {
  const bad = makeFetch({ notice: () => ({ nonsense: true }) });
  const client = createPipClient({ baseUrl: "http://127.0.0.1:8000", fetchImpl: bad.impl });
  const r = await client.postNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-204", visibleText: FRIDAY, replyVisible: true, idleMs: 700, userTyping: false }));
  assert.equal(r.source, "mock-fallback");
  assert.equal(r.proposal.decision, "offer");

  const strict = createPipClient({ fetchImpl: makeFetch({ fail: true }).impl, mockMode: false });
  const s = await strict.postNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-204", visibleText: FRIDAY, replyVisible: true, idleMs: 700, userTyping: false }));
  assert.equal(s.source, "error");
  assert.equal(s.proposal.decision, "stay_silent");
  assertValid("Proposal", s.proposal);
  const x = await strict.postExecute(buildExecutionRequest(followupProposal(), { "followup-date": "2026-12-14" }));
  assert.equal(x.receipt.status, "failed");
  assertValid("ExecutionReceipt", x.receipt);
});

test("offline: no fetch available at all still works in mock mode; simulated receipts are contract-valid", async () => {
  // undefined selects globalThis.fetch and can reach a live local server.
  const client = createPipClient({ fetchImpl: null });
  const r = await client.postNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-118", visibleText: VAGUE, replyVisible: true, idleMs: 700, userTyping: false }));
  assert.equal(r.source, "mock-fallback");
  assert.equal(r.proposal.action_type, "draft_reminder");
  for (const rec of [mockConfirmSend({ run_id: "m", confirmed: true }, { caseId: "INV-118" }), mockConfirmSend({ run_id: "m", confirmed: false }, { caseId: "INV-118" }), mockUndo({ undo_token: "u" }, { caseId: "INV-204" }), failedReceipt("INV-204", new Error("x"), 1000)]) {
    assertValid("ExecutionReceipt", rec);
  }
  assert.match(mockConfirmSend({ run_id: "m", confirmed: true }, { caseId: "INV-118" }).receipt_text, /Simulated send/);
});

// ---- 9. keyboard map / view ---------------------------------------------------------------------
test("keyboard: preview keys, desktop ⌥ keys, and nothing while Pip is hidden", () => {
  const k = (key, extra = {}, tag = "DIV") => ({ key, altKey: false, ctrlKey: false, metaKey: false, shiftKey: false, target: { tagName: tag }, ...extra });
  const offer = { mode: "offer", detailsOpen: false };
  const preview = { mode: "offer", detailsOpen: true };
  assert.equal(keyAction(offer, k("ArrowUp", { altKey: true })), "details");
  assert.equal(keyAction(offer, k("ArrowRight", { altKey: true })), "accept");
  assert.equal(keyAction(offer, k("Escape")), "wave_off");
  assert.equal(keyAction(offer, k("Tab")), null, "Tab does nothing until the preview is open");
  // ONE accept key everywhere (⌥→): Tab / Enter keep their normal meaning, also while the preview is open.
  assert.equal(keyAction(preview, k("Tab")), null);
  assert.equal(keyAction(preview, k("Enter")), null);
  assert.equal(keyAction(preview, k("Enter", { metaKey: true }, "TEXTAREA")), null);
  assert.equal(keyAction(preview, k("ArrowRight", { altKey: true })), "accept");
  assert.equal(keyAction(preview, k("ArrowUp", { altKey: true })), "details", "⌥↑ only opens details, it never accepts");
  assert.equal(keyAction(preview, k(" ", { altKey: true })), "note");
  assert.equal(keyAction(preview, k("Escape")), "dismiss");
  assert.equal(keyAction(preview, k("ArrowLeft", { altKey: true })), "wave_off");
  assert.equal(keyAction({ mode: "confirm_send" }, k("Escape")), "wave_off", "Esc = keep draft in Confirm & Send");
  assert.equal(keyAction({ mode: "confirm_send" }, k("Enter")), null);
  assert.equal(keyAction({ mode: "watching" }, k("Escape")), null);
  assert.equal(keyAction({ mode: "off" }, k("ArrowRight", { altKey: true })), null);
});

test("keyboard: only text entry in editable targets counts as typing", () => {
  const k = (key, tag, extra = {}) => ({ key, altKey: false, ctrlKey: false, metaKey: false, target: { tagName: tag }, ...extra });
  assert.equal(isTypingKey(k("a", "TEXTAREA")), true);
  assert.equal(isTypingKey(k("Backspace", "INPUT")), true);
  assert.equal(isTypingKey(k("a", "DIV")), false);
  assert.equal(isTypingKey(k("Tab", "INPUT")), false);
  assert.equal(isTypingKey(k("c", "TEXTAREA", { metaKey: true })), false);
  assert.equal(isTypingKey(k("ArrowUp", "INPUT", { altKey: true })), false);
});

test("view: text from the page is rendered as text only (no markup injection)", async () => {
  const evil = "<img src=x onerror=alert(1)>";
  const env = mount({ fetchApi: makeFetch({ notice: (b) => ({ ...followupProposal(b.case_id), evidence_quote: evil, what: evil }) }) });
  await readReplyAndWait(env);
  env.ctl.openDetails();
  assert.ok(cardEl(env.desk).all().some((n) => n.textContent === evil));
  assert.ok(cardEl(env.desk).all().some((n) => n.textContent === "“" + evil + "”"));
  assert.ok(cardEl(env.desk).all().every((n) => n.innerHTML === undefined));
});

// ---- 10. issue #59: a cleared / empty / invalid preview never submits the original suggestion ------
const cueTexts = (desk) => desk.doc.querySelectorAll(".pip-edit-cue").filter((c) => !c.hidden).map((c) => c.textContent);
const execCount = (env) => env.fetchApi.of("/api/v1/execute").length;
const sendCount = (env) => env.fetchApi.of("/api/v1/confirm-send").length;
const draftEnv = () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  return mount({ desk, fetchApi: makeFetch({ notice: (b) => draftProposal(b.case_id), execute: (b) => receiptFor(b, "awaiting_send_confirmation") }) });
};

test("#59 cleared date (INV-204): card shows the empty field, cue appears, every approval route sends nothing", async () => {
  const env = mount();
  await readReplyAndWait(env);
  key(env.desk.read, "ArrowUp", { altKey: true });
  assert.equal(env.desk.date.value, "2026-12-14");
  env.desk.date.value = "";
  env.desk.date.fire("input");
  assert.equal(env.desk.date.value, "");
  assert.doesNotMatch(cardText(env.desk), /2026-12-14/, "stale suggestion is removed from the review card");
  assert.match(cardText(env.desk), /Follow-up date: \(empty\)/);
  assert.deepEqual(cueTexts(env.desk), ["Enter a valid follow-up date before running."]);

  key(env.desk.date, "ArrowRight", { altKey: true });
  await flush();
  key(env.desk.date, "Enter");
  key(env.desk.date, "ArrowRight", { altKey: true });
  await env.ctl.accept(); // click accept / Confirm
  const run = pillButton(env.desk, "accept");
  if (run) run.fire("click");
  await flush();
  assert.equal(execCount(env), 0, "no execute request while the date is cleared");
  assert.equal(sendCount(env), 0);
  assert.equal(mode(env), "offer");
  assert.equal(env.ctl.getState().detailsOpen, true, "preview stays editable");
  assert.equal(env.desk.date.value, "", "the user's cleared edit is preserved");
});

test("#59 blank / whitespace-only draft (INV-118): no execute and no send from any approval route", async () => {
  for (const blank of ["", "   \n\t "]) {
    const env = draftEnv();
    await readReplyAndWait(env);
    env.ctl.openDetails();
    env.desk.body.value = blank;
    env.desk.body.fire("input");
    assert.doesNotMatch(cardText(env.desk), /Hi Alder Studio/, "stale draft is removed from the review card");
    assert.deepEqual(cueTexts(env.desk), ["Enter a reminder draft before running."]);
    key(env.desk.body, "Enter", { ctrlKey: true });
    key(env.desk.body, "ArrowRight", { altKey: true });
    await env.ctl.accept();
    await flush();
    assert.equal(execCount(env), 0, JSON.stringify(blank));
    assert.equal(sendCount(env), 0);
    assert.equal(mode(env), "offer");
    assert.equal(env.ctl.getState().detailsOpen, true);
    assert.equal(env.desk.body.value, blank, "the user's edit is preserved");
  }
});

test("#59 invalid date (not a real calendar day / before the desk minimum) blocks approval until corrected", async () => {
  const env = mount();
  env.desk.date.setAttribute("min", "2026-12-07");
  await readReplyAndWait(env);
  env.ctl.openDetails();
  for (const bad of ["2026-02-31", "2026-12-01", "tomorrow"]) {
    env.desk.date.value = bad;
    env.desk.date.fire("input");
    key(env.desk.date, "ArrowRight", { altKey: true });
    await flush();
    assert.equal(execCount(env), 0, bad);
    assert.equal(mode(env), "offer");
    assert.equal(cueTexts(env.desk).length, 1, bad);
  }
  assert.match(cardText(env.desk), /Follow-up date: tomorrow/, "review shows the invalid edit, not the suggestion");
});

test("#59 correction after clearing: valid edit shows in the review, one approval -> ONE execute with that value", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  env.desk.date.value = "";
  env.desk.date.fire("input");
  key(env.desk.date, "ArrowRight", { altKey: true });
  await flush();
  assert.equal(execCount(env), 0);
  env.desk.date.value = "2026-12-16";
  env.desk.date.fire("input");
  assert.match(cardText(env.desk), /Follow-up date: 2026-12-16/, "review shows the value that will be submitted");
  assert.match(cardText(env.desk), /Schedule follow-up/);
  assert.deepEqual(cueTexts(env.desk), [], "cue disappears after a valid edit");
  key(env.desk.date, "ArrowRight", { altKey: true });
  key(env.desk.date, "ArrowRight", { altKey: true, repeat: true });
  await flush();
  const execs = env.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1);
  assert.equal(execs[0].body.edited_values["followup-date"], "2026-12-16");
  assertValid("ExecutionRequest", execs[0].body);
  assert.equal(mode(env), "done");

  const d = draftEnv();
  await readReplyAndWait(d);
  d.ctl.openDetails();
  d.desk.body.value = "  ";
  d.desk.body.fire("input");
  await d.ctl.accept();
  assert.equal(execCount(d), 0);
  d.desk.body.value = "Hi Alder Studio, any update?";
  d.desk.body.fire("input");
  assert.match(cardText(d.desk), /Reminder draft: Hi Alder Studio, any update\?/);
  await d.ctl.accept();
  await flush();
  assert.equal(execCount(d), 1);
  assert.equal(d.fetchApi.of("/api/v1/execute")[0].body.edited_values["reminder-draft"], "Hi Alder Studio, any update?");
  assert.equal(mode(d), "confirm_send", "drafts keep their separate send confirmation");
  assert.equal(sendCount(d), 0);
});

test("#59 dismissal while cleared / invalid: Esc closes the preview, keeps the edit, sends nothing", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  env.desk.date.value = "";
  env.desk.date.fire("input");
  key(env.desk.date, "Escape");
  assert.equal(env.ctl.getState().detailsOpen, false);
  assert.equal(cardVisible(env.desk), false);
  assert.equal(mode(env), "offer");
  assert.equal(env.desk.date.value, "", "cleared edit survives dismissal");
  assert.deepEqual(cueTexts(env.desk), []);
  assert.equal(execCount(env), 0);

  // Approving after the dismissal must not resurrect the original suggestion either.
  await env.ctl.accept();
  await flush();
  assert.equal(execCount(env), 0);
  assert.equal(env.desk.date.value, "");
  assert.equal(env.ctl.getState().detailsOpen, true, "preview reopens so the user can enter a valid date");
  env.ctl.dismiss();
  env.ctl.openDetails();
  assert.equal(env.desk.date.value, "", "reopening does not write the ghost back over a cleared field");
  key(env.desk.read, "Escape");
  assert.equal(execCount(env), 0);

  const d = draftEnv();
  await readReplyAndWait(d);
  d.ctl.openDetails();
  d.desk.body.value = "   ";
  d.desk.body.fire("input");
  d.ctl.dismiss();
  assert.equal(d.ctl.getState().detailsOpen, false);
  assert.equal(d.desk.body.value, "   ");
  assert.equal(execCount(d), 0);
  assert.equal(sendCount(d), 0);
});

test("#59 draft cleared before Confirm & Send: sending is blocked, keeping the draft still works", async () => {
  const env = draftEnv();
  await readReplyAndWait(env);
  await env.ctl.accept();
  assert.equal(mode(env), "confirm_send");
  await env.clock.advance(500);
  env.desk.body.value = "";
  env.desk.body.fire("input");
  await env.ctl.confirmSend(true);
  await env.ctl.accept();
  await flush();
  assert.equal(sendCount(env), 0, "an emptied draft is never sent");
  assert.equal(mode(env), "confirm_send");
  key(env.desk.body, "Escape");
  await flush();
  assert.equal(sendCount(env), 1);
  assert.equal(env.fetchApi.of("/api/v1/confirm-send")[0].body.confirmed, false);
});

test("desktop preview stays usable for P-104 (separate page, same mascot UI)", () => {
  const html = readFileSync(fileURLToPath(new URL("../desktop/pill-preview.html", import.meta.url)), "utf8");
  assert.match(html, /data-case="P-104"/);
  assert.match(html, /mountPip\(pip\)/);
});


// ---- 10. issue #42: trust notes, fallback mocks that read the routine cards, one accept key -----------------
const ev42 = (visibleText, o = {}) => buildNoticeEvent({ sessionId: "s", caseId: "INV-204", caseTitle: "Fern Workshop", visibleText, replyVisible: true, idleMs: 700, userTyping: false, ...o });
const silentFixture = (caseId, extra = {}) => ({
  proposal_id: "prop-s", decision: "stay_silent", reason_silent: "payment_already_made", workflow_id: "invoice-follow-up", playbook_version: 2, case_id: caseId,
  action_type: "none", pill_text: "", what: "", why: "says already paid", evidence_quote: "We paid this on Tuesday", source_summary: "", confidence: 0,
  ghost_fields: [], requires_send_confirmation: false, alternatives: [], kind: "held_back", held_back_reason: "says already paid", ...extra,
});
const questionFixture = (caseId = "INV-118") => ({
  ...draftProposal(caseId), proposal_id: "prop-q", kind: "question", pill_text: "No exact day. Draft reminder? ⌥→", alternatives: ["Schedule follow-up"],
  why: "Not sure, please check: Reply gives timing but no exact day",
});
const panelEl = (desk) => q(desk, ".pip-panel");
const toolBtn = (desk, name) => q(desk, ".pip-tools").all().find((n) => n.dataset.panel === name);
const noteLines = (desk) => q(desk, ".pip-notes").all().filter((n) => String(n.className).includes("pip-note-text")).map((n) => n.textContent);
const noteUndo = (desk) => q(desk, ".pip-notes").all().find((n) => n.dataset.action === "undo_note");

test("fallback mock reads the routine cards: paid and resend stay silent, dates are the real next workday", () => {
  const paid = mockNotice(ev42("We paid this on Tuesday, can you check?"));
  assert.equal(paid.decision, "stay_silent");
  assert.equal(paid.reason_silent, "payment_already_made");
  assert.equal(paid.why, "says already paid");
  assert.equal(paid.kind, "held_back");
  assert.deepEqual(paid.ghost_fields, []);
  assertValid("Proposal", paid);

  const resend = mockNotice(ev42("Can you resend the invoice? We can't find it."));
  assert.equal(resend.decision, "stay_silent");
  assert.equal(resend.reason_silent, "not_a_payment_reply");
  assertValid("Proposal", resend);
  assert.equal(mockNotice(ev42("Please resend the invoice, then we will pay on 18 December.")).reason_silent, "not_a_payment_reply", "a request beats a date");
  assert.equal(mockNotice(ev42("The invoice was not paid yet, we will pay on 18 Dec.")).action_type, "schedule_followup", "never_if: 'not paid' is not 'already paid'");

  const fri = mockNotice(ev42(FRIDAY));
  assert.equal(fri.ghost_fields[0].value, "2026-12-14");
  assert.match(fri.what, /Mon 14 Dec/);
  const later = mockNotice(ev42("We will pay on 18 December."));
  assert.equal(later.ghost_fields[0].value, "2026-12-21", "the date is parsed, not always Mon 14 Dec");
  assert.match(later.what, /Mon 21 Dec/);
  assertValid("Proposal", later);
  assert.equal(mockNotice(ev42("We will pay on 2 December.")).reason_silent, "date_in_past");
  assert.equal(mockNotice(ev42(FRIDAY), { today: "2026-12-15" }).reason_silent, "date_in_past", "today is injectable");

  assert.equal(mockNotice(ev42(VAGUE)).action_type, "draft_reminder");
  const next = mockNotice(ev42("We will pay next week."));
  assert.equal(next.kind, "question", "always_ask options come back as a question");
  assert.equal(next.decision, "offer");
  assert.ok(next.alternatives.includes("Schedule follow-up"));
  assert.ok(next.pill_text.endsWith("⌥→"), "one accept key in every pill: " + next.pill_text);
  assertValid("Proposal", next);
  assert.ok(!/⌥↑/.test(fri.pill_text + later.pill_text + next.pill_text));
});

test("silence stays silent on screen: stay_silent goes to History only, never a note or a pill", async () => {
  const env = mount({ fetchApi: makeFetch({ notice: (b) => silentFixture(b.case_id) }) });
  await readReplyAndWait(env);
  assert.equal(pillVisible(env.desk), false, "no pill");
  assert.equal(cardVisible(env.desk), false, "no card");
  assert.deepEqual(noteLines(env.desk), [], "no 'held back' note");
  assert.equal(mode(env), "watching");
  const hist = env.ctl.getState().history;
  assert.equal(hist.length, 1);
  assert.equal(hist[0].text, "stayed quiet: says already paid");
  assert.equal(panelEl(env.desk).hidden, true, "History is closed until the person opens it");
  assert.match(toolBtn(env.desk, "history").textContent, /History \(1\)/);

  toolBtn(env.desk, "history").fire("click");
  assert.equal(panelEl(env.desk).hidden, false);
  assert.ok(panelEl(env.desk).all().some((n) => n.textContent === "INV-204 · stayed quiet: says already paid"));
  toolBtn(env.desk, "history").fire("click");
  assert.equal(panelEl(env.desk).hidden, true);
});

test("History skips local guards (typing, idle, waved off) and screen-not-ready reasons", async () => {
  const env = mount({ fetchApi: makeFetch({ notice: (b) => silentFixture(b.case_id, { reason_silent: "reply_not_visible", why: "reply not open yet", held_back_reason: "reply not open yet" }) }) });
  await readReplyAndWait(env);
  assert.deepEqual(env.ctl.getState().history, []);
});

test("question pill: the safe option is worded as a question, alternatives are clickable choices", async () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  const fetchApi = makeFetch({
    notice: () => questionFixture(),
    execute: (b) => ({ ...receiptFor(b, b.action_type === "draft_reminder" ? "awaiting_send_confirmation" : "done"), confirm_send_prompt: b.action_type === "draft_reminder" ? "Reminder email for INV-118 is ready. Confirm & Send?" : null }),
  });
  const env = mount({ desk, fetchApi });
  await readReplyAndWait(env);
  assert.match(pillText(desk), /No exact day\. Draft reminder\?/);
  const choices = pillEl(desk).children.filter((c) => c.dataset.action === "choose");
  assert.deepEqual(choices.map((c) => c.textContent), ["Yes", "Schedule follow-up"]);
  assert.deepEqual(pillButtons(desk), ["choose", "choose", "wave_off"]);
  assert.match(pillText(desk), /⌥→/);

  choices[1].fire("click"); // pick the alternative
  await flush();
  const exec = fetchApi.of("/api/v1/execute");
  assert.equal(exec.length, 1);
  assert.equal(exec[0].body.action_type, "schedule_followup");
  assert.deepEqual(exec[0].body.edited_values, {}, "the safe default's ghost values are not sent for an alternative");
  assertValid("ExecutionRequest", exec[0].body);
  assert.equal(desk.body.value, "", "nothing was written into the draft field");
  assert.equal(mode(env), "done");
});

test("question pill: the default choice runs the safe option", async () => {
  const desk = createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE });
  const fetchApi = makeFetch({ notice: () => questionFixture(), execute: (b) => ({ ...receiptFor(b, "awaiting_send_confirmation"), confirm_send_prompt: "ready" }) });
  const env = mount({ desk, fetchApi });
  await readReplyAndWait(env);
  pillEl(desk).children.find((c) => c.dataset.action === "choose" && c.dataset.index === "-1").fire("click");
  await flush();
  assert.equal(fetchApi.of("/api/v1/execute")[0].body.action_type, "draft_reminder");
  assert.equal(mode(env), "confirm_send", "a draft still waits for Confirm & Send");
});

test("learned note: 'Learned: already paid -> stay quiet · Undo' is a quiet line with a working Undo (no pop-up)", async () => {
  const learned = { ...silentFixture("INV-342"), kind: "learned_note", learned_id: "L1", what: "Learned: already paid -> stay quiet", pill_text: "Learned: already paid -> stay quiet", why: "learned" };
  const fetchApi = makeFetch({ notice: () => learned });
  const env = mount({ fetchApi });
  await readReplyAndWait(env);
  assert.equal(mode(env), "watching", "no mascot peek, no pill");
  assert.equal(pillVisible(env.desk), false);
  assert.deepEqual(noteLines(env.desk), ["Learned: already paid -> stay quiet"]);
  assert.equal(noteUndo(env.desk).textContent, "· Undo");
  noteUndo(env.desk).fire("click");
  await flush();
  assert.deepEqual(noteLines(env.desk), []);
  const outs = fetchApi.of("/api/v1/outcome");
  assert.equal(outs.length, 1);
  assert.equal(outs[0].body.kind, "undo_learning");
  assert.equal(outs[0].body.learned_id, "L1");
  assertValid("OutcomeEvent", outs[0].body);
  assert.ok(env.ctl.getState().history.some((h) => h.kind === "undone" && /already paid/.test(h.text)));
});

test("done-on-its-own note: 'Done: follow-up Mon 14 Dec · Undo' with a working Undo (no pop-up)", async () => {
  const env = mount();
  env.ctl.noteDone({ text: "follow-up Mon 14 Dec", undo_token: "u-9", case_id: "INV-204" });
  assert.deepEqual(noteLines(env.desk), ["Done: follow-up Mon 14 Dec"]);
  assert.equal(pillVisible(env.desk), false);
  assert.equal(mode(env), "watching");
  noteUndo(env.desk).fire("click");
  await flush();
  assert.deepEqual(noteLines(env.desk), []);
  assert.ok(env.ctl.getState().history.some((h) => h.kind === "undone" && /follow-up Mon 14 Dec/.test(h.text)));
  assert.equal(env.fetchApi.of("/api/v1/undo").length, 0, "a simulated action is undone locally, never over the network");
  env.ctl.noteDone({ text: "no token", case_id: "INV-1" });
  assert.equal(noteUndo(env.desk), undefined, "no Undo without an undo token");
  await env.clock.advance(13000);
  assert.deepEqual(noteLines(env.desk), [], "quiet notes fade on their own");
});

test("repeat prompt: 'Same for the other 3?' asks once, nothing runs as a batch, no 'Save as routine?' pop-up", async () => {
  const repeat = {
    ...followupProposal("INV-204"), proposal_id: "prop-r", kind: "repeat_offer", action_type: "schedule_followup", pill_text: "Same for the other 3? ⌥→", ghost_fields: [],
    repeat_targets: [{ case_id: "INV-301", label: "Acme" }, { case_id: "INV-302", label: "Birch" }, { case_id: "INV-303", label: "Cedar" }],
  };
  assertValid("Proposal", repeat);
  const seen = [];
  const fetchApi = makeFetch({ notice: () => repeat });
  const env = mount({ fetchApi, reportOutcomes: true, onRepeat: (targets) => seen.push(...targets.map((x) => x.case_id)) });
  await readReplyAndWait(env);
  assert.match(pillText(env.desk), /Same for the other 3\?/);
  assert.deepEqual(pillButtons(env.desk), ["accept", "wave_off"]);
  assert.ok(!/save as/i.test(pillText(env.desk) + cardText(env.desk)), "no 'Save as routine?' pop-up");
  key(env.desk.read, "ArrowRight", { altKey: true });
  await flush();
  assert.deepEqual(seen, ["INV-301", "INV-302", "INV-303"]);
  assert.equal(fetchApi.of("/api/v1/execute").length, 0, "nothing runs as a batch");
  const outs = fetchApi.of("/api/v1/outcome");
  assert.equal(outs[0].body.kind, "accepted");
  assert.equal(outs[0].body.detail, "repeat");
  assert.deepEqual(noteLines(env.desk), ["OK, checking the other 3 one by one"]);
  assert.equal(mode(env), "watching");
});

test("repeat prompt: 'No' waves it off and reports waved_off", async () => {
  const repeat = { ...followupProposal("INV-204"), kind: "repeat_offer", pill_text: "Same for the other 2? ⌥→", ghost_fields: [], repeat_targets: [{ case_id: "INV-301", label: "Acme" }, { case_id: "INV-302", label: "Birch" }] };
  const fetchApi = makeFetch({ notice: () => repeat });
  const env = mount({ fetchApi, reportOutcomes: true });
  await readReplyAndWait(env);
  pillButton(env.desk, "wave_off").fire("click");
  await flush();
  assert.equal(fetchApi.of("/api/v1/outcome")[0].body.kind, "waved_off");
  assert.equal(mode(env), "waved_off");
});

test("one accept key everywhere: every pill advertises ⌥→, ⌥↑ only opens details, Tab/Enter are never accept", async () => {
  for (const proposal of [followupProposal(), draftProposal("INV-118"), questionFixture()]) {
    const env = mount({ desk: createDesk({ caseId: proposal.case_id }), fetchApi: makeFetch({ notice: () => proposal }) });
    await readReplyAndWait(env);
    assert.match(pillText(env.desk), /⌥→/);
    assert.ok(!/⌥↑/.test(pillText(env.desk)), "no second accept hint");
    assert.equal(key(env.desk.read, "ArrowUp", { altKey: true }).defaultPrevented, true);
    assert.equal(mode(env), "offer", "⌥↑ never accepts");
    key(env.desk.date, "Tab");
    key(env.desk.date, "Enter");
    assert.equal(mode(env), "offer", "Tab / Enter never accept");
    key(env.desk.read, "ArrowRight", { altKey: true });
    await flush();
    assert.notEqual(mode(env), "offer", "⌥→ accepts");
    env.ctl.destroy();
  }
});

test("typed user_note (⌥Space): sent with the next notice, the offer updates BEFORE anything runs", async () => {
  const seen = [];
  const fetchApi = makeFetch({
    notice: (b) => {
      seen.push(b);
      if (!b.user_note) return followupProposal(b.case_id);
      return {
        ...followupProposal(b.case_id), proposal_id: "prop-2", what: "Schedule follow-up: Wed 16 Dec (your note)", why: 'Your note: "set it for Wednesday" → date → Wed 16 Dec',
        source_summary: "From 2 past runs · Changed by your note", ghost_fields: [{ field_id: "followup-date", label: "Follow-up date", value: "2026-12-16" }],
      };
    },
  });
  const env = mount({ fetchApi });
  await readReplyAndWait(env);
  assert.equal(key(env.desk.read, " ", { altKey: true }).defaultPrevented, true);
  assert.equal(env.ctl.getState().noteEditing, true);
  env.ctl.addNote("set it for Wednesday");
  await flush();
  assert.equal(seen.length, 2);
  assert.equal(seen[1].user_note, "set it for Wednesday");
  assert.equal(seen[1].in_reply_to, "prop-1");
  assertValid("NoticeEvent", seen[1]);
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 0, "nothing ran yet");
  assert.equal(mode(env), "offer");
  assert.equal(env.desk.date.value, "2026-12-16", "the real field shows what Pip understood");
  assert.match(cardText(env.desk), /Your note: "set it for Wednesday"/);
  assert.match(cardText(env.desk), /Wed 16 Dec/);
  await env.ctl.accept();
  const exec = env.fetchApi.of("/api/v1/execute")[0].body;
  assert.equal(exec.edited_values["followup-date"], "2026-12-16");
  assert.equal(exec.edited_values.operator_note, undefined, "an understood note is not applied twice");
});

test("typed user_note: a note Pip does not understand stays a question and still reaches the executor; 'not now' cancels", async () => {
  let reply = "question";
  const fetchApi = makeFetch({
    notice: (b) => {
      if (!b.user_note) return followupProposal(b.case_id);
      return reply === "question" ? { ...followupProposal(b.case_id), kind: "question", why: "I can change the date, the draft text, the queue, or cancel. What should change?" }
        : silentFixture(b.case_id, { reason_silent: "user_cancelled", why: "cancelled, as you asked", held_back_reason: "cancelled, as you asked" });
    },
  });
  const env = mount({ fetchApi });
  await readReplyAndWait(env);
  env.ctl.addNote("mention the 5% late fee");
  await env.ctl.accept();
  assert.equal(env.fetchApi.of("/api/v1/execute")[0].body.edited_values.operator_note, "mention the 5% late fee");

  const env2 = mount({ fetchApi: makeFetch({ notice: (b) => (b.user_note ? silentFixture(b.case_id, { reason_silent: "user_cancelled", why: "cancelled, as you asked" }) : followupProposal(b.case_id)) }), desk: createDesk() });
  await readReplyAndWait(env2);
  env2.ctl.addNote("not now");
  await flush();
  assert.equal(mode(env2), "waved_off");
  assert.equal(env2.fetchApi.of("/api/v1/execute").length, 0);
  assert.ok(env2.ctl.getState().history.some((h) => /cancelled by note/.test(h.text)));
});

test("optional voice note: a fake recogniser feeds the same user_note path; no mic without speech support", async () => {
  const seen = [];
  const speech = { supported: true, start(onText) { seen.push("start"); this.onText = onText; }, stop() { seen.push("stop"); } };
  const fetchApi = makeFetch({ notice: (b) => (b.user_note ? { ...followupProposal(b.case_id), why: 'Your note: "' + b.user_note + '" → date → Wed 16 Dec' } : followupProposal(b.case_id)) });
  const env = mount({ fetchApi, speech });
  await readReplyAndWait(env);
  assert.equal(env.ctl.speechAvailable, true);
  env.ctl.startNote();
  env.ctl.startNote(); // second ⌥Space toggles listening
  assert.equal(env.ctl.getState().listening, true);
  assert.equal(q(env.desk, ".pip-dock").dataset.mascot, "listening");
  speech.onText("set it for Wednesday");
  await flush();
  assert.equal(env.ctl.getState().listening, false);
  assert.equal(fetchApi.of("/api/v1/notice").at(-1).body.user_note, "set it for Wednesday");

  const plain = mount({ speech: null });
  assert.equal(plain.ctl.speechAvailable, false, "headless / unsupported: typed notes only");
});

test("Routines view: plain-sentence cards, suggested routines marked 'new, asks first' and deletable, learned items with Undo", async () => {
  const env = mount({ fetchApi: makeFetch() });
  const store = env.ctl.client.mockStore;
  store.addSuggestedRoutine({ id: "suggested-1", title: "Follow up when customer names a date", summary: "Ask me first: on.", rules: ["When a customer names a payment date → set a follow-up for the next workday."] });
  store.addLearned({ id: "L9", name: "already paid -> stay quiet", routine_id: "invoice-follow-up", learned_from: "INV-342", status: "pending" });
  toolBtn(env.desk, "routines").fire("click");
  await flush();
  const text = () => panelEl(env.desk).all().map((n) => n.textContent);
  assert.equal(panelEl(env.desk).hidden, false);
  assert.ok(text().includes("Invoice follow-up"));
  assert.ok(text().some((x) => /^When .* → set a follow-up for the next workday\.$/.test(x)), "plain-sentence rule");
  assert.ok(text().includes("Offline demo data (mock)."));
  const card = (id) => panelEl(env.desk).all().find((n) => n.dataset.routine === id);
  assert.ok(card("suggested-1").all().some((n) => n.textContent === "new, asks first"));
  assert.ok(card("invoice-follow-up").all().some((n) => /Learned: already paid -> stay quiet \(new\)/.test(n.textContent)));
  assert.ok(!card("invoice-follow-up").all().some((n) => n.dataset.action === "delete_routine"), "only suggested routines are deletable");

  card("invoice-follow-up").all().find((n) => n.dataset.action === "undo_learning").fire("click");
  await flush();
  const outs = env.fetchApi.of("/api/v1/outcome");
  assert.equal(outs.at(-1).body.kind, "undo_learning");
  assert.equal(outs.at(-1).body.learned_id, "L9");
  assert.ok(!text().some((x) => /already paid -> stay quiet/.test(x)), "undone item leaves the card");

  card("suggested-1").all().find((n) => n.dataset.action === "delete_routine").fire("click");
  await flush();
  assert.equal(card("suggested-1"), undefined, "suggested routine deleted");
});

test("outcome reports are opt-in: by default accept / wave-off / undo send only notice, execute, confirm-send, undo (desktop-shell and main's server allow no more)", async () => {
  const fetchApi = makeFetch();
  const env = mount({ fetchApi });
  await readReplyAndWait(env);
  pillButton(env.desk, "wave_off").fire("click");
  await flush();
  assert.deepEqual(fetchApi.of("/api/v1/outcome"), []);
});

// ---- 11. issue #73: the card and the inline cue follow the FIRST input event (document capture runs first) ----
/** What a user does in a browser: the value changes, then ONE bubbling input event (typing, paste, cut, clear). */
const userSets = (el, value, inputType = "insertText") => { el.value = value; return el.fire("input", { inputType }); };
const cueEls = (desk) => desk.doc.querySelectorAll(".pip-edit-cue");
const cardWhat = (desk) => cardEl(desk).querySelector(".what") ? cardEl(desk).querySelector(".what").children.map((c) => c.textContent).filter((t) => t !== "WHAT") : [];
const quoteText = (desk) => cardEl(desk).all().filter((n) => n.tagName === "BLOCKQUOTE").map((n) => n.textContent);

test("#73 harness: document capture listeners run before the field handler, and the tree has browser parent links", () => {
  const desk = createDesk();
  const order = [];
  desk.doc.addEventListener("input", () => order.push("doc-capture"), true);
  desk.doc.addEventListener("input", () => order.push("doc-bubble"));
  desk.followDetails.addEventListener("input", () => order.push("details-bubble"));
  desk.date.addEventListener("input", () => order.push("field"));
  desk.date.fire("input");
  assert.deepEqual(order, ["doc-capture", "field", "details-bubble", "doc-bubble"]);
  assert.equal(desk.date.parentElement, desk.dateLabel);
  assert.equal(desk.dateLabel.parentNode, desk.followDetails);
  assert.equal(desk.date.parent, undefined, "no fake-only .parent shortcut");
  assert.equal(desk.date.closest("label"), desk.dateLabel);
});

test("#73 INV-204: clearing the date refreshes both card lines and shows the cue on the FIRST input event", async () => {
  const env = mount();
  await readReplyAndWait(env);
  key(env.desk.read, "ArrowUp", { altKey: true });
  assert.deepEqual(cardWhat(env.desk), ["Schedule follow-up: Mon 14 Dec (2026-12-14)", "Follow-up date: 2026-12-14"]);
  const quote = quoteText(env.desk);
  assert.deepEqual(quote, ["“" + FRIDAY + "”"]);

  userSets(env.desk.date, "", "deleteContentBackward");
  assert.doesNotMatch(cardText(env.desk), /14 Dec|2026-12-14/, "neither card line keeps the old date");
  assert.deepEqual(cardWhat(env.desk), ["Enter a valid follow-up date before running.", "Follow-up date: (empty)"]);
  assert.deepEqual(quoteText(env.desk), quote, "the customer's quote stays separate and unchanged");
  assert.deepEqual(cueTexts(env.desk), ["Enter a valid follow-up date before running."]);
  const cue = cueEls(env.desk)[0];
  assert.ok(cue.isConnected, "the cue is really attached to the page");
  assert.equal(cue.parentNode, env.desk.followDetails, "next to the field, inside its details block");
  assert.equal(env.desk.dateLabel.nextSibling, cue, "directly below the labelled date field");
  assert.ok(env.desk.date.classList.contains("pip-ghost-invalid"));
  assert.equal(execCount(env), 0);

  key(env.desk.date, "Tab"); // #42: Tab keeps its normal meaning and never approves
  key(env.desk.date, "ArrowRight", { altKey: true }); // ⌥→ is the one accept key: blocked by the #65 guard
  await env.ctl.accept();
  await flush();
  assert.equal(execCount(env), 0, "#65 guard: an invalid edit makes zero execute requests");
});

test("#73 INV-204: entering 17 Dec updates heading AND field line, drops the cue, then ONE execute after approval", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  userSets(env.desk.date, "");
  userSets(env.desk.date, "2026-12-17");
  assert.deepEqual(cardWhat(env.desk), ["Schedule follow-up: Thu 17 Dec (2026-12-17)", "Follow-up date: 2026-12-17"]);
  assert.doesNotMatch(cardText(env.desk), /Mon 14 Dec|2026-12-14/);
  assert.deepEqual(quoteText(env.desk), ["“" + FRIDAY + "”"]);
  assert.deepEqual(cueTexts(env.desk), [], "cue is removed once corrected");
  assert.ok(!env.desk.date.classList.contains("pip-ghost-invalid"));
  assert.equal(execCount(env), 0, "nothing is sent before approval");
  key(env.desk.date, "ArrowRight", { altKey: true });
  await flush();
  const execs = env.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1);
  assert.equal(execs[0].body.edited_values["followup-date"], "2026-12-17");
  assertValid("ExecutionRequest", execs[0].body);
  assert.equal(mode(env), "done");
  assert.deepEqual(cueEls(env.desk), [], "no cue element is left on the page after approval");
});

test("#73 INV-204: pasting a date replaces the pending value (valid and invalid) on the first input event", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  userSets(env.desk.date, "2026-02-31", "insertFromPaste");
  assert.deepEqual(cardWhat(env.desk), ["Enter a valid follow-up date (YYYY-MM-DD).", "Follow-up date: 2026-02-31"]);
  assert.deepEqual(cueTexts(env.desk), ["Enter a valid follow-up date (YYYY-MM-DD)."]);
  userSets(env.desk.date, "2026-12-16", "insertFromPaste");
  assert.deepEqual(cardWhat(env.desk), ["Schedule follow-up: Wed 16 Dec (2026-12-16)", "Follow-up date: 2026-12-16"]);
  assert.deepEqual(cueTexts(env.desk), []);
  env.desk.date.fire("change"); // a picker may also fire change: still the same pending value
  assert.deepEqual(cardWhat(env.desk), ["Schedule follow-up: Wed 16 Dec (2026-12-16)", "Follow-up date: 2026-12-16"]);
  assert.equal(execCount(env), 0);
});

test("#73 INV-118: clearing / blanking the draft refreshes the card and cue at once; correction -> ONE execute", async () => {
  for (const blank of ["", "  \n "]) {
    const env = draftEnv();
    await readReplyAndWait(env);
    env.ctl.openDetails();
    assert.match(cardText(env.desk), /Reminder draft: Hi Alder Studio/);
    const quote = quoteText(env.desk);
    userSets(env.desk.body, blank, "deleteByCut");
    assert.doesNotMatch(cardText(env.desk), /Hi Alder Studio/, "the old draft is gone from the card");
    assert.deepEqual(cardWhat(env.desk), ["Enter a reminder draft before running.", "Reminder draft: (empty)"]);
    assert.deepEqual(quoteText(env.desk), quote);
    assert.deepEqual(cueTexts(env.desk), ["Enter a reminder draft before running."]);
    const cue = cueEls(env.desk)[0];
    assert.equal(cue.parentNode, env.desk.draftDetails);
    assert.equal(env.desk.bodyLabel.nextSibling, cue, "directly below the draft field");
    key(env.desk.body, "Enter", { ctrlKey: true });
    await env.ctl.accept();
    await flush();
    assert.equal(execCount(env), 0, "#65 guard: zero execute requests for a blank draft");

    userSets(env.desk.body, "Hi Alder Studio, quick nudge on INV-118.", "insertFromPaste");
    assert.match(cardText(env.desk), /Reminder draft: Hi Alder Studio, quick nudge on INV-118\./);
    assert.doesNotMatch(cardText(env.desk), /Enter a reminder draft/);
    assert.deepEqual(cueTexts(env.desk), []);
    await env.ctl.accept();
    await flush();
    const execs = env.fetchApi.of("/api/v1/execute");
    assert.equal(execs.length, 1);
    assert.equal(execs[0].body.edited_values["reminder-draft"], "Hi Alder Studio, quick nudge on INV-118.");
    assert.equal(sendCount(env), 0, "sending still needs its own confirmation");
  }
});

test("#73 the cue is cleared by dismissal, Esc and a case change; the cleared edit is kept for dismissal", async () => {
  // dismissal (Esc / Not now)
  let env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  userSets(env.desk.date, "");
  assert.equal(cueTexts(env.desk).length, 1);
  key(env.desk.date, "Escape");
  assert.deepEqual(cueEls(env.desk), [], "dismissal removes the cue element");
  assert.ok(!env.desk.date.classList.contains("pip-ghost-invalid"));
  assert.equal(env.desk.date.value, "");
  env.ctl.openDetails();
  assert.equal(cueTexts(env.desk).length, 1, "reopening shows the cue again for the still-empty field");
  assert.equal(cueEls(env.desk).length, 1, "never more than one cue per field");
  env.ctl.dismiss();
  assert.deepEqual(cueEls(env.desk), []);

  // case change (INV-204 -> another invoice from the queue)
  env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  userSets(env.desk.date, "not a date");
  assert.equal(cueTexts(env.desk).length, 1);
  env.desk.qBtn.fire("click");
  assert.deepEqual(cueEls(env.desk), [], "switching the case removes the cue");
  assert.ok(!env.desk.date.classList.contains("pip-ghost-invalid"));
  assert.equal(mode(env), "watching");
  assert.equal(execCount(env), 0);

  // same for the draft (INV-118) and for Watch OFF
  const d = draftEnv();
  await readReplyAndWait(d);
  d.ctl.openDetails();
  userSets(d.desk.body, "");
  assert.equal(cueTexts(d.desk).length, 1);
  d.ctl.setWatching(false);
  assert.deepEqual(cueEls(d.desk), []);
  assert.equal(execCount(d), 0);
});

test("#73 an edit typed while the preview is closed does not leak a card refresh or a request", async () => {
  const env = mount();
  await readReplyAndWait(env);
  assert.equal(env.ctl.getState().detailsOpen, false);
  userSets(env.desk.date, "2026-12-20");
  assert.equal(mode(env), "watching", "typing elsewhere still withdraws a quiet offer");
  assert.deepEqual(cueEls(env.desk), []);
  assert.equal(execCount(env), 0);
});

// ---- 12. issue #97: the FIRST click on Run after editing must reach the pressed button ---------------
/**
 * Real pointer order when the user edits a field and clicks Run without Tab:
 * mousedown on Run -> the field blurs -> its `change` event -> mouseup -> click on Run.
 * The fake DOM has no layout, so the click is delivered to the button that was pressed on mousedown
 * only if that very element is still attached (a detached button never receives the click, like in Chromium).
 */
const pointerClickRun = (env, field) => {
  const pressed = pillButton(env.desk, "accept");
  assert.ok(pressed, "Run button is on screen");
  if (field) field.fire("change");
  if (pressed.isConnected) pressed.fire("click");
  return pressed;
};
const confirmCount = (env) => env.fetchApi.of("/api/v1/confirm-send").length;

async function openDraftPreview() {
  const d = draftEnv();
  await readReplyAndWait(d);
  d.ctl.openDetails();
  return d;
}

test("#97 INV-118: direct edit, then the first click on Run (no Tab) posts exactly ONE execute with the edited text", async () => {
  const d = await openDraftPreview();
  userSets(d.desk.body, "Hi Alder Studio, short valid nudge.");
  assert.ok(cardText(d.desk).includes("short valid nudge"), "#73: the preview already follows the input event");
  const before = pillButton(d.desk, "accept"); // the button the pointer goes down on
  const pressed = pointerClickRun(d, d.desk.body);
  await flush();
  assert.equal(pressed, before, "the blur change after an unchanged preview keeps the pressed Run button");
  const execs = d.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1, "first click posts exactly one execute");
  assert.equal(execs[0].body.edited_values["reminder-draft"], "Hi Alder Studio, short valid nudge.");
  assertValid("ExecutionRequest", execs[0].body);
  assert.equal(mode(d), "confirm_send", "sending stays behind the separate confirmation");
  assert.equal(confirmCount(d), 0);
});

test("#97 INV-118: clear then edit, then the first click on Run (no Tab) posts exactly ONE execute", async () => {
  const d = await openDraftPreview();
  userSets(d.desk.body, "", "deleteContentBackward");
  assert.deepEqual(cueTexts(d.desk), ["Enter a reminder draft before running."]);
  userSets(d.desk.body, "Hi Alder Studio, pasted after clearing.", "insertFromPaste");
  assert.deepEqual(cueTexts(d.desk), []);
  pointerClickRun(d, d.desk.body);
  await flush();
  const execs = d.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1);
  assert.equal(execs[0].body.edited_values["reminder-draft"], "Hi Alder Studio, pasted after clearing.");
  assert.equal(mode(d), "confirm_send");
  assert.equal(confirmCount(d), 0);
});

test("#97 INV-118: Tab first, and unchanged draft, still post exactly ONE execute on the first click", async () => {
  for (const edit of [true, false]) {
    const d = await openDraftPreview();
    if (edit) userSets(d.desk.body, "Hi Alder Studio, tabbed out first.");
    key(d.desk.body, "Tab");
    d.desk.body.fire("change"); // Tab already blurred the field, so the click itself causes no new change
    pointerClickRun(d, null);
    await flush();
    const execs = d.fetchApi.of("/api/v1/execute");
    assert.equal(execs.length, 1, edit ? "Tab first" : "unchanged");
    if (edit) assert.equal(execs[0].body.edited_values["reminder-draft"], "Hi Alder Studio, tabbed out first.");
    assert.equal(mode(d), "confirm_send");
    assert.equal(confirmCount(d), 0);
  }
});

test("#97 INV-204: a changed date + first click on Run keeps the button and executes the edited date once", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.openDetails();
  userSets(env.desk.date, "2026-12-17");
  pointerClickRun(env, env.desk.date);
  await flush();
  const execs = env.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1);
  assert.equal(execs[0].body.edited_values["followup-date"], "2026-12-17");
});

test("#97 a blur change that DOES change the preview still refreshes card and cue (no stale preview)", async () => {
  const d = await openDraftPreview();
  d.desk.body.value = ""; // value changed without an input event: only the change event reports it
  d.desk.body.fire("change");
  assert.ok(cardText(d.desk).includes("Reminder draft: (empty)"), cardText(d.desk));
  assert.deepEqual(cueTexts(d.desk), ["Enter a reminder draft before running."]);
  pointerClickRun(d, d.desk.body);
  await d.ctl.accept();
  await flush();
  assert.equal(execCount(d), 0, "blank text never executes");
  assert.equal(mode(d), "offer");
});

test("#97 blank draft: first click on Run after clearing posts zero executes and keeps the offer open", async () => {
  const d = await openDraftPreview();
  userSets(d.desk.body, "", "deleteContentBackward");
  pointerClickRun(d, d.desk.body);
  await flush();
  assert.equal(execCount(d), 0);
  assert.equal(mode(d), "offer");
  assert.deepEqual(cueTexts(d.desk), ["Enter a reminder draft before running."]);
});

test("#97 repeated clicks on Run never duplicate the save or confirm/send", async () => {
  const d = await openDraftPreview();
  userSets(d.desk.body, "Hi Alder Studio, one save only.");
  const pressed = pointerClickRun(d, d.desk.body);
  pressed.fire("click");
  const next = pillButton(d.desk, "accept");
  if (next) { next.fire("click"); next.fire("click"); }
  await flush();
  assert.equal(execCount(d), 1);
  assert.equal(confirmCount(d), 0, "a repeated click never confirms the send");
  assert.equal(mode(d), "confirm_send");
});
