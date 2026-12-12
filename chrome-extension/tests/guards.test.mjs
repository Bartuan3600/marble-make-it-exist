import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { buildNoticeEvent } from "../../browser/notice.js";
import { mockNotice } from "../../browser/api-client.js";
import { DESK_PATH, FIXTURES, MAX_REPLY, supported } from "../src/config.js";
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

const words = "Our finance team will pay on 16 December.";
const custom = { ...event, visible_text: words };
const submitted = { caseId: event.case_id, text: words };
const answer = { ...mockNotice(event), kind: "offer", evidence_quote: words,
  ghost_fields: [{ field_id: "followup-date", label: "Follow-up date", value: "2026-12-17" }] };

test("custom notices require the exact bounded editor submission for the approved case", () => {
  assert.ok(validNotice(custom, submitted));
  assert.equal(validNotice(custom), false);
  assert.equal(validNotice(custom, { ...submitted, caseId: "INV-118" }), false);
  assert.equal(validNotice(custom, { ...submitted, text: words + "!" }), false);
  assert.equal(validNotice({ ...custom, user_note: "extra" }, submitted), false);
  for (const text of [" ", "x".repeat(MAX_REPLY + 1)]) {
    assert.equal(validNotice({ ...custom, visible_text: text }, { ...submitted, text }), false);
  }
});

test("only a current offer with evidence from the submitted text can reach review", async () => {
  const check = (patch, e = custom) => recall(e, async url => json(url.endsWith("health")
    ? health : { ...answer, ...patch }), origin, () => true, submitted);
  assert.equal((await check({})).proposal.ghost_fields[0].value, "2026-12-17");
  for (const patch of [{ kind: "repeat_offer" }, { kind: "question" }, { kind: "held_back" },
    { kind: undefined }, { evidence_quote: FIXTURES[1].reply }, { case_id: "INV-118" }]) {
    assert.equal(await check(patch), null);
  }
  let live = true;
  assert.equal(await recall(custom, async url => {
    if (url.endsWith("health")) return json(health);
    live = false;
    return json(answer);
  }, origin, () => live, submitted), null);
});

test("quoted history cannot supply or veto evidence in the latest reply", async () => {
  const check = text => recall({ ...custom, visible_text: text }, async url => json(url.endsWith("health")
    ? health : answer), origin, () => true, { ...submitted, text });
  for (const header of ["> ", "On Monday, Accounts wrote:\n", "-----Original Message-----\n"]) {
    assert.equal((await check(words + "\n" + header + "We paid INV-118 yesterday."))?.proposal, answer);
    assert.equal(await check("No update.\n" + header + words), null);
  }
  assert.equal(await check(words + "\n> First reply\nAnother unquoted line."), null);
});

test("a completion, copy request or conflicting date vetoes even a plausible API offer", async () => {
  for (const [text, quote = text] of [
    ["We completed the transfer today."], ["Payment is complete today."],
    ["The transfer went through today."], ["The payment cleared on Tuesday."],
    ["Our payment was completed today. Please check your records.", "Our payment was completed today."],
    ["Please send the invoice once more before we pay on 18 December.", "we pay on 18 December."],
    ["The transfer has been completed. " + words, words],
    ["Please email us the invoice again. " + words, words],
    ["Please send another copy of the invoice. " + words, words],
    ["We will not pay on 18 December."],
    ["We have not yet paid it. We will not pay on 18 December.", "We will not pay on 18 December."],
    ["We will pay on Friday and 16 December."],
    ["We have not yet paid the invoice. We might pay on 16 December.", "We might pay on 16 December."],
  ]) {
    const result = await recall({ ...custom, visible_text: text }, async url => json(url.endsWith("health")
      ? health : { ...answer, evidence_quote: quote }), origin, () => true, { ...submitted, text });
    assert.equal(result, null, text);
  }
});

test("unpaid status or unrelated completed work leaves a definite payment promise intact", async () => {
  for (const prefix of ["We have not yet paid it.", "We haven’t paid the invoice yet.",
    "We have not paid the invoice yet.", "The audit was completed."]) {
    const text = prefix + " " + words;
    const result = await recall({ ...custom, visible_text: text }, async url => json(url.endsWith("health")
      ? health : answer), origin, () => true, { ...submitted, text });
    assert.equal(result.proposal, answer);
  }
});

test("unavailable or unsafe API cannot substitute a canned action for typed text", async () => {
  for (const response of [{}, { ...health, mock_mode: false }, { ...health, langfuse_enabled: true }]) {
    const calls = [];
    const result = await recall(custom, async url => { calls.push(url); return json(response); }, origin,
      () => true, submitted);
    assert.deepEqual(calls, [origin + "/api/v1/health"]);
    assert.deepEqual(result, { unavailable: true });
  }
  for (const text of [words, FIXTURES[1].reply]) {
    const result = await recall({ ...custom, visible_text: text }, async () => { throw Error("offline"); },
      origin, () => true, { ...submitted, text });
    assert.deepEqual(result, { unavailable: true });
  }
});
