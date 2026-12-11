import { test } from "node:test";
import assert from "node:assert/strict";
import { allowed, serve } from "../service.mjs";
import { connectBackend } from "../backend.mjs";
import { assets } from "../assets.mjs";

test("the pinned desk has one adapter, no browser mount and no autoloaded case pack", () => {
  const files = assets("Offline replay");
  const desk = files.get("/desk.html");
  assert.doesNotMatch(desk, /mountPipBrowser|<script>|https?:\/\/(?!www.w3.org)/);
  assert.match(desk, /<input disabled type="file"/);
  assert.equal((desk.match(/desktop-shell\/desk.mjs/g) || []).length, 1);
  assert.match(files.get("/desktop-shell/overlay.mjs"), /mountPip\(/);
});

test("reject sends, captures, non-invoice execution, live mode, missing body and arbitrary routes", () => {
  const notice = { case_id: "INV-204", workflow_hint: "invoice-follow-up",
    surface: "desktop", session_id: "test", idle_ms: 650, user_typing: false };
  assert.ok(allowed("/api/v1/notice", notice));
  for (const bad of [{case_id:"INV-101"}, {surface:"browser"}, {screenshot_b64:"data"}]) {
    assert.equal(allowed("/api/v1/notice", { ...notice, ...bad }), false);
  }
  const execute = { case_id:"INV-204", proposal_id:"abc", workflow_id:"invoice-follow-up",
    action_type:"schedule_followup", executor_mode:"mock" };
  assert.ok(allowed("/api/v1/execute", execute));
  for (const bad of [{action_type:"send"}, {workflow_id:"purchase-routing"}, {executor_mode:"cua"}]) {
    assert.equal(allowed("/api/v1/execute", { ...execute, ...bad }), false);
  }
  assert.equal(allowed("/api/v1/confirm-send", {run_id:"r",confirmed:true}), false);
  assert.ok(allowed("/api/v1/confirm-send", {run_id:"r",confirmed:false}));
  assert.equal(allowed("/api/v1/notice", null), false);
  assert.equal(allowed("/anything", {}), false);
});

test("loopback accepts only app sessions, the exact page and authenticated desk-only POSTs", async t => {
  const api = await serve(await connectBackend(true));
  t.after(() => api.close());
  const get = (url, key) => fetch(api.origin + url, { headers: key ? {"X-Pip-Session":key} : {} });
  assert.equal((await get("/desk.html")).status, 403);
  const local = await get("/desk.html", api.keys.desk);
  assert.equal(local.status, 200);
  assert.match(local.headers.get("content-security-policy"), /script-src 'self';/);
  for (const url of ["/overlay.html", "/.git/config", "/.env", "/desk.html?debug=true", "/desktop-shell/main.cjs"]) {
    assert.equal((await get(url, api.keys.desk)).status, 403);
  }
  const post = (key, origin, confirmed) => fetch(api.origin + "/api/v1/confirm-send", {
    method: "POST", headers: { "Content-Type":"application/json", "X-Pip-Session":key, origin },
    body: JSON.stringify({ run_id:"r", confirmed }),
  });
  assert.equal((await post(api.keys.overlay, api.origin, false)).status, 403);
  assert.equal((await post(api.keys.desk, "null", false)).status, 403);
  assert.equal((await post(api.keys.desk, api.origin, true)).status, 400);
});
