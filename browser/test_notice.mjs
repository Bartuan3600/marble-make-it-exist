import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { buildNoticeEvent, shouldSendNotice, createNoticeDetector, MIN_IDLE_MS } from "./notice.js";
import { createGhostSession, applyGhostFields, clearGhostFields } from "./ghost-overlay.js";
import { createPipClient, mockNotice, mockExecute, buildExecutionRequest } from "./api-client.js";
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
  pill_text: "Follow up " + caseId + "? ⌥↑",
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
  pill_text: "Draft reminder " + caseId + "? ⌥↑",
  evidence_quote: VAGUE,
  requires_send_confirmation: true,
  ghost_fields: [{ field_id: "reminder-draft", label: "Reminder draft", value: "Hi Alder Studio,\n\nCould you share the payment date?\n\nBest regards," }],
});
const receiptFor = (req, status = "done") => ({
  run_id: "run-1", status, case_id: req.case_id, executor_mode: "mock", mock_mode: true,
  receipt_text: "Follow-up on " + (req.edited_values["followup-date"] || "?"), elapsed_ms: 3,
  steps: [{ index: 1, label: "Set date", status: "done" }], undo_token: "undo-1",
});

/** Fake fetch that records every call; notice/execute responders can be swapped per test. */
function makeFetch({ notice = (b) => followupProposal(b.case_id), execute = (b) => receiptFor(b), fail = false } = {}) {
  const calls = [];
  const impl = async (url, init) => {
    const body = JSON.parse(init.body);
    calls.push({ url, body });
    if (fail) throw new TypeError("fetch failed");
    const path = new URL(url).pathname;
    const data = path === "/api/v1/notice" ? notice(body) : path === "/api/v1/execute" ? execute(body) : null;
    return { ok: data !== null, status: data !== null ? 200 : 404, json: async () => data };
  };
  return { impl, calls, of: (p) => calls.filter((c) => new URL(c.url).pathname === p) };
}

function mount({ desk = createDesk(), fetchApi = makeFetch(), clock = createFakeClock(), watching = true, mockMode, ...rest } = {}) {
  const ctl = mountPipBrowser({
    doc: desk.doc, win: {}, fetchImpl: fetchApi.impl, watching, mockMode,
    now: clock.now, setTimer: clock.setTimer, clearTimer: clock.clearTimer, ...rest,
  });
  return { ctl, desk, fetchApi, clock };
}
const pillText = (desk) => desk.doc.getElementById("pip-pill").textContent;
const pillVisible = (desk) => !desk.doc.getElementById("pip-pill").hidden;
const cardVisible = (desk) => !desk.doc.getElementById("pip-card").hidden;
/** Click "Read latest reply" and let the 600 ms idle window pass. */
async function readReplyAndWait(env, ms = MIN_IDLE_MS) {
  env.desk.read.fire("click");
  await env.clock.advance(ms);
  await flush();
}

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

// ---- 7. controller end-to-end (fake DOM + fake backend) --------------------------------------
test("a late offer cannot outlive Watch, a case change or a new reply", async () => {
  for (const change of ["off", "off-on", "switch-back", "reply-changed", "typing"]) {
    let resolveNotice;
    const pending = new Promise((resolve) => { resolveNotice = resolve; });
    const env = mount({ fetchApi: makeFetch({ notice: () => pending }) });
    await readReplyAndWait(env);
    assert.equal(env.fetchApi.calls.length, 1);
    if (change.startsWith("off")) env.ctl.setWatching(false);
    if (change === "off-on") env.ctl.setWatching(true);
    if (change === "switch-back") env.desk.qBtn.fire("click");
    if (change === "reply-changed") env.desk.msg.textContent = VAGUE;
    if (change === "typing") {
      env.desk.body.fire("input");
      await env.clock.advance(1500);
    }
    resolveNotice(followupProposal());
    await flush();
    assert.equal(pillVisible(env.desk), false, change);
    assert.equal(env.ctl.getState(), "idle", change);
    assert.equal(env.ctl.open(), false, change);
  }
});

