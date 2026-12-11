import { test } from "node:test";
import assert from "node:assert/strict";
import { allowed, serve } from "../service.mjs";
import { connectBackend } from "../backend.mjs";
import { assets } from "../assets.mjs";
import { createDesk, createFakeClock } from "../../browser/testing/fake-dom.mjs";
import { createPipClient } from "../../browser/api-client.js";
import { mountPipBrowser } from "../../browser/pip-browser.js";
import { pillView } from "../../desktop/pill-state.mjs";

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

for (const replay of [false, true]) {
  const name = replay ? "offline replay" : "Python API";
  for (const draft of [false, true]) {
    test(name + (draft ? " · draft only" : " · edit, approve and Undo"), { timeout: 35000 }, async t => {
      const backend = await connectBackend(replay);
      const api = await serve(backend);
      t.after(() => api.close());
      const requests = [];
      const desk = createDesk(draft ? {caseId:"INV-118", name:"Alder Studio", reply:"We expect to pay soon."} : {});
      const clock = createFakeClock();
      const client = createPipClient({
        baseUrl:api.origin, mockMode:false,
        fetchImpl(url, options) {
          requests.push(new URL(url).pathname);
          return fetch(url, { ...options, headers: {
            ...options.headers, origin:api.origin, "X-Pip-Session":api.keys.desk,
          } });
        },
      });
      const ctl = mountPipBrowser({
        ui:false, cssHref:false, doc:desk.doc, win:{}, ...clock,
        client: {
          ...client,
          postNotice: event => client.postNotice({...event, surface:"desktop"}),
          postExecute: (body, opts) => client.postExecute({...body, executor_mode:"mock"}, opts),
        },
      });
      t.after(() => ctl.destroy());
      desk.read.fire("click");
      await clock.advance(700);
      assert.equal(requests.length, 0);
      ctl.setWatching(true);
      const offer = new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error("No offer")), 5000);
        const unsub = ctl.subscribe(state => {
          if (state.mode === "offer") { clearTimeout(timer); unsub(); resolve(); }
        });
      });
      desk.read.fire("click");
      await clock.advance(700);
      await offer;
      ctl.openDetails();
      const field = draft ? desk.body : desk.date;
      field.value = draft ? "Synthetic reminder" : "2026-12-17";
      field.fire("input");
      await Promise.all([ctl.accept(), ctl.accept()]);
      if (draft) {
        assert.equal(ctl.getMode(), "confirm_send");
        await ctl.confirmSend(false);
      } else {
        assert.match(ctl.getState().receipt.receipt_text, /2026-12-17/);
      }
      assert.equal(ctl.getMode(), "done");
      assert.equal(pillView(ctl.getState()).badge, "Simulated");
      await ctl.undo();
      assert.equal(ctl.getMode(), "undone");
      assert.equal(field.value, "");
      assert.deepEqual(requests, ["/api/v1/notice","/api/v1/execute",
        ...(draft ? ["/api/v1/confirm-send"] : []),"/api/v1/undo"]);
    });
  }
}

test("the practice shell serves the live Pip engine and mounts it from the shared module", () => {
  const files = assets("Offline replay");
  assert.ok(files.get("/desktop/pip-live.mjs") && files.get("/desktop/pip-ui.mjs") && files.get("/desktop/pip.css"));
  const desk = files.get("/desk.html");
  assert.match(desk, /href="\/desktop\/pip\.css"/);
  assert.equal((desk.match(/data-pip="mini"/g) || []).length, 2);
  assert.match(files.get("/desktop-shell/shell.mjs"), /import \{ mountLivePip \} from "\/desktop\/pip-live\.mjs"/);
  assert.match(files.get("/desktop-shell/shell.mjs"), /pipSet\(preferences\.motion\)/);
  assert.doesNotMatch(desk, /class="pip-(pill|watch)/);
});
