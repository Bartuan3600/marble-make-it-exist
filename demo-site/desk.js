import { createNoticeDetector, TYPING_HOLD_MS, MIN_IDLE_MS } from "../browser/notice.js";
import { createGhostSession } from "../browser/ghost-overlay.js";
import { createMockBackend } from "../desktop/mock-backend.mjs";
import { buildExecutionRequest, pillView } from "../desktop/pill-state.mjs";
import { keyToAction } from "../desktop/keys.mjs";
import { mountLivePip } from "../desktop/pip-live.mjs";

const $ = id => document.getElementById(id);
const root = document.documentElement;
// #20 uses a canvas in #pill. #26 marks its watch and dock with data-pip-ui.
const foreign = "#pill > canvas#peek, #pill > #offer, [data-pip-ui], #pip-browser-root, #pip-pill, #pip-watch, .pip-watch, .pip-dock, .pip-pill, .pip-root, [data-pip-surface=extension], #pip-extension-root";
const invoices = INVOICES;
const formats = new Intl.DateTimeFormat("en-GB", {weekday:"short", day:"numeric", month:"short", year:"numeric", timeZone:"UTC"});
const fields = {
  date: {key:"followup-date", label:"Follow-up date", save:"Save follow-up", action:"schedule_followup"},
  body: {key:"reminder-draft", label:"Reminder draft", save:"Save draft", action:"draft_reminder"},
};
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
const say = text => { $("announce").textContent = text; };
const show = (el, visible) => { el.hidden = !visible; };
// Pip is alive everywhere: the real German Shepherd mascot and its 60 fps spring engine (desktop/pip-ui.mjs), rescoped to .dpip so the
// desk keeps sole ownership of .pip-dock. Mood names keep the old call sites: waving = dozing while Watch is off, curious = Lupe, working = Brille, happy = hop.
const MOODS = {header:"idle", waving:"sleeping", curious:"peek", working:"working", happy:"done"};
const pips = new Map();
function face(el, mood) {
  mood = MOODS[mood] || mood;
  let p = pips.get(el);
  if (!p) {
    p = mountLivePip(el, {state:mood, watching:true, restOnSleep:true, dockClass:"dpip" + (el.dataset.size === "mini" ? " dpip-mini" : "")});
    pips.set(el, p);
    if (el.dataset.size === "scene") fit(el, p.dock);
    return p;
  }
  const was = p.dock.dataset.mascot;
  p.state(mood);
  if (mood === "done" && was !== "done" && el.dataset.size !== "mini") p.salto();
  return p;
}
// The big scene Pip fills its slot: scale the 56 px mascot to the slot width (kept in sync on resize).
function fit(host, dock) {
  const apply = () => {
    const k = Math.max(0.5, host.clientWidth / 56);
    dock.style.transform = "scale(" + k.toFixed(3) + ")";
    host.style.height = Math.round(56 * k) + "px";
  };
  apply();
  if (typeof ResizeObserver === "function") new ResizeObserver(apply).observe(host);
}

if (!root.hasAttribute("data-demo-mounted")) {
  root.setAttribute("data-demo-mounted", "");
  start();
}

