import { createNoticeDetector, MIN_IDLE_MS } from "/browser/notice.js";
import { createGhostSession, findGhostElement } from "/browser/ghost-overlay.js";
import { buildExecutionRequest, shortPill } from "/desktop/pill-state.mjs";
import { buildMascot } from "/desktop/pip-ui.mjs";
import { attachLivePip, mountLivePip } from "/desktop/pip-live.mjs";

const $ = id => document.getElementById(id);
const sessionId = crypto.randomUUID();
const frame = () => $(purchase ? "purchase" : "invoice");
const desk = () => frame().contentDocument;
const field = id => desk().getElementById(id);
const purchaseId = new URLSearchParams(location.search).get("case") === "P-105" ? "P-105" : "P-104";
const caseId = () => purchase ? field("item")?.textContent.split(" · ")[0] : field("heading")?.textContent.split(" / ")[1];
let watching = false, purchase = false, stage = "idle", generation = 0;
let expiry, proposal, snapshot, ghost, mode, lastFrame, lastRevision;
let draftCorrection = null;
let receiptNote = "";

// German Shepherd Pip (Soft Ambient Variant 4): the real animated mascot from desktop/pip-ui.mjs with its 60 fps spring motion
// (mouse eye-tracking, Jump-Flip Salto when Watch turns on or Pip finishes, Lupe while Pip looks, Brille while it works, breathing, ear twitch).
// sprite(id, pose) keeps the old call sites: the pose picks the mascot state, the Pip itself stays alive and never redraws.
const MOOD = { sleeping: "sleeping", header: "idle", curious: "peek", thinking: "asking", working: "working", handup: "asking", happy: "done" };
const pips = {};
function sprite(id, pose) {
  const host = $(id), mood = MOOD[pose] || "idle";
  if (!host) return;
  if (!pips[id]) {
    pips[id] = mountLivePip(host, { state: mood, watching: true, restOnSleep: true, className: id === "logo" ? "pip-mini" : "", label: "Pip, the German Shepherd" });
    return;
  }
  const was = pips[id].dock.dataset.mascot;
  pips[id].state(mood);
  if (mood === "done" && was !== "done") pips[id].salto(); // Pip finished something: hop
}

// The floating offer pill is the Soft Ambient bar with its own live Pip (Lupe while it offers help).
const pillRow = $("pill").querySelector(".pip-row");
const pillMascot = buildMascot(document);
pillMascot.id = "peek";
pillRow.prepend(pillMascot);
const pillLive = attachLivePip({ dock: $("pill"), row: pillRow, mascot: pillMascot, watching: false, restOnSleep: true });
// The bar never disappears: it is a calm ambient status (Watch off · asleep / Watching · ready) and expands into the offer when one arrives.
function syncPill() {
  const offer = stage === "offer", sleepy = !watching;
  $("offer").hidden = $("dismiss").hidden = !offer;
  $("ambient").hidden = offer;
  const text = !watching ? "Watch off · Pip is asleep"
    : stage === "idle" ? "Watching · ready"
    : stage === "preview" ? "Reviewing the suggestion · Esc to dismiss"
    : stage === "receipt" ? receiptNote
    : stage === "ask" ? WAITING
    : "Pip is working…";
  if (!offer) $("ambient").textContent = text;
  const mood = sleepy ? "sleeping" : offer ? "peek" : stage === "idle" ? "idle" : stage === "preview" ? "peek"
    : stage === "receipt" ? (receiptNote === WAITING ? "asking" : "done") : stage === "ask" ? "asking" : "working";
  const was = $("pill").dataset.mascot;
  pillLive.state(mood);
  if (mood === "done" && was !== "done") pillLive.salto();
  $("pill").dataset.state = offer ? "offer" : "ambient";
  pillLive.invalidate();
}
const WAITING = "Waiting for your choice";
function setStage(next) { stage = next; syncPill(); }

