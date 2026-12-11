import test from "node:test";
import assert from "node:assert/strict";
import { buildNoticeEvent, shouldSendNotice } from "./notice.js";

test("stays silent when watching is OFF or user is typing", () => {
  assert.deepEqual(
    shouldSendNotice({
      watching: false,
      replyVisible: true,
      idleMs: 900,
      userTyping: false,
      caseId: "INV-204",
    }),
    { allow: false, reason: "watching_off" }
  );

  assert.deepEqual(
    shouldSendNotice({
      watching: true,
      replyVisible: true,
      idleMs: 900,
      userTyping: true,
      caseId: "INV-204",
    }),
    { allow: false, reason: "user_typing" }
  );
});

test("suppresses waved-off cases and fires once idle >= 600ms", () => {
  assert.deepEqual(
    shouldSendNotice({
      watching: true,
      replyVisible: true,
      idleMs: 800,
      userTyping: false,
      caseId: "INV-118",
      wavedOffCases: ["INV-118"],
    }),
    { allow: false, reason: "case_waved_off" }
  );

  assert.deepEqual(
    shouldSendNotice({
      watching: true,
      replyVisible: true,
      idleMs: 650,
      userTyping: false,
      caseId: "INV-204",
      wavedOffCases: ["INV-118"],
    }),
    { allow: true, reason: null }
  );

  const evt = buildNoticeEvent({
    sessionId: "sess-1",
    caseId: "INV-204",
    caseTitle: "Fern Workshop",
    visibleText: "We will pay Friday.",
    replyVisible: true,
    idleMs: 650,
    userTyping: false,
  });
  assert.equal(evt.surface, "browser");
  assert.equal(evt.workflow_hint, "invoice-follow-up");
});
