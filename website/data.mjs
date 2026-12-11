// Synthetic practice cases for the website tutorial.
// Mirrors the two public-practice invoices used by demo-site/ (#36) and the shared desktop mock
// (spikes/pip/agent/cases.json + desktop/mock-backend.mjs). test/data.test.mjs keeps them in sync.

export const DESK_DATE = "2026-12-07";

export const CASES = Object.freeze([
  Object.freeze({
    id: "INV-204",
    name: "Fern Workshop",
    reply: "Thanks for checking. We will pay this Friday, 11 December.",
    kind: "followup",
    proposal: Object.freeze({
      actionType: "schedule_followup",
      pillText: "Follow up INV-204?",
      what: "Schedule follow-up: Mon 14 Dec (2026-12-14)",
      why: "Reply names a payment date -> follow up next workday",
      source: "From 2 past runs · saves ~1 min",
      field: Object.freeze({ id: "followup-date", label: "Follow-up date", value: "2026-12-14" }),
      requiresSendConfirmation: false,
    }),
  }),
  Object.freeze({
    id: "INV-118",
    name: "Alder Studio",
    reply: "We are looking into this and expect to pay soon.",
    kind: "draft",
    proposal: Object.freeze({
      actionType: "draft_reminder",
      pillText: "Draft reminder INV-118?",
      what: "Prepare polite reminder draft for Alder Studio",
      why: "Reply has no firm date -> draft reminder (confirm before sending)",
      source: "From 2 past runs · draft first, confirm to send",
      field: Object.freeze({
        id: "reminder-draft",
        label: "Reminder draft",
        value: "Hi Alder Studio,\n\nThanks for the update on INV-118. Could you share the exact date you expect payment to go through so we can note it on our end?\n\nBest regards,",
      }),
      requiresSendConfirmation: true,
    }),
  }),
]);

export const caseById = (id) => CASES.find((c) => c.id === id) || null;
