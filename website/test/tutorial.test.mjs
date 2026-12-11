import test from "node:test";
import assert from "node:assert/strict";
import { initialState, reduce, pillView, mascotState, guideStep, keyToAction, canSave, MIN_PAUSE_MS } from "../tutorial.mjs";

const run = (s, ...actions) => actions.reduce(reduce, s);

test("starts with Watch OFF, Pip asleep and no pill", () => {
  const s = initialState();
  assert.equal(s.watch, false);
  assert.equal(mascotState(s), "sleeping");
  assert.equal(pillView(s).visible, false);
  assert.equal(run(s, { type: "read" }, { type: "pause", ms: 5000 }).offer, null, "no offer while Watch is off");
  assert.match(guideStep(s).text, /Watch on/);
});

test("INV-204: Watch ON -> read -> pause -> review -> edit -> save -> Undo", () => {
  let s = run(initialState(), { type: "toggleWatch" });
  assert.equal(mascotState(s), "idle");
  assert.equal(pillView(s).text, "Watching quietly");
  s = run(s, { type: "pause", ms: 5000 });
  assert.equal(s.offer, null, "no offer before the reply is read");
  s = run(s, { type: "read" }, { type: "pause", ms: MIN_PAUSE_MS - 1 });
  assert.equal(s.offer, null, "too short a pause stays quiet");
  s = run(s, { type: "pause", ms: MIN_PAUSE_MS });
  assert.deepEqual(s.offer, { caseId: "INV-204" });
  assert.equal(mascotState(s), "peek");
  assert.equal(pillView(s).text, "Follow up INV-204?");
  assert.deepEqual(pillView(s).actions.map((a) => a.id), ["review", "waveOff"]);
  s = run(s, { type: "review" });
  assert.equal(s.card, true);
  assert.equal(s.edit, "2026-12-14");
  s = run(s, { type: "edit", value: "16.12." });
  assert.equal(canSave(s), false);
  assert.equal(run(s, { type: "save" }).pending, null, "invalid date cannot be saved");
  s = run(s, { type: "edit", value: "2026-12-16" }, { type: "save" });
  assert.equal(s.pending, "saving");
  assert.equal(mascotState(s), "working");
  s = run(s, { type: "finishSave" });
  assert.equal(s.records["INV-204"].followup, "2026-12-16");
  assert.equal(s.offer, null);
  assert.equal(mascotState(s), "done");
  assert.match(pillView(s).text, /Follow-up on 2026-12-16/);
  assert.deepEqual(pillView(s).actions.map((a) => a.id), ["undo"]);
  s = run(s, { type: "undo" });
  assert.equal(s.records["INV-204"].followup, null);
  assert.equal(s.undo, null);
  assert.ok(s.progress.watch && s.progress.review204 && s.progress.saved204 && s.progress.undo204);
});

test("INV-118 stays draft-only: Confirm & Send and Keep draft both keep a draft, never a send", () => {
  for (const finish of ["confirmSend", "keepDraft"]) {
    let s = run(initialState(), { type: "toggleWatch" }, { type: "select", id: "INV-118" }, { type: "read" }, { type: "pause", ms: 700 });
    assert.equal(pillView(s).text, "Draft reminder INV-118?");
    s = run(s, { type: "review" });
    assert.match(s.edit, /^Hi Alder Studio,/);
    s = run(s, { type: "edit", value: "Hi Alder Studio, any date yet?" }, { type: "save" });
    assert.ok(s.confirm, "save asks for an explicit choice");
    assert.equal(mascotState(s), "asking");
    assert.equal(run(s, { type: "edit", value: "changed" }).confirm.draft, "Hi Alder Studio, any date yet?");
    s = run(s, { type: finish });
    assert.deepEqual(s.records["INV-118"], { draft: "Hi Alder Studio, any date yet?", status: "draft" });
    assert.match(s.receipt.text, /nothing was sent/i);
    assert.equal(JSON.stringify(s).includes('"sent"'), false);
    assert.equal(guideStep(s).index > 0 || s.progress.draft118, true);
  }
});

test("quiet rules: typing, wave-off, switching invoices and Watch off", () => {
  let s = run(initialState(), { type: "toggleWatch" }, { type: "read" }, { type: "typing", typing: true }, { type: "pause", ms: 900 });
  assert.equal(s.offer, null);
  assert.equal(pillView(s).text, "Waiting while you type");
  s = run(s, { type: "typing", typing: false }, { type: "pause", ms: 900 });
  assert.ok(s.offer);
  s = run(s, { type: "waveOff" }, { type: "pause", ms: 900 });
  assert.equal(s.offer, null);
  assert.match(pillView(s).text, /Quiet for this invoice/);
  s = run(initialState(), { type: "toggleWatch" }, { type: "read" }, { type: "pause", ms: 900 }, { type: "review" }, { type: "toggleWatch" });
  assert.equal(s.offer, null); assert.equal(s.card, false); assert.equal(pillView(s).visible, false);
  s = run(initialState(), { type: "toggleWatch" }, { type: "read" }, { type: "pause", ms: 900 }, { type: "select", id: "INV-118" });
  assert.equal(s.offer, null, "switching invoices withdraws the offer");
  assert.equal(run(s, { type: "reset" }).watch, false);
});

test("keyboard map: Ctrl Shift Space, Alt Up, Esc; Enter and Tab never approve", () => {
  let s = initialState();
  assert.deepEqual(keyToAction({ key: " ", code: "Space", ctrlKey: true, shiftKey: true }, s), { type: "toggleWatch" });
  s = run(s, { type: "toggleWatch" }, { type: "read" }, { type: "pause", ms: 900 });
  assert.deepEqual(keyToAction({ key: "ArrowUp", altKey: true }, s), { type: "review" });
  assert.equal(keyToAction({ key: "Enter" }, s), null);
  assert.equal(keyToAction({ key: "Tab" }, s), null);
  assert.equal(keyToAction({ key: "ArrowUp", altKey: true, inField: true }, s), null, "no shortcuts while typing");
  s = run(s, { type: "review" });
  assert.deepEqual(keyToAction({ key: "ArrowUp", altKey: true }, s), { type: "closeCard" });
  assert.deepEqual(keyToAction({ key: "Escape", inField: true }, s), { type: "waveOff" });
  s = run(s, { type: "waveOff" });
  assert.equal(s.card, false);
  assert.ok(s.offer, "first Esc closes details");
  s = run(s, { type: "waveOff" });
  assert.equal(s.offer, null, "second Esc waves the offer off");
});
