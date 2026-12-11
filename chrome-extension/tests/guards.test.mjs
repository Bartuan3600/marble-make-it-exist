import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { buildNoticeEvent } from "../../browser/notice.js";
import { mockNotice } from "../../browser/api-client.js";
import { DESK_PATH, FIXTURES, supported } from "../src/config.js";
import { recall, validNotice } from "../src/notice.js";

const origin = "http://127.0.0.1:43171";
const event = buildNoticeEvent({
  sessionId: "extension-test", caseId: FIXTURES[1].id, caseTitle: FIXTURES[1].name,
  visibleText: FIXTURES[1].reply, replyVisible: true, idleMs: 650
});
const health = { status: "ok", mock_mode: true, langfuse_enabled: false };
const json = value => ({ ok: true, json: async () => value });

test("only temporary activeTab and scripting permissions, no auto-injection", () => {
  const manifest = JSON.parse(readFileSync(new URL("../manifest.json", import.meta.url)));
  assert.equal(manifest.manifest_version, 3);
  assert.deepEqual(manifest.permissions, ["activeTab", "scripting"]);
  for (const key of ["host_permissions", "optional_host_permissions", "content_scripts", "web_accessible_resources",
    "externally_connectable", "optional_permissions"]) assert.equal(manifest[key], undefined);
});

test("only exact configured loopback page qualifies", () => {
  const url = "http://127.0.0.1:43170" + DESK_PATH;
  assert.ok(supported(url, url));
  for (const other of [null, "", url + "?next=1", url + "#x", url + "/", "file://" + DESK_PATH,
    "https://pip-desk.pages.dev/", "https://pip-desk.pages.dev" + DESK_PATH,
    url.replace("43170", "3000"), url.replace("127.0.0.1", "localhost"), url.replace("127.0.0.1", "127.0.0.1.example")]) {
    assert.equal(supported(other, url), false);
  }
});

test("reject non-fixture data, extra fields, private content and premature notices before network", async () => {
  assert.ok(validNotice(event));
  let calls = 0;
  for (const mutation of [{ case_id: "INV-1" }, { visible_text: "Unrelated" }, { case_title: "Other" },
    { reply_visible: false }, { idle_ms: 599 }, { user_typing: true }, { surface: "desktop" },
    { screenshot_b64: "no" }, { draft: "test" }, { waved_off_cases: ["INV-204"] },
    { waved_off_cases: undefined }, { waved_off_cases: ["unknown"] }]) {
    assert.equal(await recall({ ...event, ...mutation }, () => { calls++; }, origin), null);
  }
  assert.equal(calls, 0);
});

test("healthy demo API is used only for notice, no credentials or redirects", async () => {
  const requests = [];
  const result = await recall(event, async (url, opts) => {
    requests.push({ url, opts });
    return json(url.endsWith("health") ? health : mockNotice(event));
  }, origin);
  assert.equal(result.source, "Local mock API");
  assert.deepEqual(requests.map(r => r.url), [origin + "/api/v1/health", origin + "/api/v1/notice"]);
  assert.deepEqual(JSON.parse(requests[1].opts.body), event);
  for (const { opts } of requests) {
    assert.equal(opts.redirect, "error");
    assert.equal(opts.credentials, "omit");
    assert.equal(opts.referrerPolicy, "no-referrer");
    assert.ok(opts.signal instanceof AbortSignal);
  }
});

test("non-mock or telemetry-enabled API receives no case information", async () => {
  for (const response of [{}, { ...health, mock_mode: false }, { ...health, langfuse_enabled: true }]) {
    const calls = [];
    const result = await recall(event, async url => { calls.push(url); return json(response); }, origin);
    assert.deepEqual(calls, [origin + "/api/v1/health"]);
    assert.equal(result.source, "Local fallback");
    assert.deepEqual(result.proposal, mockNotice(event));
  }
});

test("network failure uses the labelled shared fallback", async () => {
  const result = await recall(event, async () => { throw new Error("offline"); }, origin);
  assert.equal(result.source, "Offline mock");
  assert.deepEqual(result.proposal, mockNotice(event));
});

test("switching or disabling during health check cancels the notice before POST", async () => {
  const calls = [];
  const result = await recall(event, async url => { calls.push(url); return json(health); }, origin, () => false);
  assert.equal(result, null);
  assert.deepEqual(calls, [origin + "/api/v1/health"]);
});

test("malformed, wrong-case, mismatched evidence or stay-silent responses never become offers", async () => {
  for (const patch of [{ decision: "stay_silent" }, { case_id: "INV-118" }, { evidence_quote: "unseen" },
    { decision: "ask_mid_run" }, { workflow_id: "purchase-routing" }, { ghost_fields: [123] }]) {
    assert.equal(await recall(event, async url => json(url.endsWith("health") ? health :
      { ...mockNotice(event), ...patch }), origin), null);
  }
});