test("Watch off hides the preview and discards a late execution result", async () => {
  let resolveExecution;
  const pending = new Promise((resolve) => { resolveExecution = resolve; });
  const env = mount({ fetchApi: makeFetch({ execute: () => pending }) });
  await readReplyAndWait(env);
  env.ctl.open();
  const run = env.ctl.accept();
  env.ctl.setWatching(false);
  assert.equal(cardVisible(env.desk), false);
  env.ctl.setWatching(true);
  resolveExecution(receiptFor(env.fetchApi.calls.at(-1).body));
  await run;
  assert.equal(cardVisible(env.desk), false);
  assert.equal(env.ctl.getState(), "idle");
});

test("e2e: read reply + 600 ms -> POST /api/v1/notice -> quiet pill; ghost only after open", async () => {
  const env = mount();
  await readReplyAndWait(env);
  const notices = env.fetchApi.of("/api/v1/notice");
  assert.equal(notices.length, 1);
  assert.match(notices[0].url, /\/api\/v1\/notice$/);
  assertValid("NoticeEvent", notices[0].body);
  assert.equal(notices[0].body.case_id, "INV-204");
  assert.equal(notices[0].body.visible_text, FRIDAY);
  assert.equal(env.ctl.getState(), "offered");
  assert.equal(pillVisible(env.desk), true);
  assert.equal(pillText(env.desk), "Follow up INV-204? ⌥↑");
  assert.equal(env.desk.date.value, "", "no ghost text before the user opens the pill");
  assert.equal(env.desk.followDetails.open, false);

  key(env.desk.doc.body, "ArrowUp", { altKey: true }); // ⌥↑ opens
  assert.equal(env.ctl.getState(), "open");
  assert.equal(env.desk.date.value, "2026-12-14");
  assert.equal(env.desk.date.classList.contains("pip-ghost-active"), true);
  assert.equal(cardVisible(env.desk), true);
});

test("e2e: Tab accepts -> POST /api/v1/execute carries ghost value; inline edit overrides it", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.open();
  env.desk.date.value = "2026-12-15";
  env.desk.date.fire("input");
  const e = key(env.desk.date, "Tab");
  assert.equal(e.defaultPrevented, true);
  await flush();
  const execs = env.fetchApi.of("/api/v1/execute");
  assert.equal(execs.length, 1);
  assertValid("ExecutionRequest", execs[0].body);
  assert.deepEqual(execs[0].body, {
    proposal_id: "prop-1", workflow_id: "invoice-follow-up", case_id: "INV-204", action_type: "schedule_followup",
    executor_mode: "browser", edited_values: { "followup-date": "2026-12-15" }, operator_answer: null,
  });
  assert.equal(env.ctl.getState(), "done");
  assert.equal(env.desk.date.classList.contains("pip-ghost-active"), false);
  assert.equal(env.desk.date.value, "2026-12-15");
  assert.deepEqual(env.ctl.log.find((x) => x.kind === "accepted").edited_fields, ["followup-date"]);
  assert.match(env.desk.doc.getElementById("pip-card").children.at(3).textContent, /Follow-up on 2026-12-15/);
});

test("e2e: accepting an unedited ghost sends the ghost value; reminder drafts surface the send gate", async () => {
  const env = mount({
    desk: createDesk({ caseId: "INV-118", name: "Alder Studio", reply: VAGUE }),
    fetchApi: makeFetch({
      notice: () => draftProposal(),
      execute: (b) => ({ ...receiptFor(b, "awaiting_send_confirmation"), receipt_text: "Reminder drafted", confirm_send_prompt: "Confirm & Send?" }),
    }),
  });
  await readReplyAndWait(env);
  env.ctl.open();
  assert.match(env.desk.body.value, /^Hi Alder Studio/);
  await env.ctl.accept();
  const [ex] = env.fetchApi.of("/api/v1/execute");
  assert.equal(ex.body.action_type, "draft_reminder");
  assert.match(ex.body.edited_values["reminder-draft"], /^Hi Alder Studio/);
  assert.match(env.desk.doc.getElementById("pip-card").children.at(3).textContent, /Confirm & Send\?/);
});

