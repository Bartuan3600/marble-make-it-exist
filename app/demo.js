import { createNoticeDetector, MIN_IDLE_MS } from "/browser/notice.js";
import { createGhostSession, findGhostElement } from "/browser/ghost-overlay.js";
import { buildExecutionRequest, shortPill } from "/desktop/pill-state.mjs";

const $ = id => document.getElementById(id);
const sessionId = crypto.randomUUID();
const frame = () => $(purchase ? "purchase" : "invoice");
const desk = () => frame().contentDocument;
const field = id => desk().getElementById(id);
const purchaseId = new URLSearchParams(location.search).get("case") === "P-105" ? "P-105" : "P-104";
const caseId = () => purchase ? field("item")?.textContent.split(" · ")[0] : field("heading")?.textContent.split(" / ")[1];
let watching = false, purchase = false, stage = "idle", generation = 0;
let expiry, proposal, snapshot, ghost, mode, lastFrame, lastRevision;

// German Shepherd Pip (Soft Ambient Variant 4): same shapes and palette as desktop/pip-ui.mjs, flat-filled so many can share a page.
function shepherdSvg(pose) {
  const ink = "#3b2d03", ochre = "#b08734", bronze = "#6b4e08", honey = "#f4d36b", brass = "#d9b04a";
  const earOut = "M3.5 19 C-0.5 9 1.5 -6 8.5 -20 C10.5 -22.5 13.5 -20 14.5 -17 C16.5 -9 21 -1.5 27 6.5 Z";
  const earIn = "M8.5 9 C6.5 0 8 -9 10.5 -14.5 C13 -8.5 17 -3 21 2.5 C17 4.5 12.5 7 8.5 9 Z";
  const droop = pose === "sleeping";
  const perk = pose === "happy" || pose === "curious" || pose === "thinking";
  const ear = (side) => {
    const flip = side === "r" ? "translate(56 0) scale(-1 1)" : "";
    const turn = droop ? (side === "r" ? "rotate(26 41 10) translate(0 3) scale(1 .82)" : "rotate(-26 15 10) translate(0 3) scale(1 .82)")
      : perk ? (side === "r" ? "rotate(9 41 10)" : "rotate(-9 15 10)") : "";
    return '<g transform="' + turn + '"><g transform="' + flip + '"><path d="' + earOut + '" fill="' + ochre + '" stroke="' + ink + '" stroke-width="2.4" stroke-linejoin="round"/><path d="' + earIn + '" fill="' + bronze + '"/><path d="M10.5 -4 C10.5 -8 11 -10.5 11.8 -12.5" fill="none" stroke="' + honey + '" stroke-width="1.3" stroke-linecap="round" opacity=".7"/></g></g>';
  };
  let eyes = '<circle cx="18" cy="20" r="3" fill="' + ink + '"/><circle cx="38" cy="20" r="3" fill="' + ink + '"/>';
  if (pose === "sleeping") eyes = '<path d="M14.5 21h7M34.5 21h7" stroke="' + ink + '" stroke-width="2.2" stroke-linecap="round"/>';
  if (pose === "happy") eyes = '<path d="M13.8 22.2a4.2 4.2 0 0 1 8.4 0M33.8 22.2a4.2 4.2 0 0 1 8.4 0" fill="none" stroke="' + ink + '" stroke-width="2.6" stroke-linecap="round"/>';
  if (pose === "thinking") eyes = '<circle cx="19.5" cy="18.5" r="3" fill="' + ink + '"/><circle cx="39.5" cy="18.5" r="3.4" fill="' + ink + '"/>';
  const nose = '<ellipse cx="28" cy="32.2" rx="5" ry="3.3" fill="' + ink + '"/>';
  const smile = pose === "happy" ? '<path d="M22.5 38.5q5.5 5.5 11 0" fill="none" stroke="' + ink + '" stroke-width="2" stroke-linecap="round"/>' : "";
  const lupe = '<line x1="44.5" y1="26.5" x2="53" y2="34.5" stroke="' + ink + '" stroke-width="5.2" stroke-linecap="round"/><line x1="44.5" y1="26.5" x2="53" y2="34.5" stroke="' + brass + '" stroke-width="2.6" stroke-linecap="round"/><circle cx="38" cy="20" r="9.6" fill="#fffdf7" fill-opacity=".38" stroke="' + ink + '" stroke-width="5"/><circle cx="38" cy="20" r="9.6" fill="none" stroke="' + brass + '" stroke-width="2.6"/><path d="M32.6 17.2A6.2 6.2 0 0 1 36.2 13.9" fill="none" stroke="#fff" stroke-width="1.5" stroke-linecap="round" opacity=".9"/>';
  const brille = '<path d="M10.6 19 3.8 16.6M45.4 19l6.8-2.4M25.6 19.4Q28 16.9 30.4 19.4" fill="none" stroke="' + ink + '" stroke-width="2" stroke-linecap="round"/><circle cx="18" cy="20" r="7.8" fill="#fffdf7" fill-opacity=".3" stroke="' + ink + '" stroke-width="2.2"/><circle cx="38" cy="20" r="7.8" fill="#fffdf7" fill-opacity=".3" stroke="' + ink + '" stroke-width="2.2"/><path d="M13.2 17.4A5.6 5.6 0 0 1 16.6 14.9M33.2 17.4A5.6 5.6 0 0 1 36.6 14.9" fill="none" stroke="#fff" stroke-width="1.4" stroke-linecap="round" opacity=".85"/>';
  const gear = pose === "curious" || pose === "thinking" ? lupe : pose === "working" ? brille : "";
  const spark = pose === "waving" ? '<path d="M50 6l4-5M53 15l6-1.5M48 -2l1-6" fill="none" stroke="' + honey + '" stroke-width="2.4" stroke-linecap="round"/>' : "";
  const tilt = pose === "curious" || pose === "thinking" ? "rotate(-7 28 46)" : pose === "handup" || pose === "waving" ? "rotate(6 28 46)" : "";
  return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="-3 -24 64 82" overflow="visible" aria-hidden="true" focusable="false"><g transform="' + tilt + '">' +
    ear("l") + ear("r") + '<circle cx="28" cy="28" r="26.75" fill="' + ochre + '" stroke="' + ink + '" stroke-width="2.5"/>' +
    '<path d="M10 17C13 8 21 5 29 7" fill="none" stroke="' + honey + '" stroke-width="3.4" stroke-linecap="round" opacity=".75"/>' +
    eyes + nose + smile + gear + '</g>' + spark + '</svg>';
}

