import { test } from "node:test";
import assert from "node:assert/strict";
import { createChromeReceiver } from "../chrome-receiver.cjs";
import { A, B, fixture, result, view } from "./chrome-fixtures.mjs";
import { cardView } from "../../desktop/pill-state.mjs";

async function setup(options = {}) {
  const f = fixture();
  const paints = [], activity = [];
  let stops = 0;
  const receiver = createChromeReceiver({
    load: f.load, eligible: () => true, paint: state => paints.push(state),
    clear: () => paints.push(null), activity: item => activity.push(item),
    onStop: () => ++stops, ...options,
  });
  assert.equal(f.sessions.length, 0);
  await receiver.connect();
  return { ...f, ...f.sessions[0], receiver, paints, activity, stops: () => stops };
}

test("absent or occupied adapter leaves the desk alone, without retrying", async () => {
  for (const load of [() => { throw Error("missing"); }, () => ({ startBridge: async () => { throw Error("occupied"); } })]) {
    const f = await setup({ load });
    assert.equal(f.receiver.active, false);
    assert.equal(f.stops(), 1);
    assert.deepEqual(f.paints, []);
    assert.equal(f.receiver.act("accept", 1), false);
  }
});

test("reconnect reuses revision 1, never the paint ID or the first tab's approval", async () => {
  const { receiver, paints, calls, onView } = await setup();
  onView(view(1));
  const old = paints.length;
  onView(null);
  assert.equal(paints.at(-1), null);
  onView(view(1, { session: B }));
  const fresh = paints.length;
  assert.ok(fresh > old);
  onView(view(2)); // delayed callback from A
  assert.equal(paints.length, fresh);
  assert.equal(receiver.act("accept", old), false);
  assert.equal(receiver.act("accept", fresh), true);
  assert.deepEqual(calls, [["accept", 1, B + "/INV-204"]]);
});

test("a delayed approval for review 2 on A cannot approve review 2 on B", async () => {
  const { receiver, paints, calls, onView } = await setup();
  function review(session) {
    onView(view(1, { session }));
    assert.ok(receiver.act("toggleDetails", paints.length));
    onView(view(2, { session, mode: "review" }));
    return paints.length;
  }
  const old = review(A);
  onView(null);
  const fresh = review(B);
  assert.equal(receiver.act("accept", old), false);
  assert.ok(receiver.act("accept", fresh));
  assert.deepEqual(calls.filter(([action]) => action === "accept"), [["accept", 2, B + "/INV-204"]]);
});

test("a different case cannot continue an open review or keep its approval live", async () => {
  const { receiver, paints, onView, activity } = await setup();
  onView(view(1));
  receiver.act("accept", 1);
  onView(view(2, { mode: "review" }));
  onView(view(3, { mode: "review", id: "INV-118" }));
  assert.equal(paints.at(-1), null);
  assert.equal(receiver.act("accept", 2), false);
  assert.deepEqual(activity, []);
});

test("a changed reply on the same invoice drops fixture text and requires a fresh review", async () => {
  const { receiver, paints, onView, calls, activity } = await setup();
  onView(view(1));
  assert.ok(receiver.act("accept", 1));
  const first = view(2, { mode: "review", value: "2027-01-12" });
  first.state.proposal.evidence_quote = "Old fixture date";
  first.state.proposal.why = "Stale explanation";
  onView(first);
  assert.doesNotMatch(JSON.stringify(paints), /Old fixture date|Stale explanation|This Friday/);
  assert.equal(cardView(paints.at(-1)).quote, "");
  const old = paints.length;
  onView(null); // The tab published idle at 3 before rechecking the changed reply.
  const changed = view(4, { value: "2027-02-08" });
  delete changed.state.proposal.evidence_quote;
  onView(changed);
  assert.equal(receiver.act("accept", old), false);
  assert.ok(receiver.act("accept", paints.length));
  const review = view(5, { mode: "review", value: "2027-02-08" });
  delete review.state.proposal.evidence_quote;
  onView(review);
  const card = cardView(paints.at(-1));
  assert.equal(card.quote, "");
  assert.match(card.why, /current reply in Chrome/);
  assert.match(card.what.join(" "), /2027-02-08/);
  assert.equal(receiver.act("accept", old), false);
  assert.ok(receiver.act("accept", paints.length));
  assert.deepEqual(calls.map(([, revision]) => revision), [1, 4, 5]);
  assert.deepEqual(activity, []);
});