test("e2e: Esc dismisses the ghost (pill stays), second Esc waves off; wave-off silences that invoice", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.open();
  key(env.desk.doc.body, "Escape");
  assert.equal(env.ctl.getState(), "offered", "dismiss returns to the quiet pill");
  assert.equal(env.desk.date.value, "", "ghost removed");
  assert.equal(env.desk.followDetails.open, false);
  assert.equal(pillVisible(env.desk), true);
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 0, "dismiss never executes");

  key(env.desk.doc.body, "Escape");
  assert.equal(env.ctl.getState(), "idle");
  assert.equal(pillVisible(env.desk), false);
  assert.deepEqual(env.ctl.detector.wavedOffCases(), ["INV-204"]);

  // re-reading the same invoice stays silent: no new notice request
  await env.clock.advance(2000);
  await readReplyAndWait(env, 2000);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
  assert.equal(env.ctl.log.at(-1).reason, "case_waved_off");
});

test("e2e: wave-off via ⌥← while the ghost is open also removes the ghost and suppresses", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.ctl.open();
  key(env.desk.doc.body, "ArrowLeft", { altKey: true });
  assert.equal(env.ctl.getState(), "idle");
  assert.equal(env.desk.date.value, "");
  assert.deepEqual(env.ctl.detector.wavedOffCases(), ["INV-204"]);
  assert.equal(env.fetchApi.of("/api/v1/execute").length, 0);
});

test("e2e: typing after the offer appeared withdraws it and starts a cooldown (no re-offer)", async () => {
  const env = mount();
  await readReplyAndWait(env);
  assert.equal(env.ctl.getState(), "offered");
  env.desk.body.focus();
  key(env.desk.body, "h");
  assert.equal(env.ctl.getState(), "idle");
  assert.equal(pillVisible(env.desk), false);
  assert.ok(env.ctl.log.some((x) => x.kind === "offer_cancelled" && x.reason === "user_typing"));
  await env.clock.advance(1500);
  await readReplyAndWait(env, 1000);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1, "cooldown keeps Pip quiet");
});

test("e2e: typing during the idle window means no request is made at all", async () => {
  const env = mount();
  env.desk.read.fire("click");
  await env.clock.advance(300);
  key(env.desk.body, "x");
  await env.clock.advance(3000);
  assert.equal(env.fetchApi.calls.length, 0);
  assert.equal(env.ctl.getState(), "idle");
});

test("e2e: watching OFF (default) never calls the backend; toggling ON enables it", async () => {
  const env = mount({ watching: false });
  assert.equal(env.ctl.detector.isWatching(), false);
  await readReplyAndWait(env, 2000);
  assert.equal(env.fetchApi.calls.length, 0);
  env.desk.doc.getElementById("pip-watch").fire("click");
  assert.equal(env.ctl.detector.isWatching(), true);
  assert.match(env.desk.doc.getElementById("pip-watch").textContent, /ON/);
  await readReplyAndWait(env);
  assert.equal(env.fetchApi.of("/api/v1/notice").length, 1);
});

test("e2e: switching invoice withdraws the offer; ignored pill fades with a cooldown", async () => {
  const env = mount();
  await readReplyAndWait(env);
  env.desk.qBtn.fire("click");
  assert.equal(env.ctl.getState(), "idle");
  assert.equal(pillVisible(env.desk), false);

  const env2 = mount({ offerTtlMs: 5000 });
  await readReplyAndWait(env2);
  assert.equal(env2.ctl.getState(), "offered");
  await env2.clock.advance(5000);
  assert.equal(env2.ctl.getState(), "idle");
  assert.ok(env2.ctl.log.some((x) => x.reason === "offer_faded"));
  assert.ok(env2.ctl.detector.cooldownUntil()["INV-204"] > env2.clock.now());
});

