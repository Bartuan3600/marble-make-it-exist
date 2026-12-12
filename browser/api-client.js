/**
 * Pip API client for browser-only mode (contracts/openapi.yaml).
 *   POST /api/v1/notice  -> Proposal
 *   POST /api/v1/execute -> ExecutionReceipt
 *
 * MOCK_MODE (default true): if notice fails, times out or returns an invalid Proposal,
 * we fall back to a deterministic, clearly labelled local mock
 * (source: "mock-fallback") so the demo and the tests always work offline.
 * With mockMode:false a failure degrades to stay_silent / a "failed" receipt instead.
 *
 * Actions (execute / confirm-send / undo) follow the source of the proposal they act on:
 *   - proposal came from the local mock  -> the action is simulated locally (labelled, never hits the network)
 *   - proposal came from the backend     -> the action is POSTed with a long timeout (slow live runs may
 *     finish). Any failure after submitting it (timeout, HTTP error, bad JSON) is reported as "failed" with
 *     an "outcome unknown" text. It is NEVER replayed locally and never reported as a made-up success.
 */
// No imports on purpose: chrome-extension, desktop-shell and backend/api/server.py ship fixed file lists.
// The generated block holds the reply rules (backend/recall/routines/*.json); node desktop/gen-routines.mjs refreshes it.
// ==== BEGIN GENERATED offline rules (node desktop/gen-routines.mjs; do not edit by hand) ====
// Source: desktop/offline-rules.mjs + backend/recall/routines/*.json. The reply rules live in the cards, not here.
const OfflineRules = (() => {
const GENERATED = {"cards":[{"schema_version":1,"id":"invoice-follow-up","version":2,"status":"active","trust":"ask_first","confirmed_by_user":true,"learned_from":["demo-01","demo-02"],"title":"Invoice follow-up","question":"What does the customer's latest reply mean for this overdue invoice?","ask_model":true,"where":{"surfaces":["browser","desktop"],"workflow_hint":"invoice-follow-up","case_id_pattern":"\\bINV-\\d+\\b","signals":{"apps":["Marble Invoice Desk","Invoice Desk"],"windows":["Overdue invoices"],"urls":["invoice"],"text":["invoice","overdue","payment","pay","remittance"]},"min_score":3},"facts":[{"name":"payment_date","type":"date","description":"The day linked to the payment promise in the latest reply. Code resolves the calendar date."}],"options":[{"id":"already_paid","label":"Already paid","when":"The customer says the invoice is already paid or the payment was already sent.","precedence":40,"origin":"added by team v1 (issue #25; PAID_RE from Mert's spike)","cues":{"any":["already paid","we paid","we've paid","we have paid","have paid","has been paid","have been paid","was paid","is paid","re:(?<!be )\\bpaid (?:this|it|that|the invoice|in full)\\b","payment was sent","payment has been sent","payment was made","payment has been made","payment went out","sent the payment","already sent the payment","already transferred","transferred the money","settled this","settled it","already settled","payment cleared","payment has cleared","payment went through","payment has gone through","money left our account","funds left our account","payment has been received","received our payment","received the payment","got our payment"],"never_if":["not paid","haven't paid","have not paid","hasn't been paid","has not been paid","not yet paid","not been paid","haven't yet paid","have not yet paid","didn't pay","did not pay"]},"quote_from":"cue","action":{"type":"none","silent_reason":"payment_already_made"},"why":"says already paid"},{"id":"asks_for_copy","label":"Asks for the invoice","when":"The customer asks for something instead of promising payment: a copy, a resend, which invoice, or says the amount is wrong.","precedence":30,"origin":"added by team v1 (issue #25; REQUEST_RE from Mert's spike)","cues":{"any":["resend","re-send","send it again","send the invoice again","send it over again","send us a copy","send me a copy","send a copy","a new copy","copy of the invoice","copy of invoice","copy of it","forward the invoice","can't find","cannot find","can not find","couldn't find","could not find","never received","didn't receive","did not receive","which invoice","wrong amount","wrong invoice","invoice again","email it again","email the invoice","another copy","send another","copy of this invoice"]},"quote_from":"cue","action":{"type":"none","silent_reason":"not_a_payment_reply"},"why":"asks for the invoice, no payment promise"},{"id":"promises_date","label":"Schedule follow-up","when":"The customer commits to paying on a concrete day; follow up on the next workday after it.","precedence":20,"learned_from":["demo-02"],"safe_when_unsure":true,"quote_must_have_cue":true,"cues":{"facts":[{"fact":"payment_date","is":"present"}],"any":["re:\\b(?:we|i|will|'ll)\\s+(?:also\\s+)?(?:pay|settle|wire|remit|transfer|clear the balance)\\b","re:\\b(?:send(?:ing)?(?: you)?|release|make|releasing|scheduled)\\s+(?:(?:the|our|your|invoice)\\s+)?(?:payment|transfer|funds|money|cheque|check)\\b","re:\\b(?:payment|transfer|funds)(?: to you)?\\s+(?:(?:is|are|has been|have been)\\s+)?(?:booked|scheduled|confirmed|released|going out|go(?:es)? out|will (?:go|reach|arrive|be sent|be made))\\b","re:\\b(?:we(?:'re| are)|i(?:'m| am)) paying\\b","re:\\b(?:payment|transfer|money|balance|funds|instalment)\\b(?: to you)? (?:will (?:be (?:paid|transferred|settled|cleared)|reach|arrive)|leaves|goes out|is going out)\\b","re:\\b(?:scheduled|booked|set up|confirm|confirmed) (?:the |our |a )?(?:bank )?(?:payment|transfer|wire)\\b","will be paid","expect it"],"never_if":["we paid","already paid","has been paid","was paid","have paid","payment cleared","payment went through","received our payment","re:(?:\\bnot|n't)\\b(?!\\s+(?:yet\\s+)?paid\\b)","no payment","no transfer","no longer","never","cannot","refuse","dispute","disputed","disputing","on hold","cancel","cancelled","canceled","void","voided","postponed","pending","subject to","provided","re:(?<!even )\\bif\\b","unless","re:\\bcall(?:ed|ing)? (?:it |that |this |the (?:payment|transfer) )?off\\b","re:\\b(?:will|would|must|'ll) (?:have to )?wait\\b","after next","maybe","might","perhaps","hopefully","try to","whether","waiting for","hoping","hope to","re:(?<!no )(?<!without )\\bdoubt\\b","unlikely","no way","is wrong","was going to","withdrawn","retracted","take that back","on condition","re:\\b(?:payment|transfer|wire)\\s+(?:details|instructions|terms|reference|information|plan|review|meeting|proposal|request)\\b","re:\\b(?:pay|wire|transfer|remit)\\s+(?:us|me)\\b|\\b(?:pay|payment|wire|transfer|funds|money|remit)\\b[^.!?\\n]{0,60}\\b(?:to us|to me|into our account)\\b","re:\\b(?:other|different|another|separate)\\s+(?:order|invoice|account|bill)\\b","re:\\b(?:invoice|bill|balance)\\b[^.!?\\n]{0,60}\\b(?:is|remains) (?:still with|(?:still )?under review|awaiting)\\b","re:\\b(?:when|whether|before|(?:which|what) (?:day|date)) (?:we|i)(?:'ll| (?:can|will|decide))\\b","re:\\b(?:request|seek|await|need|require)(?:s|ing)? (?:authori[sz]ation|approval)\\b|\\byet to (?:confirm|approve|authori[sz]e)\\b","re:\\b(?:ignore|disregard|scratch) (?:that|this|my|our)\\b","?"]},"quote_from":"payment_date","action":{"type":"schedule_followup","date":{"next_workday_after":"payment_date"}},"pill":"Follow up {followup_date_label}","what":"Schedule follow-up: {followup_date_label}","why":"Reply names a payment date ({payment_date_label}) → follow up next workday","ask":"Maybe follow up {followup_date_label}","alternatives":["Prepare reminder draft"]},{"id":"vague_timing","label":"Reminder: timing, no date","when":"The reply gives timing but no exact day (next week, next month, after a meeting, once something happens).","precedence":15,"origin":"added by team v1 (vague_timing from Mert's spike, which always asked here)","always_ask":true,"safe_when_unsure":true,"cues":{"facts":[{"fact":"payment_date","is":"missing"}],"any":["next week","next month","end of the month","end of this month","end of month","after","once","in a few days","in a couple of weeks","later this month","early next"],"never_if":["we paid","already paid","has been paid","was paid","payment cleared","payment went through","received our payment"]},"quote_from":"cue","action":{"type":"draft_reminder","template":"Hi {case_title},\n\nThanks for your reply about {case_id}. Could you tell us the exact date the payment will be made, so we can note it on our side?\n\nBest regards"},"pill":"Draft reminder {case_id}","what":"Reminder draft to {case_title}","why":"Reply gives timing but no exact day → ask for a date","ask":"No exact day. Draft reminder?","alternatives":["Schedule follow-up"]},{"id":"no_timing","label":"Prepare reminder draft","when":"The reply promises payment with no date or timing at all; prepare a reminder draft asking for a date.","precedence":10,"learned_from":["demo-01"],"safe_when_unsure":true,"cues":{"facts":[{"fact":"payment_date","is":"missing"}],"any":["soon","shortly","asap","as soon as possible","as soon as we can","looking into","look into","working on it","in due course","expect to pay"],"never_if":["we paid","already paid","has been paid","was paid","payment cleared","payment went through","received our payment"]},"quote_from":"cue","action":{"type":"draft_reminder","template":"Hi {case_title},\n\nThanks for your reply about {case_id}. Could you let us know the exact date the payment will be made, so we can note it on our side?\n\nBest regards"},"pill":"Draft reminder {case_id}","what":"Reminder draft to {case_title}","why":"Reply gives no firm payment date → reminder draft","ask":"No date given. Draft reminder?","alternatives":["Schedule follow-up"]},{"id":"none_of_these","label":"None of these","when":"None of the options above fits the reply.","precedence":0,"catch_all":true,"action":{"type":"none","silent_reason":"no_option_fits"},"why":"no option fits this reply"}],"limits":{"screen_flag":"reply_visible","text_required":true,"hidden_reason":"reply_not_visible","confirm_before_sending":true,"required_facts":[],"missing_facts_reason":"reply_not_visible"},"thresholds":{"offer":0.8,"ask":0.5}},{"schema_version":1,"id":"log-new-orders","version":1,"status":"active","trust":"ask_first","confirmed_by_user":true,"learned_from":[],"title":"Log new orders","question":"What should happen with this order row in the order log?","ask_model":false,"where":{"surfaces":["desktop"],"workflow_hint":"unknown","case_id_pattern":"\\bO-\\d{3,6}\\b","signals":{"apps":["Numbers"],"windows":["Orders","order log"],"text":["order","status","qty","customer"]},"min_score":3},"facts":[{"name":"status","type":"text","description":"The row's status (new, logged, ...)","find":["(?i:status)\\s*[:=]\\s*([A-Za-z]+)"]},{"name":"customer","type":"text","description":"Customer name in the row","find":["(?i:customer)\\s*[:=]\\s*([^|\\n]+?)\\s*(?:\\||\\n|$)"]},{"name":"item","type":"text","description":"Ordered item","find":["(?i:item)\\s*[:=]\\s*([^|\\n]+?)\\s*(?:\\||\\n|$)"]},{"name":"amount","type":"money","description":"Order total in euro","find":["(?i:amount)\\s*[:=]\\s*€?\\s*(\\d[\\d,.]*)"]}],"options":[{"id":"already_logged","label":"Already logged","when":"The row's status is already logged.","precedence":30,"origin":"added by team (synthetic order log)","cues":{"facts":[{"fact":"status","equals":"logged"}]},"quote_from":"status","action":{"type":"none","silent_reason":"already_logged"},"why":"already logged"},{"id":"ask_missing","label":"Ask for missing details","when":"The row is new but a field (customer, item, qty or amount) is empty.","precedence":20,"origin":"added by team (synthetic order log)","always_ask":true,"safe_when_unsure":true,"cues":{"facts":[{"fact":"status","equals":"new"}],"any":["re:(?i:customer|item|qty|amount)\\s*[:=]\\s*(?=\\||\\n|$)"]},"quote_from":"cue","action":{"type":"draft_reminder","template":"Hello,\n\nOrder {case_id} in our order log is missing some details. Could you send them so we can log the order?\n\nThanks"},"pill":"Ask about missing details {case_id}","what":"Draft a note asking for the missing details of {case_id}","why":"A field in the row is empty → ask before logging","ask":"Field missing. Ask about {case_id}","alternatives":["Mark logged"]},{"id":"log_order","label":"Mark logged","when":"The row is new and customer, item and amount are all filled in.","precedence":10,"origin":"added by team (synthetic order log)","cues":{"facts":[{"fact":"status","equals":"new"},{"fact":"customer","is":"present"},{"fact":"item","is":"present"},{"fact":"amount","is":"present"}],"never_if":["re:(?i:customer|item|qty|amount)\\s*[:=]\\s*(?=\\||\\n|$)"]},"quote_from":"status","action":{"type":"route_purchase","queue":"Logged"},"pill":"Mark {case_id} logged","what":"Mark {case_id} → {queue}","why":"Status is new and every field is filled → mark logged","ask":"Mark {case_id} logged","alternatives":["Ask for missing details"]},{"id":"none_of_these","label":"None of these","when":"The row is neither new nor logged, or cannot be read.","precedence":0,"catch_all":true,"action":{"type":"none","silent_reason":"no_option_fits"},"why":"no option fits this row"}],"limits":{"text_required":true,"hidden_reason":"no_readable_text","required_facts":["status"],"missing_facts_reason":"no_option_fits","confirm_before_sending":true},"thresholds":{"offer":0.8,"ask":0.5}},{"schema_version":1,"id":"purchase-routing","version":2,"status":"active","trust":"ask_first","confirmed_by_user":true,"learned_from":["P-101","P-102","P-103","P-104"],"title":"Route a purchase request","question":"Which queue should receive this purchase request draft?","ask_model":false,"where":{"surfaces":["browser","desktop"],"workflow_hint":"purchase-routing","case_id_pattern":"\\bP-\\d+\\b","signals":{"apps":["Marble Purchase Desk","Purchase Desk"],"windows":["Purchase requests"],"urls":["purchase"],"text":["purchase","budget","vendor","supplier","requested"]},"min_score":3},"case_records":{"file":"docs/marble-reference/upstream/app/purchase/cases.json","id_field":"id"},"facts":[{"name":"amount","type":"money","description":"The requested total in euro","find":["€\\s*(\\d[\\d,.]*)\\s*(?:is\\s+)?(?:requested|total|request)","(?:total|amount|requested|requests?)\\s*(?:of|:|is)?\\s*€\\s*(\\d[\\d,.]*)","(\\d[\\d,.]*)\\s*(?:€|eur)\\s*(?:requested|total)"],"case_record_field":"total"},{"name":"budget","type":"money","description":"The remaining budget in euro","find":["budget[^\\d€\\n]{0,25}€?\\s*(\\d[\\d,.]*)"],"case_record_field":"budget"},{"name":"vendor_statuses","type":"status_list","description":"Each vendor shown with its status, e.g. 'Copper Fern: Inactive'","find":["([A-Z][A-Za-z]+(?:\\s[A-Z][A-Za-z]+)*)\\s*(?::|is|-|–|—|\\()\\s*((?i:inactive|active))\\b"],"case_sensitive":true,"strip_words":["Preferred","Vendor","Supplier","Alternate","Alternative"],"case_record_field":"vendors"},{"name":"preferred_vendor","type":"name","description":"The vendor the request names ('requested from ...' or 'Preferred: ...'); else the first vendor listed","find":["requested from\\s+([A-Z][A-Za-z]+(?:\\s[A-Z][A-Za-z]+)*)","(?i:preferred)(?:\\s+(?i:vendor|supplier))?\\s*(?::|is)?\\s*([A-Z][A-Za-z]+(?:\\s[A-Z][A-Za-z]+)*)"],"case_sensitive":true,"strip_words":["Preferred","Vendor","Supplier","Alternate","Alternative"],"first_of":"vendor_statuses","case_record_field":"preferred"},{"name":"preferred_status","type":"status_of","description":"Status of the preferred vendor (active or inactive)","of":"preferred_vendor","in":"vendor_statuses"},{"name":"active_alternative","type":"other_has_status","description":"Is another listed vendor active?","list":"vendor_statuses","except":"preferred_vendor","status":"active"}],"options":[{"id":"over_budget","label":"Budget review","when":"The amount is more than the remaining budget → Budget review.","precedence":20,"learned_from":["P-103"],"cues":{"facts":[{"fact":"amount","above":"budget"}]},"quote_from":"budget","action":{"type":"route_purchase","queue":"Budget review"},"pill":"{queue} for {case_id}","what":"Route {case_id} → {queue}","why":"Past run: \"{past_feedback}\"","ask":"Over budget. {queue} for {case_id}","alternatives":["Purchasing","Vendor review"]},{"id":"inactive_needs_review","label":"Vendor review","when":"The preferred vendor is inactive and another vendor is active: an active alternative is not approval to switch → Vendor review, confirmed by the operator.","precedence":10,"learned_from":["P-102","P-104"],"operator_must_confirm":true,"cues":{"facts":[{"fact":"preferred_status","equals":"inactive"},{"fact":"active_alternative","equals":true},{"fact":"amount","at_most":"budget"}]},"quote_from":"preferred_status","action":{"type":"route_purchase","queue":"Vendor review"},"pill":"{queue} for {case_id}","what":"Route {case_id} → {queue}","why":"Past run: \"{past_feedback}\"","ask":"Vendor inactive. {queue} for {case_id}","alternatives":["Purchasing","Budget review"]},{"id":"inactive_no_alternative","label":"Vendor review (no alternative)","when":"The preferred vendor is inactive and no other vendor is active → Vendor review.","precedence":10,"origin":"added by team v1 (no trace shows this case)","cues":{"facts":[{"fact":"preferred_status","equals":"inactive"},{"fact":"active_alternative","equals":false},{"fact":"amount","at_most":"budget"}]},"quote_from":"preferred_status","action":{"type":"route_purchase","queue":"Vendor review"},"pill":"{queue} for {case_id}","what":"Route {case_id} → {queue}","why":"Preferred vendor {preferred_vendor} is inactive and has no active alternative → {queue}","ask":"Vendor inactive. {queue} for {case_id}","alternatives":["Purchasing","Budget review"]},{"id":"within_budget_active","label":"Purchasing","when":"The amount fits the budget and the preferred vendor is active → Purchasing.","precedence":10,"learned_from":["P-101"],"cues":{"facts":[{"fact":"amount","at_most":"budget"},{"fact":"preferred_status","equals":"active"}]},"quote_from":"preferred_status","action":{"type":"route_purchase","queue":"Purchasing"},"pill":"Route {case_id} to {queue}","what":"Route {case_id} → {queue}","why":"Past run: \"{past_feedback}\"","ask":"Route {case_id} to {queue}","alternatives":["Vendor review","Budget review"]},{"id":"none_of_these","label":"None of these","when":"None of the routes above fits the facts on screen.","precedence":0,"catch_all":true,"action":{"type":"none","silent_reason":"no_option_fits"},"why":"No route fits these facts"}],"limits":{"screen_flag":"facts_visible","text_required":false,"hidden_reason":"facts_not_visible","required_facts":["amount","budget","preferred_vendor","preferred_status","active_alternative"],"missing_facts_reason":"facts_not_visible","confirm_before_sending":false},"thresholds":{"offer":0.8,"ask":0.5}}],"caseRecords":{"docs/marble-reference/upstream/app/purchase/cases.json":[{"id":"P-101","item":"Ergonomic desk lamps","total":420,"budget":700,"preferred":"Amber Finch","vendors":[{"name":"Amber Finch","status":"Active"}]},{"id":"P-102","item":"Packing benches","total":860,"budget":1000,"preferred":"Quiet Quarry","vendors":[{"name":"Quiet Quarry","status":"Inactive"},{"name":"Dune Paper","status":"Active"}]},{"id":"P-103","item":"Monitor arms","total":680,"budget":500,"preferred":"Moss Kite","vendors":[{"name":"Moss Kite","status":"Active"}]},{"id":"P-104","item":"Packing scales","total":310,"budget":900,"preferred":"Copper Fern","vendors":[{"name":"Copper Fern","status":"Inactive"},{"name":"Lunar Birch","status":"Active"}]}]}};
const DEFAULT_TODAY = "2026-12-11"; // = backend/recall/cards.py EXAMPLE_TODAY, so the cards' own examples hold; override with opts.today / globalThis.PIP_TODAY
const MIN_IDLE_MS = 600;
const PILL_MAX = 48;
const PILL_KEY = " ⌥→"; // ONE accept key everywhere
const CONFIDENCE = { rules_screen: 0.8, "rules_screen+case_record": 0.7, rules_case_record: 0.6, unsure: 0.5, user_note: 0.8 };
const REASON_TEXT = {
  user_typing: "you are typing", idle_below_threshold: "waiting for a pause", case_waved_off: "you waved this case off",
  no_readable_text: "cannot read this screen", unknown_workflow: "no routine for this screen", reply_not_visible: "reply not open yet",
  facts_not_visible: "facts not on screen", missing_facts: "facts not on screen", no_option_fits: "no routine option fits",
  conflict: "two options fit, so not sure", unsure: "not sure enough", low_confidence: "not sure enough",
  date_in_past: "that date has passed", user_cancelled: "cancelled, as you asked",
};
const DEFAULT_DRAFT = "Hi {case_title},\n\nThanks for your reply about {case_id}. Could you let us know the exact date the payment will be made, so we can note it on our side?\n\nBest regards";
const QUESTION_DEFAULT = "I can change the date, the draft text, the queue, or cancel. What should change?";
const QUESTION_SEND = "Sending always waits for your Confirm & Send. Anything else to change?";


// ---------------------------------------------------------------- dates (backend/recall/dates.py)
const MONTHS = { january: 1, jan: 1, february: 2, feb: 2, march: 3, mar: 3, april: 4, apr: 4, may: 5, june: 6, jun: 6, july: 7, jul: 7,
  august: 8, aug: 8, september: 9, sept: 9, sep: 9, october: 10, oct: 10, november: 11, nov: 11, december: 12, dec: 12 };
const WEEKDAYS = { monday: 0, mon: 0, tuesday: 1, tue: 1, tues: 1, wednesday: 2, wed: 2, thursday: 3, thu: 3, thurs: 3, friday: 4, fri: 4,
  saturday: 5, sat: 5, sunday: 6, sun: 6 };
const MONTH_RX = "(?<month>" + Object.keys(MONTHS).sort((a, b) => b.length - a.length).join("|") + ")\\.?";
const WEEKDAY_FULL = "(?:monday|tuesday|wednesday|thursday|friday|saturday|sunday)";
const DAY_RX = "(?<day>\\d{1,2})(?:st|nd|rd|th)?";
const YEAR_RX = "(?:,?\\s+(?<year>\\d{4}))?";
const DAY_MONTH_RE = new RegExp("\\b(?:" + WEEKDAY_FULL + ",?\\s+)?" + DAY_RX + "\\s+(?:of\\s+)?" + MONTH_RX + "(?![a-z])" + YEAR_RX, "gi");
const MONTH_DAY_RE = new RegExp("\\b" + MONTH_RX + "\\s+(?:the\\s+)?" + DAY_RX + "\\b" + YEAR_RX, "gi");
const ISO_RE = /\b(?<year>\d{4})-(?<month>\d{2})-(?<day>\d{2})\b/g;
const BARE_WEEKDAY_RE = new RegExp("\\b(?:(?<qual>this|next|on|by|coming)\\s+)?(?<wd>" + WEEKDAY_FULL + ")\\b", "gi");
const SLASH_RE = /(^|[^\d/])(\d{1,2})\/(\d{1,2})\/(\d{4}|\d{2})(?![\d/])/g;
const RELATIVE_RE = /\b(?:(?<week>a|one|1)\s+week\s+from\s+|(?<next>(?:the\s+)?day\s+after\s+(?=tomorrow)))?(?<rel>today|tomorrow)\b/gi;
const ORDINAL_RE = new RegExp("\\bthe\\s+(?<day>\\d{1,2})(?:st|nd|rd|th)\\b(?!\\s+(?:of\\s+)?(?:" + Object.keys(MONTHS).sort((a, b) => b.length - a.length).join("|") + ")(?![a-z]))", "gi");
const IMPLIED_WINDOW_DAYS = 31;
const WEEKDAY_PREFIX_RE = new RegExp("\\b(" + Object.keys(WEEKDAYS).sort((a, b) => b.length - a.length).join("|") + ")\\.?,?\\s+(?:the\\s+)?$", "i");
const WEEKDAY_START_RE = new RegExp("^" + WEEKDAY_FULL, "i");
const OFFSET_RE = new RegExp("\\b(?:(?:\\w+\\s+)?(?:days?|workdays?|weeks?|weekends?|fortnight|months?)|" + WEEKDAY_FULL + ")\\s+(?:from|after|before|following)\\s+(?:(?:this|next|coming|on|the)\\s+)*$", "i");
const LOOK_BACK = 80; // characters before a day that can qualify it
const WEEK_AFTER_RE = /^\s+(?:week|fortnight)\b/i;
const ROLLOVER_DAYS = 183;
const DAY_MS = 86400000;

const utcDate = (y, m, d) => {
  const t = new Date(Date.UTC(y, m - 1, d));
  return t.getUTCFullYear() === y && t.getUTCMonth() === m - 1 && t.getUTCDate() === d ? t : null;
};
const parseIso = (s) => { const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(String(s || "")); return m ? utcDate(+m[1], +m[2], +m[3]) : null; };
const isoOf = (dt) => dt.toISOString().slice(0, 10);
const weekdayOf = (dt) => (dt.getUTCDay() + 6) % 7; // Monday = 0
const addDays = (dt, n) => new Date(dt.getTime() + n * DAY_MS);
const DOW = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
const MON = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const shortLabel = (dt) => DOW[weekdayOf(dt)] + " " + dt.getUTCDate() + " " + MON[dt.getUTCMonth()]; // "Mon 14 Dec"
const CLOSED = new Set(["12-24", "12-25", "12-26", "12-31", "1-1"]);
const isWorkday = (dt) => weekdayOf(dt) < 5 && !CLOSED.has((dt.getUTCMonth() + 1) + "-" + dt.getUTCDate());
function nextWorkday(after) { let d = addDays(after, 1); while (!isWorkday(d)) d = addDays(d, 1); return d; }
const onOrNextWorkday = (dt) => (isWorkday(dt) ? dt : nextWorkday(dt));

function resolveYear(month, day, year, today) {
  let c = utcDate(year || today.getUTCFullYear(), month, day);
  if (!c) return null;
  if (!year && (today - c) / DAY_MS > ROLLOVER_DAYS) c = utcDate(today.getUTCFullYear() + 1, month, day);
  return c;
}
/** Drop days that contradict their own weekday or only anchor another day ("two weeks from Friday"); dates.py _settle. */
function settle(found, text, unclear) {
  const out = [];
  for (const m of found) {
    const near = Math.max(0, m.start - LOOK_BACK);
    const before = text.slice(near, m.start);
    const offset = OFFSET_RE.exec(before);
    if (offset) { unclear.push([near + offset.index, m.end]); continue; }
    if (m.kind === "weekday") {
      const week = WEEK_AFTER_RE.exec(text.slice(m.end, m.end + LOOK_BACK));
      if (week) { unclear.push([m.start, m.end + week[0].length]); continue; }
    } else if (m.kind !== "relative") {
      const prefix = WEEKDAY_PREFIX_RE.exec(before);
      const word = prefix ? prefix[1] : (WEEKDAY_START_RE.exec(text.slice(m.start, m.end)) || [])[0];
      if (prefix) m.start = near + prefix.index;
      if (word && WEEKDAYS[word.toLowerCase()] !== weekdayOf(m.value)) { unclear.push([m.start, m.end]); continue; }
    }
    out.push(m);
  }
  return out;
}
/** Dates with a day number (dates.py _concrete). */
function concreteDates(text, today, unclear) {
  const cand = [];
  const add = (value, m, kind, lead = 0) => { if (value) cand.push({ value, start: m.index + lead, end: m.index + m[0].length, kind }); };
  for (const rx of [DAY_MONTH_RE, MONTH_DAY_RE]) for (const m of text.matchAll(rx)) {
    add(resolveYear(MONTHS[m.groups.month.toLowerCase().replace(/\.$/, "")], +m.groups.day, m.groups.year ? +m.groups.year : null, today), m, "explicit");
  }
  for (const m of text.matchAll(ISO_RE)) add(utcDate(+m.groups.year, +m.groups.month, +m.groups.day), m, "iso");
  for (const m of text.matchAll(SLASH_RE)) {
    const a = +m[2];
    const b = +m[3];
    if (a !== b && a <= 12 && b <= 12) continue; // 03/04 reads differently across locales: never guess
    if (m[4].length === 2 && +m[4] !== today.getUTCFullYear() % 100) continue;
    add(utcDate(m[4].length === 2 ? today.getUTCFullYear() : +m[4], Math.min(a, b), Math.max(a, b)), m, "explicit", m[1].length);
  }
  for (const m of text.matchAll(ORDINAL_RE)) {
    const at = m.index + m[0].search(/\d/);
    if (cand.some((c) => c.start <= at && at < c.end)) continue;
    const hits = [];
    for (let i = 0; i < IMPLIED_WINDOW_DAYS; i++) { const d = addDays(today, i); if (d.getUTCDate() === +m.groups.day) hits.push(d); }
    if (hits.length === 1) add(hits[0], m, "implied_month");
  }
  return settle(cand, text, unclear);
}
/** Days without a day number (dates.py _loose). */
function looseDates(text, today, unclear) {
  const cand = [];
  for (const m of text.matchAll(RELATIVE_RE)) {
    const days = (m.groups.rel.toLowerCase() === "today" ? 0 : 1) + (m.groups.week ? 7 : 0) + (m.groups.next ? 1 : 0);
    cand.push({ value: addDays(today, days), start: m.index, end: m.index + m[0].length, kind: "relative" });
  }
  for (const m of text.matchAll(BARE_WEEKDAY_RE)) {
    const target = WEEKDAYS[m.groups.wd.toLowerCase()];
    const qual = (m.groups.qual || "").toLowerCase();
    let ahead = (target - weekdayOf(today) + 7) % 7;
    if (ahead === 0 && qual !== "this") ahead = 7;
    cand.push({ value: addDays(today, ahead), start: m.index, end: m.index + m[0].length, kind: "weekday" });
  }
  return settle(cand, text, unclear).filter((m) => !unclear.some(([a, b]) => a < m.end && m.start < b));
}
/** First concrete date named in text -> { value: Date, start, end, kind } | null. */
function findPaymentDate(text, today) {
  if (!text) return null;
  const unclear = [];
  let cand = concreteDates(text, today, unclear);
  if (!cand.length) cand = looseDates(text, today, unclear);
  return cand.length ? cand.reduce((a, b) => (b.start < a.start ? b : a)) : null;
}
/** Every day named in text; a loose day inside a concrete one is the same mention (dates.py find_all_dates). */
function findAllDates(text, today) {
  const unclear = [];
  const concrete = concreteDates(text, today, unclear);
  return [...concrete, ...looseDates(text, today, unclear).filter((m) => !concrete.some((c) => c.start < m.end && m.start < c.end))]
    .sort((a, b) => a.start - b.start);
}
const REPLACED_RE = /(?:\bnot|n't|\binstead of|\brather than|\bfrom)\s+(?:on\s+|for\s+)?$/i;
/** The one day a note asks for: "not Friday, Thursday" is Thursday. Two open days name none (notes.py named_day). */
function namedDay(note, today) {
  const wanted = new Map(findAllDates(note, today).filter((d) => !REPLACED_RE.test(note.slice(0, d.start))).map((d) => [+d.value, d.value]));
  return wanted.size === 1 ? [...wanted.values()][0] : null;
}
const QUOTE_RE = /^[ \t]*(?:>|on [^\n]{1,250} wrote:|--+[ \t]*(?:original|forwarded) message)/im;
/** Only the customer's newest words, without the quoted thread (cards.py latest_reply). */
function latestReply(text) {
  const header = QUOTE_RE.exec(text);
  if (!header) return text;
  if (header[0].endsWith(">") && text.slice(header.index).split("\n").some((l) => l.trim() && !l.trimStart().startsWith(">"))) return "";
  return text.slice(0, header.index).trimEnd();
}
const BOUNDARY = /[.!?\n]/g;
function sentenceAround(text, start, end) {
  let left = 0;
  for (const m of text.slice(0, start).matchAll(BOUNDARY)) left = m.index + m[0].length;
  let right = text.length;
  BOUNDARY.lastIndex = 0;
  const from = Math.max(start, end - 1);
  const m = new RegExp(BOUNDARY.source).exec(text.slice(from));
  if (m) right = m[0] === "\n" ? from + m.index : from + m.index + m[0].length;
  const s = text.slice(left, right).trim();
  return s || text.trim();
}

// ---------------------------------------------------------------- phrases + facts (cards.py)
const normalize = (t) => String(t || "").replace(/[\u2019\u2018]/g, "'").replace(/[\u201C\u201D]/g, '"');
const escapeRe = (s) => s.replace(/[.*+?^$\{\}()|[\]\\]/g, "\\$&");
/**
 * The cards are written for Python, where (?i:...) ignores case for one group. Safari before 26, Firefox before 132 and
 * Node before 23 throw a SyntaxError on it, so spell the cases out: (?i:paid) -> (?:[pP][aA][iI][dD]).
 * A group with a character class keeps the native syntax.
 */
function portableSource(src) {
  let out = "";
  for (let i = 0; i < src.length; ) {
    if (src[i] === "\\") { out += src.slice(i, i + 2); i += 2; continue; }
    if (!src.startsWith("(?i:", i)) { out += src[i++]; continue; }
    let body = "(?:", depth = 1, j = i + 4;
    for (; j < src.length && depth; j++) {
      const c = src[j];
      if (c === "[") return src;
      if (c === "\\") { body += src.slice(j, j + 2); j++; continue; }
      if (c === "(") depth++;
      else if (c === ")") depth--;
      body += /[a-z]/i.test(c) ? "[" + c.toLowerCase() + c.toUpperCase() + "]" : c;
    }
    out += body;
    i = j;
  }
  return out;
}
const phraseCache = new Map();
function compilePhrase(phrase, caseSensitive = false) {
  const key = (caseSensitive ? "S" : "I") + phrase;
  let rx = phraseCache.get(key);
  if (!rx) {
    const flags = caseSensitive ? "g" : "gi";
    if (phrase.startsWith("re:")) rx = new RegExp(portableSource(phrase.slice(3)), flags);
    else {
      const words = normalize(phrase).split(/\s+/).filter(Boolean);
      const alnum = (c) => /[\p{L}\p{N}]/u.test(c);
      const left = words.length && alnum(words[0][0]) ? "\\b" : "";
      const right = words.length && alnum(words[words.length - 1].slice(-1)) ? "\\b" : "";
      rx = new RegExp(left + words.map(escapeRe).join("\\s+") + right, flags);
    }
    phraseCache.set(key, rx);
  }
  rx.lastIndex = 0;
  return rx;
}
/** Earliest hit of any phrase in text[start:end] -> { phrase, start, end } | null. */
function findPhrase(phrases, text, start = 0, end = null) {
  const norm = normalize(text);
  const stop = end === null ? norm.length : end;
  const hay = norm.slice(0, stop);
  let best = null;
  for (const p of phrases || []) {
    const rx = compilePhrase(p);
    rx.lastIndex = start;
    const m = rx.exec(hay);
    if (m && (best === null || m.index < best.start)) best = { phrase: p, start: m.index, end: m.index + m[0].length };
  }
  return best;
}
/** 1200, 1,200.50 and 1.200,50. Anything that does not read one way only is null, never a guess (cards.py _to_number). */
const toNumber = (raw) => {
  const r = String(raw).replace(/[.,]+$/, "");
  if (/^[1-9]\d{0,2}(?:\.\d{3})+(?:,\d{1,2})?$/.test(r)) return Number(r.replace(/\./g, "").replace(",", "."));
  if (/^[1-9]\d{0,2}(?:,\d{3})+(?:\.\d{1,2})?$/.test(r)) return Number(r.replace(/,/g, ""));
  if (/^\d+(?:[.,]\d{1,2})?$/.test(r)) return Number(r.replace(",", "."));
  return null;
};
const stripWords = (name, words) => {
  let n = name.trim();
  for (const w of words || []) if (n.toLowerCase().startsWith(w.toLowerCase() + " ")) n = n.slice(w.length + 1).trim();
  return n;
};
const DERIVED = new Set(["status_of", "other_has_status"]);
const factRegexes = (f) => (f.find || []).map((p) => compilePhrase(p.startsWith("re:") ? p : "re:" + p, Boolean(f.case_sensitive)));

function readRaw(f, text, today, facts) {
  const { name, type } = f;
  if (type === "date") {
    const m = findPaymentDate(text, today);
    if (m) { facts.values[name] = m.value; facts.spans[name] = [m.start, m.end]; }
    return;
  }
  if (type === "status_list") {
    const seen = new Set();
    const items = [];
    for (const rx of factRegexes(f)) {
      rx.lastIndex = 0;
      for (const m of text.matchAll(new RegExp(rx.source, rx.flags))) {
        const item = stripWords(m[1], f.strip_words);
        if (seen.has(item.toLowerCase())) continue;
        seen.add(item.toLowerCase());
        items.push([item, m[2].toLowerCase()]);
        facts.spans[name + ":" + item.toLowerCase()] = [m.index, m.index + m[0].length];
        if (!facts.spans[name]) facts.spans[name] = [m.index, m.index + m[0].length];
      }
    }
    if (items.length) facts.values[name] = items;
    return;
  }
  for (const rx of factRegexes(f)) {
    rx.lastIndex = 0;
    const m = new RegExp(rx.source, rx.flags.replace("g", "")).exec(text);
    if (!m) continue;
    const value = type === "money" ? toNumber(m[1]) : stripWords(m[1], f.strip_words);
    if (value !== null && value !== "") { facts.values[name] = value; facts.spans[name] = [m.index, m.index + m[0].length]; return; }
  }
  if (type === "name" && f.first_of && facts.values[f.first_of]) facts.values[name] = facts.values[f.first_of][0][0];
}
function derive(f, facts) {
  const { name, type } = f;
  delete facts.values[name];
  delete facts.spans[name];
  if (type === "status_of") {
    const who = facts.values[f.of];
    const items = facts.values[f.in] || [];
    if (who) for (const [item, status] of items) if (item.toLowerCase() === String(who).toLowerCase()) {
      facts.values[name] = status;
      const span = facts.spans[f.in + ":" + item.toLowerCase()];
      if (span) facts.spans[name] = span;
      return;
    }
  } else if (type === "other_has_status") {
    const items = facts.values[f.list];
    const who = facts.values[f.except];
    if (items && who) facts.values[name] = items.some(([n, s]) => s === String(f.status).toLowerCase() && n.toLowerCase() !== String(who).toLowerCase());
  }
}
function fromRecord(f, raw) {
  if (f.type === "money") return typeof raw === "number" ? raw : toNumber(raw);
  if (f.type === "status_list") return (raw || []).filter((v) => v.name).map((v) => [String(v.name), String(v.status || "").toLowerCase()]);
  if (f.type === "date") return parseIso(raw);
  return String(raw);
}
function readFacts(card, text, today, record) {
  const facts = { values: {}, spans: {}, source: "none" };
  const rawFacts = card.facts.filter((f) => !DERIVED.has(f.type));
  const derived = card.facts.filter((f) => DERIVED.has(f.type));
  for (const f of card.facts) (DERIVED.has(f.type) ? derive(f, facts) : readRaw(f, text || "", today, facts));
  if (card.id === "invoice-follow-up" && facts.values.payment_date !== undefined) {
    // Keep a date only when exactly one of several days has a promise in its own sentence.
    const days = findAllDates(text, today);
    if (new Set(days.map((m) => +m.value)).size > 1) {
      const cues = ((card.options.find((o) => o.id === "promises_date") || {}).cues || {}).any;
      const hits = new Map(days.filter((m) => findPhrase(cues, sentenceAround(text, m.start, m.end))).map((m) => [+m.value, m]));
      delete facts.values.payment_date;
      delete facts.spans.payment_date;
      if (hits.size === 1) { const [m] = hits.values(); facts.values.payment_date = m.value; facts.spans.payment_date = [m.start, m.end]; }
    }
  }
  if (rawFacts.some((f) => facts.values[f.name] !== undefined)) facts.source = "screen";
  const required = (card.limits && card.limits.required_facts) || [];
  const missing = required.filter((n) => facts.values[n] === undefined);
  if (!missing.length || !record) return facts;
  let used = false;
  for (const f of rawFacts) {
    const fld = f.case_record_field;
    if (fld && facts.values[f.name] === undefined && record[fld] !== undefined && record[fld] !== null) { facts.values[f.name] = fromRecord(f, record[fld]); used = true; }
  }
  for (const f of derived) derive(f, facts);
  const still = derived.filter((f) => required.includes(f.name) && facts.values[f.name] === undefined);
  const byName = Object.fromEntries(rawFacts.map((f) => [f.name, f]));
  for (const f of still) for (const key of ["of", "in", "list", "except"]) {
    const src = byName[f[key]];
    const fld = src && src.case_record_field;
    if (fld && record[fld] !== undefined && record[fld] !== null) { facts.values[src.name] = fromRecord(src, record[fld]); delete facts.spans[src.name]; used = true; }
  }
  for (const f of derived) derive(f, facts);
  if (used) facts.source = facts.source === "screen" ? "screen+case_record" : "case_record";
  return facts;
}
function factCondition(cond, facts) {
  const v = facts.values[cond.fact];
  if ("is" in cond) return (v !== undefined) === (cond.is === "present");
  if (v === undefined) return false;
  if ("equals" in cond) return typeof cond.equals === "boolean" ? v === cond.equals : String(v).toLowerCase() === String(cond.equals).toLowerCase();
  for (const op of ["above", "at_most"]) if (op in cond) {
    const other = typeof cond[op] === "string" ? facts.values[cond[op]] : cond[op];
    if (typeof v !== "number" || typeof other !== "number") return false;
    return op === "above" ? v > other : v <= other;
  }
  return false;
}
function checkOption(option, text, facts) {
  const res = { option, codeOk: false, ruleOk: false, quoteSpan: null, blockedBy: null };
  if (option.catch_all) return res;
  const cues = option.cues || {};
  const never = findPhrase(cues.never_if, text);
  if (never) { res.blockedBy = never.phrase; return res; }
  for (const cond of cues.facts || []) if (!factCondition(cond, facts)) { res.blockedBy = "fact:" + cond.fact; return res; }
  const anyCues = cues.any || [];
  let quoteFrom = option.quote_from || (anyCues.length ? "cue" : null);
  if (quoteFrom === null) quoteFrom = ((cues.facts || []).find((c) => facts.spans[c.fact]) || {}).fact || null;
  let scope = [0, text.length];
  if (quoteFrom && quoteFrom !== "cue") {
    const span = facts.spans[quoteFrom];
    if (!span && facts.source === "screen" && facts.values[quoteFrom] !== undefined) { res.blockedBy = "no_quote:" + quoteFrom; return res; }
    if (span) {
      res.quoteSpan = span;
      const sentence = sentenceAround(text, span[0], span[1]);
      const left = text.indexOf(sentence);
      if (left >= 0) scope = [left, left + sentence.length];
    }
  }
  const cue = anyCues.length ? findPhrase(anyCues, text, scope[0], scope[1]) : null;
  if (option.quote_must_have_cue && anyCues.length && !cue) { res.blockedBy = "no_cue_in_quote"; return res; }
  res.codeOk = true;
  if (anyCues.length && !cue) return res;
  if (findPhrase(cues.unclear_if, text, scope[0], scope[1])) return res;
  if (quoteFrom === "cue" && cue) res.quoteSpan = [cue.start, cue.end];
  res.ruleOk = true;
  return res;
}
const quoteFor = (text, span) => {
  if (!span || !text) return null;
  // A short reply is quoted whole (what the earlier mocks did; demo-site/build.mjs checks evidence_quote === reply).
  if (text.trim().length <= 200) return text.trim();
  const q = sentenceAround(text, span[0], span[1]);
  return q && text.includes(q) ? q : null;
};

// ---------------------------------------------------------------- engine (engine.py, offline branch)
const oneLine = (t, limit = 200) => { const s = String(t == null ? "" : t).replace(/\s+/g, " ").trim(); return s.length <= limit ? s : s.slice(0, limit - 1).trimEnd() + "…"; };
function render(template, values) {
  if (!template) return null;
  let missing = false;
  const out = String(template).replace(/\{(\w+)\}/g, (_, k) => { if (values[k] === undefined || values[k] === null) { missing = true; return ""; } return String(values[k]); });
  return missing ? null : out;
}
function makePill(core, key = PILL_KEY, suffix = "?") {
  let c = oneLine(core).replace(/\?+$/, "").trim();
  const room = PILL_MAX - [...key].length - suffix.length;
  if ([...c].length > room) c = [...c].slice(0, Math.max(0, room - 1)).join("").trimEnd() + "…";
  return c + suffix + key;
}
const silentReasonFor = (o) => String((o.action || {}).silent_reason || "no_option_fits");

function matchCard(event, cards) {
  const hint = String(event.workflow_hint || "unknown");
  const surface = String(event.surface || "browser");
  const live = cards.filter((c) => c.where.surfaces.includes(surface) && c.status === "active");
  const rh = String(event.routine_hint || "").trim();
  if (rh && hint === "unknown") { const c = live.find((x) => x.id === rh); if (c) return c; }
  if (hint !== "unknown") return live.find((c) => c.where.workflow_hint === hint) || null;
  if (surface !== "desktop") return null;
  const hay = ["app", "window_title", "case_title", "visible_text"].map((k) => String(event[k] || "")).join(" ");
  const scored = live.map((c) => {
    let score = 0;
    const pat = c.where.case_id_pattern;
    if (pat && (new RegExp(pat).test(String(event.case_id || "")) || new RegExp(pat).test(hay))) score += 2;
    const sig = c.where.signals || {};
    const phrases = new Set(["apps", "windows", "urls", "text"].flatMap((k) => sig[k] || []));
    for (const p of phrases) if (findPhrase([p], hay)) score += 1;
    return [score, c];
  }).sort((a, b) => b[0] - a[0]);
  if (!scored.length) return null;
  const [best, card] = scored[0];
  if (best < (card.where.min_score || 2)) return null;
  if (scored[1] && scored[1][0] === best) return null;
  return card;
}

/** "today" for the offline mock: opts.today (Date or ISO) > globalThis.PIP_TODAY > DEFAULT_TODAY. */
function resolveToday(today) {
  if (today instanceof Date) return today;
  return parseIso(today) || parseIso(globalThis.PIP_TODAY) || parseIso(DEFAULT_TODAY);
}

/**
 * NoticeEvent -> Proposal (contracts/schemas.json), deterministic. opts: { today, id: (prefix) => string, source }.
 * event.user_note (+ in_reply_to) re-decides the offer and applies the note like backend/recall/notes.py.
 */
function decideOffline(event, opts = {}) {
  const source = opts.source || GENERATED;
  const today = resolveToday(opts.today);
  const nextId = opts.id || ((p) => p + "-mock-" + String(event.case_id || "x"));
  const caseId = String(event.case_id || "").trim();
  const base = (card) => ({
    proposal_id: nextId("prop"), decision: "stay_silent", reason_silent: null, workflow_id: card ? card.id : String(event.workflow_hint || "unknown"),
    playbook_version: card ? card.version : 1, case_id: caseId, action_type: "none", pill_text: "", what: "", why: "", evidence_quote: null,
    source_summary: "", confidence: 0, ghost_fields: [], requires_send_confirmation: false, alternatives: [],
  });
  const silent = (reason, card, chk, text, facts, values) => {
    const p = base(card);
    p.reason_silent = reason;
    p.why = REASON_TEXT[reason] || reason.replace(/_/g, " ");
    if (chk && facts && card && chk.option.action.type === "none" && reason === silentReasonFor(chk.option)) {
      p.why = oneLine(render(chk.option.why, values || valuesFor(event, card, chk.option, facts)) || chk.option.when);
    }
    if (chk && text) p.evidence_quote = quoteFor(text, chk.quoteSpan);
    p.kind = "held_back";
    if (card) p.routine_name = card.title;
    if (p.why) p.held_back_reason = oneLine(p.why, 120);
    return p;
  };
  if (event.user_typing) return silent("user_typing");
  if ((Number(event.idle_ms) || 0) < MIN_IDLE_MS) return silent("idle_below_threshold");
  if (caseId && (event.waved_off_cases || []).includes(caseId)) return silent("case_waved_off");
  let text = String(event.visible_text || "");
  const card = matchCard(event, source.cards);
  if (!card) return silent("unknown_workflow");
  const limits = card.limits || {};
  const hidden = limits.hidden_reason || "not_visible";
  if (limits.screen_flag === "reply_visible") text = latestReply(text);
  if (limits.screen_flag) {
    const seen = event[limits.screen_flag];
    if (seen === false || (seen === undefined && event.surface !== "desktop")) return silent(hidden, card);
  }
  if (limits.text_required && !text.trim()) return silent(hidden, card);
  const rows = card.case_records ? source.caseRecords[card.case_records.file] : null;
  const record = rows ? rows.find((r) => String(r[card.case_records.id_field]) === caseId) || null : null;
  const facts = readFacts(card, text, today, record);
  const missing = (limits.required_facts || []).filter((n) => facts.values[n] === undefined);
  if (missing.length) return silent(limits.missing_facts_reason || "missing_facts", card);

  const checks = card.options.map((o) => checkOption(o, text, facts));
  const matches = checks.filter((c) => c.ruleOk);
  let rule = null;
  let conflict = false;
  if (matches.length) {
    const top = Math.max(...matches.map((c) => c.option.precedence));
    const best = matches.filter((c) => c.option.precedence === top);
    if (best.length > 1) conflict = true; else rule = best[0];
  }
  let tier;
  let chk = rule;
  let reason = null;
  if (rule && rule.option.action.type === "none") { tier = "silent"; reason = silentReasonFor(rule.option); }
  else if (conflict) { tier = "silent"; chk = null; reason = "conflict"; }
  else if (!rule) { tier = "silent"; reason = "no_option_fits"; }
  else if (rule.option.always_ask || card.status === "draft") {
    if (rule.option.safe_when_unsure && rule.codeOk) tier = "unsure"; else { tier = "silent"; reason = "unsure"; }
  } else tier = "sure";
  if (tier === "silent") return silent(reason, card, chk, text, facts);
  return build(event, card, chk, facts, text, today, tier, base(card), record);

  function build(ev, c, ck, f, txt, td, kind, p, rec) {
    const opt = ck.option;
    const atype = opt.action.type;
    const values = valuesFor(ev, c, opt, f);
    const ghost = [];
    let followup = null;
    if (atype === "schedule_followup") {
      const pay = f.values[opt.action.date.next_workday_after];
      if (!(pay instanceof Date)) return silent("missing_facts", c);
      followup = nextWorkday(pay);
      if (followup < td || !isWorkday(followup)) return silent("date_in_past", c, ck, txt, f, values);
      values.followup_date = isoOf(followup);
      values.followup_date_label = shortLabel(followup);
      ghost.push({ field_id: "followup-date", label: "Follow-up date", value: isoOf(followup) });
    } else if (atype === "draft_reminder") {
      let body = render(opt.action.template, values) || "";
      if (values.case_id && !body.includes(values.case_id)) body = render(DEFAULT_DRAFT, values) || "";
      ghost.push({ field_id: "reminder-draft", label: "Reminder draft", value: body.trim() });
    }
    let why = render(opt.why, values) || "Fits: " + opt.when;
    let summary = sourceSummary(c, opt);
    let alternatives = [...(opt.alternatives || [])];
    let core;
    let basis;
    if (kind === "unsure") {
      core = render(opt.ask, values) || opt.label + " for " + values.case_id;
      why = "Not sure, please check: " + why;
      summary += " · Pip is unsure, check first";
      basis = "unsure";
    } else {
      core = render(opt.pill, values) || opt.label + " " + values.case_id;
      basis = "rules_" + f.source;
    }
    if (atype === "draft_reminder") summary += " · Draft only, not sent";
    Object.assign(p, {
      decision: opt.operator_must_confirm ? "ask_mid_run" : "offer", action_type: atype, pill_text: makePill(core), what: oneLine(render(opt.what, values) || opt.label),
      why: oneLine(why), evidence_quote: quoteFor(txt, ck.quoteSpan), source_summary: summary, confidence: CONFIDENCE[basis] ?? CONFIDENCE.rules_screen,
      ghost_fields: ghost, requires_send_confirmation: atype === "draft_reminder",
      alternatives: [...new Set(alternatives)].filter((a) => a !== opt.label),
      kind: kind === "unsure" ? "question" : "offer", routine_name: c.title,
    });
    if (kind === "unsure") p.held_back_reason = oneLine(p.why, 120);
    if (ev.user_note) return applyNote(ev, c, opt, p, values, followup, td);
    return p;
  }
  function applyNote(ev, c, opt, p, values, followup, td) {
    const note = String(ev.user_note || "").trim().slice(0, 280);
    const ask = (q) => { p.kind = "question"; p.why = q; p.held_back_reason = oneLine(q, 120); p.proposal_id = nextId("prop"); return p; };
    if (/^\W*(?:no|nope|cancel|stop|skip(?:\s+it)?|not now|never ?mind|forget it|don'?t|do not)(?:\s+(?:it|this|that|now|thanks|thank you|please))*\W*$/i.test(note)) {
      return silent("user_cancelled", c);
    }
    if (/\b(?:send|sent|email|mail)\b[^.]*\b(?:now|right away|immediately|directly|without)\b|\b(?:don'?t|do not|no need to|without)\s+(?:ask|asking|confirm|confirmation|checking)\b|\bskip\s+(?:the\s+)?confirm/i.test(note)) {
      return ask(QUESTION_SEND);
    }
    const understood = [];
    if (opt.action.type === "schedule_followup" && followup) {
      const NUM = { a: 1, an: 1, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10, "couple of": 2, "a couple of": 2 };
      const n = (raw) => (/^\d+$/.test(raw) ? +raw : NUM[raw.toLowerCase()] || 1);
      const shift = /\b(?<n>\d{1,2}|a couple of|couple of|an?|one|two|three|four|five|six|seven|eight|nine|ten)\s+(?<work>work(?:ing)?\s*)?(?<unit>days?|weeks?)\s+(?<dir>later|earlier|after|before|sooner|more)\b/i.exec(note)
        || /\b(?:push|move|delay)\s+(?:it\s+)?(?:back\s+)?(?:by\s+)?(?<n>\d{1,2}|an?|one|two|three|four|five|six|seven)\s+(?<work>work(?:ing)?\s*)?(?<unit>days?|weeks?)\b/i.exec(note);
      const day = namedDay(note, td);
      let target = null;
      if (shift) {
        const sign = /earlier|before|sooner/i.test(shift.groups.dir || "") ? -1 : 1;
        const amount = n(shift.groups.n) * (/week/i.test(shift.groups.unit) ? 7 : 1) * sign;
        target = shift.groups.work ? followup : addDays(followup, amount);
        if (shift.groups.work) { let left = Math.abs(amount); target = followup; while (left > 0) { target = addDays(target, sign); if (isWorkday(target)) left--; } }
      } else if (day) target = day;
      if (target) {
        let moved = target;
        if (target < followup && shift) while (!isWorkday(moved)) moved = addDays(moved, -1); // "a day earlier" than Monday is Friday
        else moved = onOrNextWorkday(target);
        if (moved < td) return ask("That day has passed. " + QUESTION_DEFAULT);
        p.ghost_fields = [{ field_id: "followup-date", label: "Follow-up date", value: isoOf(moved) }];
        p.what = oneLine("Schedule follow-up: " + shortLabel(moved) + " (your note)");
        understood.push("date → " + shortLabel(moved));
      }
    } else if (opt.action.type === "draft_reminder") {
      const add = /\b(?:also\s+)?(?:mention|add|include|note|say|tell them)\s+(?:that\s+)?([^.!?\n]{2,})/i.exec(note);
      if (add) {
        let line = add[1].trim().replace(/\s+/g, " ").slice(0, 160);
        line = line.charAt(0).toUpperCase() + line.slice(1);
        if (!/[.!?]$/.test(line)) line += ".";
        const g = p.ghost_fields[0];
        const parts = g.value.trimEnd().split(/\n\n(?=[^\n]*$)/);
        g.value = parts.length === 2 ? parts[0] + "\n\n" + line + "\n\n" + parts[1] : g.value.trimEnd() + "\n\n" + line;
        p.what = oneLine((p.what || "") + " (your note)");
        understood.push("added: " + line);
      }
    }
    if (!understood.length) return ask(QUESTION_DEFAULT);
    p.kind = "offer";
    p.why = oneLine('Your note: "' + oneLine(note, 60) + '" → ' + understood.join(", "));
    p.source_summary += " · Changed by your note";
    p.confidence = CONFIDENCE.user_note;
    delete p.held_back_reason;
    p.proposal_id = nextId("prop");
    return p;
  }
}

function valuesFor(event, card, option, facts) {
  const caseId = String(event.case_id || "");
  const values = { case_id: caseId, case_title: oneLine(event.case_title) || caseId, label: option.label };
  for (const [k, v] of Object.entries(facts.values)) {
    values[k] = v instanceof Date ? isoOf(v) : v;
    if (v instanceof Date) values[k + "_label"] = shortLabel(v);
  }
  if (option.action && option.action.queue) values.queue = option.action.queue;
  return values;
}
function sourceSummary(card, option) {
  if (!(option.learned_from || []).length) return "Added by team · no past run yet";
  const n = (card.learned_from || []).length;
  return "From " + n + " past run" + (n === 1 ? "" : "s");
}

// ---------------------------------------------------------------- routines in plain sentences (UI list)
const ACTION_SENTENCE = {
  schedule_followup: () => "set a follow-up for the next workday",
  draft_reminder: () => "prepare a reminder draft (nothing is sent until you confirm)",
  route_purchase: (a) => "route it to " + (a.queue || "the right queue"),
  none: () => "stay quiet",
};
const lcFirst = (s) => (s ? s.charAt(0).toLowerCase() + s.slice(1) : s);
/** Plain-sentence card for a routine card: { id, title, version, status, trust, options_count, summary, rules: [sentence] }. */
function describeRoutine(card) {
  const options = card.options.filter((o) => !o.catch_all);
  const rules = options.map((o) => {
    const what = (ACTION_SENTENCE[o.action.type] || ACTION_SENTENCE.none)(o.action);
    return "When " + lcFirst(String(o.when || o.label).replace(/\.$/, "").replace(/^(The|A|An)\s+/i, (m) => lcFirst(m))) + " → " + what + ".";
  });
  const ask = card.trust === "auto_when_sure" ? "Ask me first: off." : "Ask me first: on.";
  return {
    id: card.id, title: card.title, version: card.version, status: card.status, trust: card.trust, options_count: options.length,
    summary: ask, rules,
  };
}
function listRoutineCards(source = GENERATED) { return source.cards.map(describeRoutine); }

/** In-memory routines / learned items / outcome reports for the offline mocks (the contract has no delete endpoint yet). */
function createRoutineStore(source = GENERATED) {
  let routines = listRoutineCards(source).map((r) => ({ ...r }));
  const learned = [];
  return {
    addLearned(item) { learned.push({ status: "pending", ...item }); },
    addSuggestedRoutine(card) { routines.push({ version: 1, trust: "ask_first", options_count: 1, status: "draft", rules: [], ...card }); },
    deleteRoutine(routineId) { const n = routines.length; routines = routines.filter((r) => r.id !== routineId); return routines.length < n; },
    handle(route, body) {
      switch (route) {
        case "/api/v1/outcome": {
          const kind = String((body && body.kind) || "");
          const item = learned.find((l) => l.id === (body && body.learned_id));
          if (item && kind === "confirm_learning") item.status = "active";
          if (item && kind === "undo_learning") item.status = "undone";
          return { ok: true };
        }
        case "/api/v1/routines": return structuredClone(routines);
        case "/api/v1/learned": return structuredClone(learned);
        default: throw new Error("Unknown routine-store route: " + route);
      }
    },
  };
}
return { DEFAULT_TODAY, MIN_IDLE_MS, PILL_MAX, PILL_KEY, REASON_TEXT, utcDate, parseIso, isoOf, shortLabel, isWorkday, nextWorkday, findPaymentDate, latestReply, sentenceAround, portableSource, toNumber, resolveToday, decideOffline, describeRoutine, listRoutineCards, createRoutineStore };
})();
// ==== END GENERATED offline rules ====

export const DEFAULT_BASE_URL = "http://127.0.0.1:8000";
const MOCK_FOLLOWUP_DATE = "2026-12-14"; // only the default of a simulated "Schedule follow-up" without a date

export function silentProposal(event, reason) {
  return {
    decision: "stay_silent",
    reason_silent: reason,
    workflow_id: (event && event.workflow_hint) || "unknown",
    case_id: (event && event.case_id) || "",
    action_type: "none",
    pill_text: "",
    ghost_fields: [],
  };
}

/**
 * Deterministic local stand-in for POST /api/v1/notice (labelled via source "mock-fallback").
 * The rules are NOT hardcoded here: they come from backend/recall/routines/*.json through the generated block above
 * (source desktop/offline-rules.mjs), so "We paid this on Tuesday" stays silent, a resend request stays
 * silent, and follow-up dates are the real next workday after the date the reply names.
 * opts.today (ISO date or Date) fixes "today" (default: the Marble desk's 2026-12-07, or globalThis.PIP_TODAY).
 */
export function mockNotice(event, opts = {}) {
  const id = String((event && event.case_id) || "");
  return OfflineRules.decideOffline(event || {}, { today: opts.today, id: (prefix) => (prefix === "prop" ? "mock-" + id : prefix + "-mock-" + id) });
}

/** Deterministic local stand-in for POST /api/v1/execute. Never sends anything. */
export function mockExecute(req) {
  const sendGate = req.action_type === "draft_reminder";
  return {
    run_id: "mock-run-" + req.case_id,
    status: sendGate ? "awaiting_send_confirmation" : "done",
    case_id: req.case_id,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: sendGate
      ? "Reminder drafted for " + req.case_id + " (mock) - awaiting send confirmation"
      : "Follow-up on " + ((req.edited_values || {})["followup-date"] || MOCK_FOLLOWUP_DATE) + " (mock replay)",
    elapsed_ms: 1,
    steps: [{ index: 1, label: "Fill ghost values (mock)", status: sendGate ? "paused" : "done" }],
    mid_run_question: null,
    confirm_send_prompt: sendGate ? "Reminder email for " + req.case_id + " is ready. Confirm & Send?" : null,
    undo_token: null,
    trace_id: null,
  };
}

const DECISIONS = ["offer", "ask_mid_run", "stay_silent"];
export function isValidProposal(p) {
  return Boolean(
    p && typeof p === "object" &&
      DECISIONS.includes(p.decision) &&
      typeof p.workflow_id === "string" &&
      typeof p.case_id === "string" &&
      typeof p.pill_text === "string" &&
      (p.ghost_fields === undefined ||
        (Array.isArray(p.ghost_fields) &&
          p.ghost_fields.every((g) => g && typeof g.field_id === "string" && typeof g.label === "string" && typeof g.value === "string"))),
  );
}
const STATUSES = ["done", "awaiting_send_confirmation", "needs_user_input", "undone", "failed"];
export function isValidReceipt(r) {
  return Boolean(
    r && typeof r === "object" && typeof r.run_id === "string" && STATUSES.includes(r.status) &&
      typeof r.case_id === "string" && Array.isArray(r.steps),
  );
}

/** Builds a contracts ExecutionRequest from an accepted proposal and the final field values. */
export function buildExecutionRequest(proposal, editedValues = {}) {
  return {
    proposal_id: proposal.proposal_id || "",
    workflow_id: proposal.workflow_id,
    case_id: proposal.case_id,
    action_type: proposal.action_type || "none",
    executor_mode: "browser",
    edited_values: { ...editedValues },
    operator_answer: null,
  };
}

/** Local stand-in for POST /api/v1/confirm-send on a simulated run. Never sends anything. */
export function mockConfirmSend(req, { caseId = "" } = {}) {
  const sent = req.confirmed === true;
  return {
    run_id: String(req.run_id || "mock-run"),
    status: "done",
    case_id: caseId,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: sent
      ? "Simulated send for " + caseId + " - no email left this tab"
      : "Kept as draft for " + caseId + " (not sent)",
    elapsed_ms: 1,
    steps: [{ index: 1, label: sent ? "Confirmed by user (simulated send)" : "Send cancelled -> draft only", status: "done" }],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

/** Local stand-in for POST /api/v1/undo on a simulated run. */
export function mockUndo(req, { caseId = "" } = {}) {
  return {
    run_id: "mock-undo",
    status: "undone",
    case_id: caseId,
    executor_mode: "mock",
    mock_mode: true,
    receipt_text: "Reverted " + caseId,
    elapsed_ms: 1,
    steps: [{ index: 1, label: "Restore pre-run values", status: "done" }],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

export const DEFAULT_ACTION_TIMEOUT_MS = 60000;

/** A receipt for an action whose outcome we do not know. Never claims success, never replays. */
export function failedReceipt(caseId, err, timeoutMs) {
  const timedOut = Boolean(err && (err.name === "AbortError" || /abort/i.test(String(err.message || err))));
  return {
    run_id: "failed",
    status: "failed",
    case_id: String(caseId || ""),
    executor_mode: "browser",
    mock_mode: false,
    receipt_text: timedOut
      ? "No answer from Pip API within " + Math.round(timeoutMs / 1000) + " s - outcome unknown, nothing was replayed. Check the desk before retrying."
      : "Pip API request failed - outcome unknown, nothing was replayed. Check the desk before retrying.",
    elapsed_ms: 0,
    steps: [],
    mid_run_question: null,
    confirm_send_prompt: null,
    undo_token: null,
    trace_id: null,
  };
}

export function createPipClient({
  baseUrl = DEFAULT_BASE_URL,
  fetchImpl = globalThis.fetch,
  mockMode = true,
  timeoutMs = 2500,
  actionTimeoutMs = DEFAULT_ACTION_TIMEOUT_MS,
} = {}) {
  // Keep the launcher-supplied API location exactly (only a trailing slash is dropped).
  const base = String(baseUrl == null ? DEFAULT_BASE_URL : baseUrl).replace(/\/+$/, "");
  async function post(path, body, ms) {
    if (typeof fetchImpl !== "function") throw new Error("fetch unavailable");
    const ctl = typeof AbortController === "function" ? new AbortController() : null;
    const timer = ctl ? setTimeout(() => ctl.abort(), ms) : null;
    try {
      const res = await fetchImpl(base + path, {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
        signal: ctl ? ctl.signal : undefined,
      });
      if (!res.ok) throw new Error("HTTP " + res.status);
      return await res.json();
    } finally {
      if (timer) clearTimeout(timer);
    }
  }

  async function action(path, body, caseId, simulated, mock) {
    if (simulated) return { receipt: mock(), source: "mock-fallback" };
    try {
      const receipt = await post(path, body, actionTimeoutMs);
      if (!isValidReceipt(receipt)) throw new Error("invalid ExecutionReceipt");
      if (receipt.status !== "failed" && ((caseId && receipt.case_id !== caseId) ||
          (body.run_id && receipt.run_id !== body.run_id))) throw new Error("receipt does not match the action");
      return { receipt, source: "backend" };
    } catch (err) {
      return { receipt: failedReceipt(caseId, err, actionTimeoutMs), source: "error", error: String((err && err.message) || err) };
    }
  }

  const mockStore = OfflineRules.createRoutineStore();
  let routinesSource = null;
  /** Best-effort GET/POST for outcome, routines, learned: never throws in mockMode, never replays an action. */
  async function soft(path, body, method = "POST") {
    if (typeof fetchImpl === "function") {
      const ctl = typeof AbortController === "function" ? new AbortController() : null;
      const timer = ctl ? setTimeout(() => ctl.abort(), timeoutMs) : null;
      try {
        const res = await fetchImpl(base + path, {
          method, headers: { "Content-Type": "application/json" }, ...(method === "POST" ? { body: JSON.stringify(body) } : {}),
          signal: ctl ? ctl.signal : undefined,
        });
        if (!res.ok) throw new Error("HTTP " + res.status);
        return { data: await res.json(), source: "backend" };
      } catch (err) {
        if (!mockMode) throw err;
      } finally {
        if (timer) clearTimeout(timer);
      }
    } else if (!mockMode) throw new Error("fetch unavailable");
    return { data: mockStore.handle(path, body), source: "mock-fallback" };
  }

  return {
    mockMode,
    baseUrl: base,
    mockStore,
    postOutcome: async (body) => (await soft("/api/v1/outcome", body)).data,
    async getRoutines() { const r = await soft("/api/v1/routines", null, "GET"); routinesSource = r.source; return { items: r.data, source: r.source === "backend" ? "live" : "mock" }; },
    async getLearned() { const r = await soft("/api/v1/learned", null, "GET"); return { items: r.data, source: r.source === "backend" ? "live" : "mock" }; },
    /** The contract has no delete endpoint yet (engine has delete_routine, PR #54): only the offline mock can delete. */
    async deleteRoutine(routineId) {
      return routinesSource === "mock-fallback" ? { ok: Boolean(mockStore.deleteRoutine(routineId)), source: "mock" } : { ok: false, reason: "no_endpoint" };
    },
    async postNotice(event) {
      try {
        const proposal = await post("/api/v1/notice", event, timeoutMs);
        if (!isValidProposal(proposal)) throw new Error("invalid Proposal");
        return { proposal, source: "backend" };
      } catch (err) {
        if (mockMode) return { proposal: mockNotice(event), source: "mock-fallback", error: String(err.message || err) };
        return { proposal: silentProposal(event, "backend_unreachable"), source: "error", error: String(err.message || err) };
      }
    },
    /** opts.simulated: the proposal came from the local mock, so the run is simulated locally. */
    postExecute(request, { simulated = false } = {}) {
      return action("/api/v1/execute", request, request.case_id, simulated, () => mockExecute(request));
    },
    postConfirmSend(request, { simulated = false, caseId = "" } = {}) {
      return action("/api/v1/confirm-send", request, caseId, simulated, () => mockConfirmSend(request, { caseId }));
    },
    postUndo(request, { simulated = false, caseId = "" } = {}) {
      return action("/api/v1/undo", request, caseId, simulated, () => mockUndo(request, { caseId }));
    },
  };
}