test("only the current valid edit approves once, receipt and Activity require Chrome callbacks", async () => {
  const { receiver, paints, calls, activity, onActivity, onView } = await setup();
  onView(view(2));
  assert.equal(receiver.act("accept", 1), true);
  assert.equal(receiver.act("accept", 1), false);
  onView(view(3, { mode: "review", value: "" }));
  assert.equal(receiver.act("accept", 2), false);
  onView(view(4, { mode: "review" }));
  onView(view(3, { mode: "review" }));
  assert.equal(paints.length, 3);
  assert.equal(receiver.act("accept", 2), false);
  for (const action of ["undo", "keepDraft", "confirm_send", "toggleWatching", "toggleDetails"]) {
    assert.equal(receiver.act(action, 3), false);
  }
  assert.equal(receiver.act("accept", 3), true);
  assert.equal(receiver.act("accept", 3), false);
  assert.deepEqual(calls, [["accept", 2, A + "/INV-204"], ["accept", 4, A + "/INV-204"]]);
  onActivity(result);
  assert.deepEqual(activity, []);
  const done = view(5, { mode: "done" });
  done.state.receipt.undo_token = "unsupported";
  onView(done);
  assert.equal(paints.at(-1).receipt.undo_token, undefined);
  assert.equal(receiver.act("undo", 4), false);
  onActivity({ ...result, caseId: "INV-118" });
  onActivity({ ...result, detail: "Unverified" });
  assert.deepEqual(activity, []);
  onActivity(result);
  onActivity(result);
  assert.deepEqual(activity, [result]);
});

test("null retires the review, late replies cannot attach to another case", async () => {
  const { receiver, onView, onActivity, paints, activity, calls } = await setup();
  onView(view(1));
  receiver.act("openDetails", 1);
  onView(view(2, { mode: "review" }));
  receiver.act("accept", 2);
  onView(null);
  onView(view(3, { mode: "done" }));
  onActivity(result);
  onView(view(4, { mode: "review" }));
  assert.equal(paints.at(-1), null);
  onView(view(5, { id: "INV-118" }));
  assert.equal(receiver.act("accept", 2), false);
  assert.equal(receiver.act("waveOff", paints.length), true);
  assert.deepEqual(calls.at(-1), ["waveOff", 5, A + "/INV-118"]);
  onView(view(6, { id: "INV-118", mode: "waved_off" }));
  const muted = { caseId: "INV-118", title: "Waved off", detail: "Simulated · Muted" };
  onActivity(result);
  onActivity(muted);
  onActivity(muted);
  assert.deepEqual(activity, [muted]);
});

test("wrong tab, binding, case, mode, consent or revision cannot replace a live offer", async () => {
  for (const change of [
    v => { v.binding = B + "/INV-204"; }, v => { v.binding = A + "/INV-118"; },
    v => { v.state.proposal.case_id = "unknown"; }, v => { v.revision = -1; },
    v => { v.state.watching = false; }, v => { v.state.simulated = false; },
    v => { v.state.mode = "confirm_send"; }, v => { v.binding = "not-a-session/INV-204"; },
  ]) {
    const { onView, receiver, calls, paints } = await setup();
    onView(view(1));
    const bad = view(2);
    change(bad);
    onView(bad);
    assert.equal(receiver.active, false);
    assert.equal(paints.at(-1), null);
    assert.equal(receiver.act("accept", 1), false);
    assert.deepEqual(calls, [["pause"], ["close"]]);
  }
});

test("rejected forwarding disarms without a save, retry or local fallback action", async () => {
  const { receiver, onView, onActivity, adapter, activity, calls } = await setup();
  adapter.act = () => false;
  onView(view(1));
  assert.equal(receiver.act("accept", 1), false);
  onView(view(2));
  onActivity(result);
  assert.equal(receiver.active, false);
  assert.deepEqual(calls, [["pause"], ["close"]]);
  assert.deepEqual(activity, []);
});

test("stop during startup closes the late adapter and ignores its callbacks", async () => {
  const f = fixture();
  let resolve;
  const ready = new Promise(done => { resolve = done; });
  const receiver = createChromeReceiver({ eligible: () => true, paint: assert.fail,
    load: () => ({ startBridge(hooks) { f.sessions.push(hooks); return ready; } }), onStop() {} });
  const starting = receiver.connect();
  receiver.stop();
  resolve(f.adapter);
  await starting;
  f.sessions[0].onView(view(1));
  assert.equal(receiver.active, false);
  assert.deepEqual(f.calls, [["close"]]);
});