test("e2e: backend stay_silent proposals show nothing", async () => {
  const env = mount({ fetchApi: makeFetch({ notice: (b) => ({ decision: "stay_silent", reason_silent: "unknown_workflow", workflow_id: "unknown", case_id: b.case_id, pill_text: "", ghost_fields: [] }) }) });
  await readReplyAndWait(env);
  assert.equal(env.ctl.getState(), "idle");
  assert.equal(pillVisible(env.desk), false);
  assert.ok(env.ctl.log.some((x) => x.kind === "stay_silent" && x.reason === "unknown_workflow"));
});

// ---- 8. MOCK_MODE / offline fallback ------------------------------------------------------------
test("offline: unreachable backend falls back to a labelled mock proposal and mock receipt (MOCK_MODE default)", async () => {
  const env = mount({ fetchApi: makeFetch({ fail: true }) });
  await readReplyAndWait(env);
  assert.equal(env.ctl.getState(), "offered");
  assert.equal(env.ctl.log.find((x) => x.kind === "proposal").source, "mock-fallback");
  assertValid("Proposal", env.ctl.getProposal());
  env.ctl.open();
  assert.equal(env.desk.date.value, "2026-12-14");
  const out = await env.ctl.accept();
  assert.equal(out.source, "mock-fallback");
  assert.equal(out.receipt.mock_mode, true);
  assertValid("ExecutionReceipt", out.receipt);
  assert.match(env.desk.doc.getElementById("pip-card").children.at(3).textContent, /offline mock/);
});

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

test("offline: no fetch available at all still works in mock mode", async () => {
  const client = createPipClient({ fetchImpl: undefined });
  const r = await client.postNotice(buildNoticeEvent({ sessionId: "s", caseId: "INV-118", visibleText: VAGUE, replyVisible: true, idleMs: 700, userTyping: false }));
  assert.equal(r.source, "mock-fallback");
  assert.equal(r.proposal.action_type, "draft_reminder");
});

// ---- 9. keyboard map ----------------------------------------------------------------------------
test("keyboard: accept / dismiss / wave-off mapping per state", () => {
  const k = (key, extra = {}, tag = "DIV") => ({ key, altKey: false, ctrlKey: false, metaKey: false, shiftKey: false, target: { tagName: tag }, ...extra });
  assert.equal(keyAction("offered", k("ArrowUp", { altKey: true })), "open");
  assert.equal(keyAction("offered", k("Escape")), "waveoff");
  assert.equal(keyAction("offered", k("Tab")), null, "Tab does nothing until the pill is open");
  assert.equal(keyAction("open", k("Tab")), "accept");
  assert.equal(keyAction("open", k("Tab", { shiftKey: true })), null);
  assert.equal(keyAction("open", k("Enter")), "accept");
  assert.equal(keyAction("open", k("Enter", {}, "TEXTAREA")), null, "Enter in the draft stays a newline");
  assert.equal(keyAction("open", k("Enter", { metaKey: true }, "TEXTAREA")), "accept");
  assert.equal(keyAction("open", k("Enter", {}, "BUTTON")), null, "Enter on a button is the button's own job");
  assert.equal(keyAction("open", k("Escape")), "dismiss");
  assert.equal(keyAction("open", k("ArrowLeft", { altKey: true })), "waveoff");
  assert.equal(keyAction("idle", k("Escape")), null);
  assert.equal(keyAction("done", k("Tab")), null);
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
  env.ctl.open();
  const card = env.desk.doc.getElementById("pip-card");
  assert.equal(card.children[0].textContent, evil);
  assert.equal(card.children[2].textContent, "“" + evil + "”");
});