const shepherdImages = {};
function sprite(id, pose) {
  const canvas = $(id), ctx = canvas.getContext("2d");
  const draw = image => { ctx.clearRect(0, 0, canvas.width, canvas.height); ctx.drawImage(image, 0, 0, canvas.width, canvas.height); };
  const cached = shepherdImages[pose];
  if (cached?.complete) return draw(cached);
  const image = cached || (shepherdImages[pose] = new Image());
  if (!cached) image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(shepherdSvg(pose).replace("overflow=\"visible\" ", "").replace('viewBox="-3 -24 64 82"', 'width="128" height="164" viewBox="-3 -24 64 82"'));
  image.addEventListener("load", () => draw(image), { once: true });
}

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
  stage = "idle";
  if (!watching) {
    panel("sleeping", "Pip is asleep", "Turn on watching to let Pip notice a task in this practice desk. You decide what gets saved.");
  } else if (purchase) {
    panel("curious", "Review the request", "Check the budget and inspect the vendors. Pip will pause before routing this request.");
  } else {
    panel("header", "Ready when you are", "Open an invoice and read the latest reply. Pause briefly to let Pip suggest a next step.");
  }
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
  proposal = null;
  $("pill").hidden = $("monitor").hidden = true;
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
      stage = "offer";
      detector.setOfferActive(next.case_id);
      $("offer").textContent = purchase ? "Review " + next.case_id + "?" : shortPill(next.pill_text);
      $("pill").hidden = false;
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
  stage = "preview";
  $("pill").hidden = true;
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
  stage = "running";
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
  stage = "updating";
  const version = generation;
  try {
    const result = await api(path, body);
    if (version === generation) receipt(result);
  } catch (error) {
    if (version === generation) fail(error);
  }
}

function receipt(result, answer) {
  $("monitor").hidden = true;
  if (result.status === "failed") return fail(new Error(result.receipt_text));
  if (result.case_id !== caseId()) return reset();
  stage = "receipt";
  $("mode").textContent = result.driver;
  if (result.status === "needs_user_input") {
    stage = "ask";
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
    const choose = confirmed => update("confirm-send", {
      run_id: result.run_id, confirmed, edited_body: field("body").value,
    });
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
sprite("logo", "header");
sprite("peek", "curious");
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