async function api(path, body) {
  const response = await fetch("/api/v1/" + path, body === undefined ? {} : {
    method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  const result = await response.json();
  if (!response.ok) throw new Error(result.error || "Pip is unavailable.");
  return result;
}

function element(tag, text) {
  const el = document.createElement(tag);
  el.textContent = text;
  return el;
}

function panel(pose, title, copy, options = [], quote = "") {
  sprite("pet", pose);
  const el = $("panel");
  el.replaceChildren(element("h2", title));
  if (quote) el.append(element("blockquote", "“" + quote + "”"));
  if (copy) el.append(element("p", copy));
  if (options.length) {
    const buttons = element("div", "");
    buttons.className = "actions";
    options.forEach(([label, fn], i) => {
      const button = element("button", label);
      if (!i) button.className = "primary";
      button.onclick = fn;
      buttons.append(button);
    });
    el.append(buttons);
  }
  if (matchMedia("(max-width: 870px)").matches && stage !== "idle") {
    el.scrollIntoView({ block: "nearest" });
  }
}

function idle() {
  setStage("idle");
  if (!watching) {
    panel("sleeping", "Pip is asleep", "Turn on watching to let Pip notice a task in this practice desk. You decide what gets saved.");
  } else if (purchase) {
    panel("curious", "Review the request", "Check the budget and inspect the vendors. Pip will pause before routing this request.");
  } else {
    panel("header", "Ready when you are", "Open an invoice and read the latest reply. Pause briefly to let Pip suggest a next step.");
  }
}

// A blank edited reminder must not reach confirm-send: the failed receipt would cancel the run
// and hide Undo. Keep the saved draft, the confirmation choice and Undo exactly as they are.
function clearDraftCorrection() {
  draftCorrection?.remove();
  draftCorrection = null;
  try {
    const body = field("body");
    body?.removeAttribute("aria-invalid");
    if (body?.getAttribute("aria-describedby") === "draft-correction") body.removeAttribute("aria-describedby");
  } catch { /* The desk may be reloading. */ }
}

function showDraftCorrection(body) {
  const details = body.closest("details");
  if (details) details.open = true;
  if (!draftCorrection?.isConnected) {
    draftCorrection = element("p", "Write a reminder before keeping or sending this draft. Your saved draft and Undo stay available.");
    draftCorrection.id = "draft-correction";
    draftCorrection.className = "draft-correction";
    draftCorrection.setAttribute("role", "status");
    const actions = $("panel").querySelector(".actions");
    if (actions) actions.before(draftCorrection);
    else $("panel").append(draftCorrection);
  }
  body.setAttribute("aria-invalid", "true");
  body.focus();
}

function clearPreview() {
  ghost?.session.dismiss();
  ghost = null;
}

function reset(waveOff = false) {
  generation++;
  detector.onCaseChange();
  detector.setOfferActive(null);
  clearTimeout(expiry);
  if (proposal) {
    if (waveOff) detector.waveOff(proposal.case_id);
    api("cancel", { proposal_id: proposal.proposal_id }).catch(() => {});
  }
  clearPreview();
  clearDraftCorrection();
  proposal = null;
  $("monitor").hidden = true;
  idle();
}

function fail(error) {
  reset();
  panel("handup", "Stopped", error.message + " Reopen the case to try again.");
}

function switchDesk(next) {
  if (purchase === next) return;
  reset();
  purchase = next;
  $("invoice").hidden = purchase;
  $("purchase").hidden = !purchase;
  $("invoices").setAttribute("aria-pressed", String(!purchase));
  $("purchases").setAttribute("aria-pressed", String(purchase));
  $("next-case").hidden = !purchase;
  idle();
}

const detector = createNoticeDetector({
  sessionId,
  idleMs: MIN_IDLE_MS + 15,
  typingHoldMs: MIN_IDLE_MS,
  getSnapshot: () => ({
    caseId: caseId(),
    caseTitle: purchase ? field("item").innerText : field("heading").innerText.split(" / ")[0],
    visibleText: purchase ? field("request").innerText + " " + field("facts").innerText : field("msg").innerText,
    replyVisible: purchase ? !field("routes").firstElementChild.disabled : !field("msg").hidden,
  }),
  async send(event) {
    if (document.hidden || stage !== "idle") return;
    const version = ++generation;
    if (purchase) Object.assign(event, { workflow_hint: "purchase-routing", facts_visible: true, reply_visible: false });
    try {
      const next = await api("notice", event);
      if (version !== generation || caseId() !== event.case_id || next.decision === "stay_silent") return;
      proposal = next;
      setStage("offer");
      detector.setOfferActive(next.case_id);
      $("offer").textContent = purchase ? "Review " + next.case_id + "?" : shortPill(next.pill_text);
      expiry = setTimeout(() => {
        detector.startCooldown(next.case_id);
        reset();
      }, 15000);
    } catch (error) {
      if (version === generation) fail(error);
    }
  },
});

function preview() {
  if (stage !== "offer") return;
  clearTimeout(expiry);
  setStage("preview");
  if (!purchase) {
    const suggestion = proposal.ghost_fields[0];
    const input = findGhostElement(desk(), suggestion.field_id);
    if (!input) return fail(new Error("The requested form is unavailable."));
    snapshot = frame().contentWindow.snapshot();
    ghost = { input, details: input.closest("details"), session: createGhostSession(desk(), proposal) };
    ghost.session.open();
  }
  const action = purchase ? "Check request" : proposal.action_type === "draft_reminder" ? "Save draft" : "Save follow-up";
  panel("thinking", purchase ? "Check " + proposal.case_id + "?" : action + " for " + proposal.case_id + "?",
        purchase ? "I’ll verify the budget and vendors before asking which queue to use." : proposal.why,
        [[action, () => execute()], ["Dismiss", () => reset(true)]], proposal.evidence_quote);
  const source = element("p", proposal.source_summary.split(" · ")[0]);
  source.className = "fine";
  $("panel").append(source);
}

function showFrame(progress) {
  if (!progress?.label) return;
  lastRevision = progress.revision;
  $("step").textContent = progress.label;
  $("mode").textContent = progress.driver;
  const active = element("li", progress.label);
  active.setAttribute("aria-current", "step");
  $("live-steps")?.replaceChildren(...(progress.completed || []).map(label => element("li", label)), active);
  if (progress.image) {
    lastFrame = "data:image/png;base64," + progress.image;
    const img = $("screen");
    const target = $("target");
    target.style.visibility = "hidden";
    img.onload = () => {
      if (!progress.bounds) return;
      const [x, y, right, bottom] = progress.bounds;
      target.setAttribute("viewBox", `0 0 ${img.naturalWidth} ${img.naturalHeight}`);
      const rect = target.querySelector("rect");
      for (const [key, value] of Object.entries({ x, y, width: right - x, height: bottom - y })) {
        rect.setAttribute(key, value);
      }
      target.style.visibility = "visible";
    };
    img.src = lastFrame;
    $("frame").hidden = img.hidden = $("view").hidden = false;
  }
}

async function execute(answer) {
  if (!proposal || !["preview", "ask"].includes(stage)) return;
  if (caseId() !== proposal.case_id) return reset();
  const version = ++generation;
  const { proposal_id, case_id } = proposal;
  const edited_values = {};
  if (ghost) {
    if (!ghost.input.value.trim() || !ghost.input.checkValidity()) return ghost.input.focus();
    Object.assign(edited_values, ghost.session.values());
    clearPreview();
  }
  setStage("running");
  panel("working", "Working on " + case_id, "You can stop at any time.");
  const steps = element("ol", "");
  steps.id = "live-steps";
  $("panel").append(steps);
  $("monitor").hidden = mode === "mock";
  $("step").textContent = "Opening the practice desktop…";
  $("frame").hidden = $("screen").hidden = $("view").hidden = true;
  let timer, revision = answer ? lastRevision : null;
  $("target").style.visibility = "hidden";
  $("target").querySelector("rect").removeAttribute("width");
  const current = () => version === generation && stage === "running";
  async function poll() {
    let delay = 350;
    try {
      const progress = await api("progress/" + proposal_id + (revision ? "?since=" + revision : ""));
      if (current() && progress.revision) {
        revision = progress.revision;
        showFrame(progress);
        delay = 60;
      }
    } catch { /* The execute response remains authoritative. */ }
    if (current()) timer = setTimeout(poll, delay);
  }
  if (mode !== "mock") timer = setTimeout(poll, 150);
  try {
    const result = await api("execute", {
      ...buildExecutionRequest(proposal, { operatorAnswer: answer }),
      executor_mode: mode, edited_values, active_case_id: caseId(),
    });
    if (version !== generation) return;
    if (!result.mock_mode) {
      const last = await api("progress/" + proposal_id).catch(() => null);
      if (version !== generation) return;
      showFrame(last);
    }
    receipt(result, answer);
  } catch (error) {
    if (version === generation) fail(error);
  } finally { clearTimeout(timer); }
}

async function update(path, body) {
  if (stage === "updating") return;
  setStage("updating");
  const version = generation;
  try {
    const result = await api(path, body);
    if (version === generation) receipt(result);
  } catch (error) {
    if (version === generation) fail(error);
  }
}

function receipt(result, answer) {
  clearDraftCorrection();
  $("monitor").hidden = true;
  if (result.status === "failed") return fail(new Error(result.receipt_text));
  if (result.case_id !== caseId()) return reset();
  receiptNote = result.status === "awaiting_send_confirmation" ? WAITING
    : result.status === "undone" ? "Undone · previous values restored" : "Saved · all done";
  setStage("receipt");
  $("mode").textContent = result.driver;
  if (result.status === "needs_user_input") {
    setStage("ask");
    const choices = ["Vendor review", "Budget review", "Purchasing"].map(q => [q, () => execute(q)]);
    panel("handup", result.mid_run_question, "Choose a queue for this request only.",
          [...choices, ["Dismiss", () => reset(true)]], proposal.evidence_quote);
    return;
  }
  if (result.record) {
    const record = result.status === "undone" ? snapshot : result.record;
    frame().contentWindow.restore(result.case_id, record);
    field("draft").open = Boolean(record.body);
    field("follow").open = Boolean(record.date);
    field("notice").textContent = result.status === "undone" ? "Previous values restored." : "Saved locally.";
  } else if (purchase && answer) {
    const button = [...field("routes").children].find(b => b.textContent === answer);
    button?.click();
    if (field("receipt").textContent !== result.receipt_text) return fail(new Error("Receipt mismatch."));
  }
  const options = [];
  if (result.undo_token) options.push(["Undo", () => update("undo", { undo_token: result.undo_token })]);
  if (result.status === "awaiting_send_confirmation") {
    const choose = confirmed => {
      if (stage !== "receipt") return;
      const body = field("body");
      if (!body || !body.value.trim()) {
        if (body) showDraftCorrection(body);
        return;
      }
      clearDraftCorrection();
      update("confirm-send", {
        run_id: result.run_id, confirmed, edited_body: body.value,
      });
    };
    panel("handup", result.confirm_send_prompt, "Review or edit the draft in the invoice. No real email will leave this desk.",
          [["Confirm & Send", () => choose(true)], ["Keep draft", () => choose(false)], ...options]);
  } else {
    panel("happy", result.receipt_text, result.mock_mode ? "Offline practice complete." : "Practice desk updated.", options);
  }
  const steps = element("ol", "");
  for (const step of result.steps) if (step.status === "done") steps.append(element("li", step.label));
  $("panel").append(steps);
}

function shortcuts(event) {
  if (event.key === "Escape" && stage !== "idle" && !$("viewer").open) {
    event.preventDefault();
    reset(true);
  }
  if (event.altKey && event.key === "ArrowUp" && stage === "offer") {
    event.preventDefault();
    preview();
  }
}

function loadDesk(id) {
  const el = $(id);
  return new Promise(resolve => {
    el.onload = () => {
      const doc = el.contentDocument;
      const resize = new ResizeObserver(() => {
        if (!el.hidden) el.style.height = Math.max(510, doc.body.offsetHeight + 4) + "px";
      });
      resize.observe(doc.body);
      doc.addEventListener("keydown", shortcuts);
      doc.addEventListener("click", event => {
        if (el !== frame()) return;
        const target = event.target;
        if (target.closest("#queue, #reset")) reset();
        if (!event.isTrusted) return;
        if (stage === "preview" && ghost && target.closest("details") === ghost.details &&
            target.closest("#saveDraft, #saveDate")) {
          event.preventDefault();
          event.stopImmediatePropagation();
          execute();
        } else if (stage === "ask" && target.closest("#routes button")) {
          event.preventDefault();
          event.stopImmediatePropagation();
          execute(target.textContent);
        } else if (target.closest("#saveDraft, #saveDate, #routes")) reset();
      }, true);
      doc.addEventListener("click", event => {
        if (el !== frame() || !watching || stage !== "idle") return;
        if (event.target.closest("#read, #budget, #vendor")) detector.onReplyRead();
        else detector.noteActivity();
      });
      doc.addEventListener("input", event => {
        if (el !== frame()) return;
        if (ghost?.input === event.target || !watching) return;
        detector.noteActivity({ typing: true });
        if (draftCorrection && event.target.id === "body" && event.target.value.trim()) clearDraftCorrection();
        if (stage !== "receipt") reset();
      });
      resolve();
    };
    el.src = "/app/" + id + ".html" + (id === "purchase" ? "?case=" + purchaseId : "");
  });
}

$("watch").onclick = () => {
  watching = !watching;
  detector.setWatching(watching);
  $("watch").setAttribute("aria-checked", String(watching));
  $("watch").querySelector("b").textContent = watching ? "on" : "off";
  reset();
  pips.pet?.watch(watching);
  pillLive.watch(watching);
  syncPill(); // Watch ON: Jump-Flip Salto · Watch OFF: slow settle back to sleep
};
$("invoices").onclick = () => switchDesk(false);
$("purchases").onclick = () => switchDesk(true);
$("offer").onclick = preview;
$("dismiss").onclick = $("stop").onclick = () => reset(true);
$("restart").onclick = () => { reset(); location.reload(); };
$("next-case").onclick = () => {
  reset();
  location.search = purchaseId === "P-104" ? "?case=P-105" : "?case=P-104";
};
$("next-case").textContent = purchaseId === "P-104" ? "Try unseen P-105" : "Try P-104";
$("view").onclick = () => {
  $("viewer").querySelector("img").src = lastFrame;
  $("viewer").showModal();
};
document.addEventListener("keydown", shortcuts);
document.addEventListener("visibilitychange", () => {
  if (document.hidden && ["offer", "idle"].includes(stage)) reset();
});
window.addEventListener("pagehide", () => {
  if (proposal) fetch("/api/v1/cancel", { method: "POST", keepalive: true,
    headers: { "Content-Type": "application/json" }, body: JSON.stringify({ proposal_id: proposal.proposal_id }) });
});
// Brain mode: Offline rules (default) / Local LLM (Ollama) / Cloud OpenAI. Any failure here stays quiet:
// Pip keeps working with the offline rules.
const brainLabel = { mock: "Offline rules", local: "Local LLM", cloud: "Cloud OpenAI" };
function renderBrain(s) {
  const mode = s.mode, local = s.local || {}, active = s.active_model || "";
  const models = [...new Set([local.default_model, ...(local.models || []), mode === "local" ? active : null].filter(Boolean))];
  $("llm-mode").value = mode;
  $("llm-local").hidden = mode !== "local";
  $("llm-model").replaceChildren(...models.map(name => { const o = element("option", name); o.value = name; return o; }));
  if (mode === "local" && models.includes(active)) $("llm-model").value = active;
  $("brain-now").textContent = mode === "local" ? "Local · " + (active || local.default_model) : brainLabel[mode];
  const status = $("llm-status");
  if (mode === "local") {
    status.dataset.state = local.available ? "ready" : "offline";
    status.textContent = local.available ? "Ollama ready · " + active : "Ollama offline · rules fallback";
  } else if (mode === "cloud") {
    status.dataset.state = s.cloud_configured ? "ready" : "offline";
    status.textContent = s.cloud_configured ? "OpenAI key set · practice text goes to OpenAI" : "No OpenAI key · rules fallback";
  } else {
    status.dataset.state = "";
    status.textContent = "Deterministic rules, nothing leaves this computer.";
  }
}
async function brainRequest(path, body) {
  $("llm-mode").disabled = true;
  try { renderBrain(await api(path, body)); }
  catch { $("llm-status").dataset.state = "offline"; $("llm-status").textContent = "Brain unavailable · rules fallback"; }
  $("llm-mode").disabled = false;
}
$("llm-mode").onchange = () => brainRequest("llm/mode", { mode: $("llm-mode").value });
$("llm-model").onchange = () => brainRequest("llm/mode", { mode: "local", model: $("llm-model").value });
$("llm-refresh").onclick = () => brainRequest("llm/status");
brainRequest("llm/status");

sprite("logo", "header");
syncPill();
idle();
try {
  const [health] = await Promise.all([api("health"), loadDesk("invoice"), loadDesk("purchase")]);
  if (new URLSearchParams(location.search).has("case")) switchDesk(true);
  mode = health.capabilities.executor_mode;
  const live = health.capabilities.cua;
  if (mode === "cua" && live.openai_api_key_set) {
    $("privacy").textContent = live.live_llm_cua_ready
      ? "OpenAI receives practice replies and desktop screenshots. Use fictional data only."
      : "OpenAI receives practice replies. Use fictional data only.";
  }
  $("mode").textContent = mode === "mock" ? "Offline replay" : mode === "browser" ? "Chrome" :
    live.live_llm_cua_ready ? "Cua + OpenAI" : live.cua_ready ? "Cua · trace replay" : "Offline fallback";
  $("watch").disabled = false;
} catch (error) { fail(error); }
