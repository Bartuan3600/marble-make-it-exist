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
      what: "Schedule follow-up: Mon 14 Dec",
      why: "Reply names a payment date (Fri 11 Dec) → follow up next workday",
      source: "From 2 past runs",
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
      what: "Reminder draft to Alder Studio",
      why: "Reply gives no firm payment date → reminder draft",
      source: "From 2 past runs · Draft only, not sent",
      field: Object.freeze({
        id: "reminder-draft",
        label: "Reminder draft",
        value: "Hi Alder Studio,\n\nThanks for your reply about INV-118. Could you let us know the exact date the payment will be made, so we can note it on our side?\n\nBest regards",
      }),
      requiresSendConfirmation: true,
    }),
  }),
]);

export const caseById = (id) => CASES.find((c) => c.id === id) || null;
