import assert from "node:assert/strict";
import { test } from "node:test";
import { A, B, fixture, view, result } from "./chrome-fixtures.mjs";
import { desktop } from "./chrome-main-fixture.mjs";

test("main IPC switches a single isolated overlay, rejects stale senders and routes Activity once", async t => {
  const f = fixture();
  const d = await desktop(t, f.load);
  assert.equal(d.windows.length, 2);
  assert.equal(d.overlay.options.focusable, false);
  for (const w of d.windows) {
    const prefs = w.options.webPreferences;
    assert.ok(prefs.contextIsolation && prefs.sandbox && !prefs.nodeIntegration);
  }
  assert.equal(f.sessions.length, 0);
  d.focus(true);
  d.paint(55);
  d.present();
  assert.ok(d.overlay.isVisible());
  const deskPaint = d.latest().revision;
  d.act("toggleWatching");
  assert.deepEqual(d.desk.messages.pop(), ["pip:action", "toggleWatching", 55]);
  d.focus(false);
  assert.ok(!d.overlay.isVisible());
  await d.connect();
  const { onView, onActivity } = f.sessions[0];
  onView(view(1));
  assert.deepEqual(d.desk.messages.at(-1), ["pip:action", "off"]);
  const old = d.latest().revision;
  assert.ok(old > deskPaint && d.latest().chrome);
  d.present();
  onView(null);
  assert.ok(!d.overlay.isVisible());
  onView(view(1, { session: B }));
  const fresh = d.latest().revision;
  assert.ok(fresh > old);
  assert.ok(!JSON.stringify(d.overlay.messages).includes(B));
  d.paint(56); // desk Watch-off response must not overwrite Chrome
  assert.equal(d.latest().revision, fresh);
  d.overlay.send("painted", old);
  d.act("accept");
  assert.equal(d.overlay.isVisible(), false);
  d.present();
  assert.ok(d.overlay.isVisible() && d.overlay.top);
  d.desk.send("action", "accept", fresh);
  d.ipcMain.emit("pip:action", { sender: d.overlay.webContents, senderFrame: {} }, "accept", fresh);
  d.act("accept", deskPaint);
  d.act("accept", old);
  assert.deepEqual(f.calls, []);
  d.act("accept");
  onView(view(2, { session: B, mode: "review" }));
  d.present();
  const review = d.latest().revision;
  d.act("accept");
  d.act("accept");
  assert.deepEqual(f.calls, [["accept", 1, B + "/INV-204"], ["accept", 2, B + "/INV-204"]]);
  onView(view(3, { session: B, mode: "done" }));
  onActivity(result);
  onActivity(result);
  assert.deepEqual(d.desk.messages, [["pip:action", "off"], ["pip:action", "off"],
    ["pip:action", "off"], ["pip:chrome-activity", result]]);
  d.focus(true);
  assert.deepEqual(f.calls.slice(-2), [["pause"], ["close"]]);
  assert.ok(!d.item.checked && !d.overlay.isVisible());
  d.paint(57);
  d.present();
  d.act("accept", review);
  d.act("toggleWatching");
  assert.deepEqual(d.desk.messages.slice(-2), [["pip:action", "off"], ["pip:action", "toggleWatching", 57]]);
});

for (const event of ["hide", "minimize", "second-instance", "before-quit"]) {
  test(event + " disarms, closes and rejects delayed Chrome input", async t => {
    const f = fixture();
    const d = await desktop(t, f.load);
    await d.connect();
    const { onView } = f.sessions[0];
    onView(view(1, { session: A }));
    d.present();
    const stale = d.latest().revision;
    if (event === "hide") d.desk.send("window", "hide");
    else if (event === "minimize") d.desk.emit(event);
    else d.app.emit(event);
    d.app.emit("second-instance");
    d.desk.emit("restore");
    onView(view(2));
    d.act("accept", stale);
    assert.deepEqual(f.calls, [["pause"], ["close"]]);
    assert.equal(d.item.checked, false);
    assert.equal(f.sessions.length, 1);
    assert.ok(!d.overlay.isVisible());
    if (event !== "before-quit") assert.ok(!d.latest().chrome);
  });
}

test("Linux source opt-in arms once and accepts hit regions only from the overlay", async t => {
  const f = fixture();
  const d = await desktop(t, f.load, { platform: "linux", args: ["--connect-chrome-practice"] });
  assert.equal(f.sessions.length, 1);
  assert.ok(d.item.checked && !d.overlay.isVisible());
  f.sessions[0].onView(view(1));
  const button = { x: 25, y: 80, width: 140, height: 36 };
  d.desk.send("layout", [button]);
  assert.equal(d.overlay.rects, undefined);
  d.overlay.send("layout", [null, { ...button, x: -1 }, { ...button, width: 10000 }, button]);
  d.present();
  assert.deepEqual(d.overlay.rects, [button]);
  assert.equal(d.overlay.ignoring, false);
  d.act("accept");
  assert.deepEqual(f.calls, [["accept", 1, A + "/INV-204"]]);
  d.overlay.send("layout", []);
  assert.ok(d.overlay.ignoring);
  d.app.emit("second-instance");
  assert.equal(f.sessions.length, 1);
  assert.ok(!d.item.checked);
});

test("unavailable adapter and portable mode preserve standalone routing", async t => {
  for (const packaged of [true, false]) {
    const d = await desktop(t, () => { throw Error("No adapter"); }, { packaged, args: ["--connect-chrome-practice"] });
    if (packaged) assert.equal(d.item, undefined);
    else { await d.connect(); assert.equal(d.item.checked, false); }
    d.focus(true);
    d.paint(5);
    d.present();
    d.act("toggleWatching");
    assert.deepEqual(d.desk.messages, [["pip:action", "toggleWatching", 5]]);
  }
});