function start() {
  function standDown() {
    for (const p of pips.values()) p.remove();
    pips.clear();
    $("dbar")?.remove();
    // Scope to this desk. Another owner can use the same short IDs.
    for (const button of document.querySelectorAll(".wrap button")) button.disabled = true;
    document.querySelector(".wrap .desk").hidden = true;
    document.querySelector(".intro #watchStatus").textContent = "Demo paused";
    document.querySelector(".intro #subtitle").textContent = "Another Pip is already here. Open this demo in a separate tab without it.";
  }
  if (root.dataset.pipSurface !== "demo-site" || document.querySelector(foreign)) return standDown();
  const dock = $("dockTemplate").content.firstElementChild.cloneNode(true);
  dock.hidden = true;
  let owns = true;
  $("editor").before(dock);
  document.querySelectorAll("[data-face]").forEach(el => { if (el.id !== "buddy") face(el, el.dataset.face); });
  let wasWatching = false;

  let rows, current, detector, mock, proposal, ghost, busy, pending;
  let generation = 0, guided = false, resumeTimer, composing = false, beforeReview;
  const editing = () => composing || document.activeElement?.matches("textarea, input, [contenteditable=true]");
  const muted = () => detector.wavedOffCases().includes(current.id);
  const watching = () => owns && detector.isWatching();
  const stillHere = (ticket, id) => generation === ticket && current.id === id && owns;
  const report = text => { $("notice").textContent = text; };
  const collision = () => root.dataset.pipSurface !== "demo-site" ||
    [...document.querySelectorAll(foreign)].some(el => !dock.contains(el));
  const resolved = row => row.saved?.verified && row.saved.receipt.status === "done";

  function placePill() {
    if (dock.hidden) return;
    dock.classList.remove("inline");
    // Keep every control reachable, including in the guided view on short screens.
    if ($("case").getBoundingClientRect().bottom + 8 > dock.getBoundingClientRect().top) {
      dock.classList.add("inline");
    }
  }
  window.addEventListener("resize", placePill);

  function reset() {
    cancel();
    composing = false;
    detector?.destroy();
    mock = createMockBackend();
    detector = createNoticeDetector({
      getSnapshot: () => ({
        caseId: current.id, caseTitle: current.name,
        visibleText: $("msg").textContent, replyVisible: current.read && !$("msg").hidden,
      }),
      send: recall,
      onSuppressed(reason) {
        if (reason === "user_typing" || reason === "idle_below_threshold") resumeLater();
      },
    });
    rows = invoices.map((row, i) => ({
      ...row, symbol: i ? "alder" : "fern", amount: i ? "€1,200.00" : "€2,480.00",
      due: i ? "24 Nov" : "30 Nov", field: "date", date: "", body: "", read: false, saved: null,
    }));
    current = rows[0];
    guided = false;
    $("queue").replaceChildren(...rows.map(row => {
      const button = document.createElement("button");
      button.className = "account";
      button.innerHTML = '<span class="logo"><svg><use href="#' + row.symbol + '"/></svg></span>' +
        '<span class="accountText"><strong></strong><small></small></span><i></i>';
      button.dataset.id = row.id;
      button.dataset.logo = row.symbol;
      button.querySelector("strong").textContent = row.name;
      button.onclick = () => switchTo(row);
      return button;
    }));
    paint();
    window.scrollTo(0, 0);
  }

  function cancel() {
    if (current?.saved && !current.saved.verified) current.saved = null;
    generation++;
    clearTimeout(resumeTimer);
    detector?.onCaseChange();
    detector?.setOfferActive(null);
    ghost?.dismiss();
    ghost = proposal = pending = null;
    beforeReview = "";
    busy = false;
    dock.hidden = true;
    if (current && !current.saved) {
      $("date").value = current.date;
      $("body").value = current.body;
    }
  }

  function switchTo(row) {
    if (row === current || !owns) return;
    cancel();
    current = row;
    current.read = false;
    paint();
  }

  function setWatch() {
    if (!owns || collision()) return;
    cancel();
    detector.setWatching(!watching());
    paint();
    arm();
  }

  function arm() {
    if (watching() && current.read && !current.saved && !proposal && !busy && !editing() &&
        !muted() && !document.hidden) detector.onReplyRead();
  }

  function resumeLater() {
    clearTimeout(resumeTimer);
    if (watching() && current.read && !current.saved && !proposal && !busy) {
      resumeTimer = setTimeout(arm, TYPING_HOLD_MS - MIN_IDLE_MS + 30);
    }
  }

  // Every new interaction invalidates a delayed response, even on the same case.
  async function recall(event) {
    if (editing() || !watching() || busy || document.hidden) return;
    const ticket = generation;
    pending = event.case_id;
    const p = mock.handle("/api/v1/notice", event);
    await wait(180);
    if (!stillHere(ticket, event.case_id)) return;
    pending = null;
    if (!watching() || editing() || busy || muted() || document.hidden || collision() ||
        proposal || p.decision !== "offer" || p.case_id !== current.id ||
        p.evidence_quote !== $("msg").textContent) return;
    proposal = p;
    detector.setOfferActive(current.id);
    const view = pillView({mode:"offer", proposal, simulated:true});
    dock.dataset.mascot = view.mascot;
    $("offer").querySelector(".pip-text").textContent = view.text;
    $("offer").querySelector(".pip-badge").textContent = view.badge;
    face($("buddy"), "curious");
    show($("offer"), true);
    show($("wave"), true);
    show($("progress"), false);
    show(dock, true);
    say("Pip suggests " + view.text + " Review or dismiss.");
    guide();
    placePill();
  }

  function dismiss() {
    if ((!proposal && !pending && !current.read) || busy || current.saved || !watching()) return;
    detector.waveOff(current.id);
    cancel();
    paint();
    report("Pip will stay quiet for " + current.id + " until reset.");
    $("read").focus({preventScroll:true});
  }

  function review() {
    if (!proposal || busy || ghost || collision()) return;
    const field = Object.keys(fields).find(f => fields[f].key === proposal.ghost_fields[0]?.field_id);
    if (!field || fields[field].action !== proposal.action_type) return;
    current.field = field;
    paintField();
    beforeReview = $(field).value;
    ghost = createGhostSession(document, proposal);
    ghost.open();
    dock.hidden = true;
    $("msg").classList.add("cited");
    $("why").textContent = proposal.why.split(" (confirm")[0].replace(" -> ", " → ");
    $("source").textContent = proposal.source_summary.split(" · ")[0] + " · See highlighted reply";
    show($("explanation"), true);
    updateSave();
    guide();
    say("Review " + fields[field].label + ". Edit before saving.");
    $("action").scrollIntoView({block:"nearest"});
    // Let touch users read the full suggestion before opening a soft keyboard.
    if (matchMedia("(pointer:fine)").matches) $(field).focus({preventScroll:true});
  }

  function paint() {
    $("count").textContent = rows.filter(r => !resolved(r)).length;
    [...$("queue").children].forEach((button, i) => {
      const row = rows[i];
      button.setAttribute("aria-pressed", row === current);
      button.dataset.done = !!resolved(row);
      button.querySelector("small").textContent = row.id + (row.saved ? row.saved.field === "body" ? " · Draft" : " · Scheduled" : "");
      button.disabled = !owns;
    });
    $("number").textContent = current.id;
    $("heading").textContent = current.name;
    $("amount").textContent = current.amount;
    $("due").textContent = "Due " + current.due + " 2026";
    $("from").textContent = "From " + current.name;
    $("msg").textContent = current.read ? current.reply : "";
    $("msg").classList.remove("cited");
    show($("msg"), current.read);
    $("read").setAttribute("aria-expanded", current.read);
    $("read").disabled = !owns;
    $("read").classList.toggle("primary", watching() && !current.read && !current.saved);
    $("read").firstChild.data = current.read ? "Hide reply" : "Read latest reply";
    $("watch").setAttribute("aria-checked", watching());
    $("watch").setAttribute("aria-label", watching() ? "Turn off Watch" : "Turn on Watch");
    $("switchText").textContent = watching() ? "Turn off Watch" : "Turn on Watch";
    $("watchStatus").textContent = watching() ? "Watch is on · Desk only" : "Watch is off";
    $("subtitle").textContent = watching()
      ? "Read a reply, then pause. Pip waits while you type."
      : "Pip turns a customer reply into a follow-up date or a draft you can edit.";
    face($("pet"), current.saved ? "happy" : watching() ? "curious" : "waving");
    paintBar();
    root.classList.toggle("watching", watching());
    show($("explanation"), false);
    $("date").value = current.date;
    $("body").value = current.body;
    paintField();
    paintResult();
    guide();
    report(muted() ? "Pip is muted for this invoice until reset." : "");
  }

  // The status bar docked at the bottom: Pip + a warm pill with the same Watch toggle. It steps aside while an offer is showing.
  function paintBar() {
    const on = watching();
    const bar = $("barPip");
    const p = face(bar, on ? (current.saved ? "happy" : busy ? "working" : current.read || proposal ? "curious" : "header") : "waving");
    if (on !== wasWatching) { wasWatching = on; p.watch(on); pips.get($("pet"))?.watch(on); }
    $("barText").textContent = !on ? "Pip is asleep" : current.saved ? "Saved · " + current.id : busy ? "Pip is working…" : current.read ? "Pip is looking…" : "Pip is watching";
    $("barToggle").setAttribute("aria-pressed", on);
    $("barToggle").setAttribute("aria-label", on ? "Pip status bar: turn off Watch" : "Pip status bar: turn on Watch");
    $("barToggle").disabled = !owns;
  }

  function paintField() {
    const field = current.field;
    for (const button of $("tabs").children) {
      const on = button.dataset.field === field;
      button.setAttribute("aria-pressed", on);
      button.disabled = busy || !owns;
      $(button.dataset.field).disabled = !on || !owns;
      show($(button.dataset.field), on);
    }
    $("fieldLabel").htmlFor = field;
    $("fieldLabel").textContent = fields[field].label;
    $("save").textContent = fields[field].save;
    $("action").classList.toggle("draft", field === "body");
    updateSave();
  }

  function updateSave() {
    const input = $(current.field);
    show($("ghostLabel"), !!ghost);
    $("ghostLabel").textContent = input.dataset.pipGhost ? "Pip suggestion · Editable" : "Your edit";
    $("save").disabled = !owns || busy || !input.value.trim() || !input.validity.valid;
    for (const f of Object.keys(fields)) $(f).readOnly = busy;
    $("dismiss").disabled = busy;
    $("read").disabled = !owns || busy;
  }

  function paintResult() {
    const saved = current.saved;
    show($("result"), !!saved);
    show($("editor"), !saved);
    $("status").textContent = !saved ? "Overdue" : saved.field === "body" ? "Draft" : "Scheduled";
    $("status").classList.toggle("complete", !!saved);
    if (!saved) {
      for (const id of ["receiptId","savedValue","proof","outcome"]) $(id).textContent = "";
      return;
    }
    const draft = saved.field === "body";
    const gate = saved.receipt.status === "awaiting_send_confirmation";
    $("outcome").textContent = !saved.verified ? "Verifying changes…" : gate ? "Draft saved · Review required" : draft ? "Draft kept · Nothing sent" : "Follow-up saved";
    $("savedValue").textContent = draft ? saved.value : formats.format(new Date(saved.value)) + " · " + saved.value;
    $("receiptId").textContent = current.id + " / " + saved.receipt.run_id;
    $("proof").textContent = saved.verified
      ? "Verified against the saved " + (draft ? "draft. No email will be sent." : "date in this desk.")
      : "Checking the saved " + (draft ? "draft…" : "date…");
    show($("keep"), gate);
    show($("next"), !gate && rows.some(r => !r.saved));
    $("keep").disabled = $("undo").disabled = $("next").disabled = busy || !owns;
  }

  function progress(step, label) {
    if (!watching() || !proposal) return;
    const v = pillView({mode:"running", proposal, simulated:true, progress:{step, total:3, label}});
    dock.dataset.mascot = v.mascot;
    face($("buddy"), "working");
    show($("offer"), false);
    show($("wave"), false);
    show($("progress"), true);
    $("progress").querySelector("span").textContent = v.badge + " · " + step + "/3 · " + v.sub;
    $("progress").querySelector("progress").value = step;
    show(dock, true);
  }

  async function save(event) {
    event.preventDefault();
    if (busy || !owns || collision() || current.saved || $("save").disabled || composing) return;
    const field = current.field;
    const {action, key} = fields[field];
    const value = $(field).value;
    if (!value.trim() || !$(field).validity.valid) return;
    const id = current.id;
    const ticket = ++generation;
    pending = null;
    busy = true;
    detector.onCaseChange();
    clearTimeout(resumeTimer);
    const req = ghost ? buildExecutionRequest(proposal) : {
      case_id:id, proposal_id:"manual-" + id, action_type:action, workflow_id:"invoice-follow-up",
    };
    req.edited_values = ghost ? ghost.accept() : {[key]: value};
    ghost = null;
    if (req.edited_values[key] !== value) return failed();
    paintField();
    $("save").textContent = "Saving…";
    report("");
    progress(1, "Checking field");
    await wait(370);
    if (!stillHere(ticket, id)) return;
    if ($(field).value !== value) return failed();
    progress(2, field === "date" ? "Saving follow-up" : "Saving draft");
    await wait(420);
    if (!stillHere(ticket, id)) return;
    // Commit once, read back the desk's rendered data, and only then report success.
    const receipt = mock.handle("/api/v1/execute", req);
    const draft = field === "body";
    if (receipt.case_id !== id || !receipt.undo_token || receipt.executor_mode !== "mock" ||
        receipt.status !== (draft ? "awaiting_send_confirmation" : "done")) return failed();
    current.saved = {receipt, field, value, previous:beforeReview, verified:false};
    paintResult();
    progress(3, "Verifying receipt");
    await wait(380);
    if (!stillHere(ticket, id)) return;
    const visibleValue = $("savedValue").textContent;
    if ($("result").hidden || $("number").textContent !== id ||
        $("receiptId").textContent !== id + " / " + receipt.run_id ||
        !(draft ? visibleValue === value : visibleValue.endsWith(" · " + value) && receipt.receipt_text.includes(value))) return failed();
    current.saved.verified = true;
    cancel();
    paint();
    say($("outcome").textContent + ". " + $("proof").textContent);
    $("result").scrollIntoView({block:"nearest"});
  }

  function failed() {
    current.saved = null;
    cancel();
    paint();
    report("Couldn’t verify this change. Nothing was kept. Please try again.");
  }

  function confirmDraft() {
    const saved = current.saved;
    if (!owns || collision() || busy || saved?.receipt.status !== "awaiting_send_confirmation") return;
    // The local mock only receives the keep-draft branch. No send control or transport.
    const next = mock.handle("/api/v1/confirm-send", {run_id:saved.receipt.run_id, confirmed:false});
    if (next.status !== "done" || next.case_id !== current.id || next.undo_token !== saved.receipt.undo_token) return failed();
    saved.receipt = next;
    paint();
    say($("outcome").textContent);
  }

  function undo() {
    const saved = current.saved;
    if (!owns || collision() || busy || !saved) return;
    const result = mock.handle("/api/v1/undo", {undo_token:saved.receipt.undo_token});
    if (result.status !== "undone" || result.case_id !== current.id || result.run_id !== saved.receipt.run_id) {
      report("Unable to undo this change.");
      return;
    }
    current.saved = null;
    current[saved.field] = saved.previous;
    current.read = false;
    cancel();
    paint();
    report("Undone · " + current.id + " is open again.");
  }

  function guide() {
    $("guide").setAttribute("aria-pressed", guided);
    show($("hint"), guided);
    if (!guided) return;
    let [step, text] = !watching() ? [1, "Turn on Watch. It only watches this simulated desk."]
      : current.saved?.receipt.status === "awaiting_send_confirmation" ? [4, "Review the draft and confirm you want to keep it. Nothing leaves the page."]
      : current.saved ? [4, rows.some(r => !r.saved) ? "Check the receipt. Try Undo or open the other invoice." : "Both receipts are ready. Undo either change or reset to try again."]
      : muted() ? [2, "Pip is quiet for this invoice. Try the other one, or reset."]
      : ghost ? [3, "Edit the suggested field if you like, then save it."]
      : proposal ? [3, "Select Review to see the exact reply behind Pip’s suggestion."]
      : current.read ? [2, "Pause for a moment. Pip waits while you type and offers help when you leave the field."]
      : [2, "Read the latest reply. Try typing a reminder before you pause to see Pip stay quiet."];
    $("step").textContent = step + " / 4";
    $("tip").textContent = text;
  }

  function activity(event) {
    if (!owns || busy || !watching() || ghost || current.saved) return;
    if (pending) {
      generation++;
      pending = null;
      arm();
    }
    const typing = event.type === "input" || event.type === "compositionstart" ||
      (event.type === "keydown" && editing());
    if (typing || (event.type === "focusin" && editing())) {
      if (proposal) cancel();
      detector.noteActivity({typing:true});
      guide();
    } else detector.noteActivity();
  }

  $("action").onsubmit = save;
  $("reset").onclick = reset;
  $("watch").onclick = setWatch;
  $("barToggle").onclick = setWatch;
  $("guide").onclick = $("endGuide").onclick = () => { guided = !guided; guide(); placePill(); };
  $("read").onclick = () => {
    cancel();
    current.read = !current.read;
    paint();
    if (current.read && !current.saved) $("tabs").scrollIntoView({block:"nearest"});
    arm();
  };
  $("next").onclick = () => switchTo(rows.find(row => !row.saved) || current);
  $("keep").onclick = confirmDraft;
  $("undo").onclick = undo;
  $("dismiss").onclick = dismiss;
  $("offer").onclick = review;
  $("wave").onclick = dismiss;
  $("buddy").onclick = review;
  for (const button of $("tabs").children) {
    button.onclick = () => {
      if (current.field === button.dataset.field || busy) return;
      if (ghost) dismiss();
      current.field = button.dataset.field;
      paintField();
    };
  }
  // Bubble after the shared ghost listener has marked the first edit as the user's.
  $("action").oninput = ({target}) => {
    if (busy || !owns || target !== $(current.field)) return;
    current[current.field] = target.value;
    updateSave();
  };
  for (const f of Object.keys(fields)) $(f).onblur = resumeLater;
  document.addEventListener("compositionstart", () => { composing = true; });
  document.addEventListener("compositionend", () => { composing = false; });
  document.addEventListener("keydown", event => {
    if (event.target === $("date") && event.key === "Enter") event.preventDefault();
    if (!owns || busy || event.isComposing || event.repeat || composing || !watching()) return;
    const command = keyToAction(event, {mode:"offer"});
    if (command === "wave_off" && current.read && !current.saved && (!editing() || ghost)) {
      event.preventDefault();
      dismiss();
    } else if (command === "details" && proposal && !ghost && !editing()) {
      event.preventDefault();
      review();
    }
  });
  for (const type of ["input","keydown","focusin","compositionstart","pointerdown","wheel"]) {
    document.addEventListener(type, activity, {passive:true});
  }
  document.addEventListener("visibilitychange", () => {
    if (!ghost && !busy && !current.saved) {
      if (document.hidden) cancel();
      else arm();
    }
  });
  reset();
  const guard = new MutationObserver(() => {
    if (!collision()) return;
    guard.disconnect();
    owns = false;
    cancel();
    detector.destroy();
    dock.remove();
    standDown();
  });
  guard.observe(root, {subtree:true, childList:true, attributes:true, attributeFilter:["data-pip-ui","data-pip-surface","class","id"]});
}
