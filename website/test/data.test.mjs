import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { CASES } from "../data.mjs";
import { createMockBackend } from "../../desktop/mock-backend.mjs";
import { buildNoticeEvent, MIN_IDLE_MS } from "../../browser/notice.js";

const fixtures = JSON.parse(readFileSync(new URL("../../spikes/pip/agent/cases.json", import.meta.url), "utf8"));
const reference = readFileSync(new URL("../../docs/marble-reference/upstream/app/index.html", import.meta.url), "utf8");

test("tutorial cases match the shared synthetic fixtures and practice desk", () => {
  assert.deepEqual(CASES.map((c) => c.id), ["INV-204", "INV-118"]);
  for (const c of CASES) {
    const f = fixtures.find((x) => x.id === c.id);
    assert.equal(c.name, f.name);
    assert.equal(c.reply, f.reply);
    for (const text of [c.id, c.name, c.reply]) assert(reference.includes(text), text + " in practice desk");
  }
});

test("tutorial proposals match what the shared desktop mock offers", () => {
  const mock = createMockBackend();
  for (const c of CASES) {
    const p = mock.handle("/api/v1/notice", buildNoticeEvent({
      sessionId: "website-test", caseId: c.id, caseTitle: c.name, visibleText: c.reply,
      idleMs: MIN_IDLE_MS, replyVisible: true, userTyping: false,
    }));
    assert.equal(p.decision, "offer");
    assert.equal(p.action_type, c.proposal.actionType);
    assert.equal(p.what, c.proposal.what);
    assert.equal(p.why, c.proposal.why);
    assert.equal(p.source_summary, c.proposal.source);
    assert.equal(p.evidence_quote, c.reply);
    assert.equal(p.requires_send_confirmation, c.proposal.requiresSendConfirmation);
    assert.deepEqual(p.ghost_fields[0], { field_id: c.proposal.field.id, label: c.proposal.field.label, value: c.proposal.field.value });
  }
});
