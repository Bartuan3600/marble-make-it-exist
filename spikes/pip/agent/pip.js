// Pip: the copilot as a small pixel companion (Mert's "Pet version" design canvas).
// Same engine as overlay.js (timing, decisions, receipt, undo, case safety, learning); only the face differs.
// House rules: naps in the corner; hops to your work only at a decision point; one bubble at a time,
// beside the content, never on it; never sits on what you're typing; Esc or Not now sends it home.
(() => {
  const DWELL_MS = 1200;
  const $ = (id) => document.getElementById(id);
  const log = (...a) => console.log("[copilot]", ...a);
  const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const traces = () => window.copilotTraces || { pause_s: 2.6, other_step_s: 1.1, by_hand_s: 6.6 };
  let timer = null, box = null, current = null, acting = false, undoable = null, steps = [], homeTimer = null;
  const waved = new Set(); // cases waved off today: Pip won't ask about them again

  // ── Sprite ─────────────────────────────────────────────────────────────
  function sprite(name, px = 3) {
    const rows = window.PIP_SPRITES[name], pal = window.PIP_PALETTE;
    let r = "";
    rows.forEach((row, y) => [...row].forEach((c, x) => c !== "." && (r += `<rect x="${x}" y="${y}" width="1" height="1" fill="${pal[c]}"/>`)));
    return `<svg width="${18 * px}" height="${18 * px}" viewBox="0 0 18 18" shape-rendering="crispEdges" aria-hidden="true">${r}</svg>`;
  }

  // ── Pet: where Pip is and how it looks ─────────────────────────────────
  const deskRight = () => document.body.getBoundingClientRect().right + scrollX;
  let at = "home";
  const DESKTOP = !!window.PIP_DESKTOP; // Pip lives in an always-on-top desktop window; the page only mirrors state to it
  function pet(state, anchor) {
    const p = $("pip");
    if (!p) return;
    p.querySelector(".pip-body").innerHTML = sprite(state);
    p.dataset.state = state;
    const to = anchor || "home";
    if (to === "home") {
      p.style.left = innerWidth + scrollX - 96 + "px";
      p.style.top = innerHeight + scrollY - 92 + "px";
    } else {
      const r = to.getBoundingClientRect();
      p.style.left = Math.min(deskRight() + 10, innerWidth + scrollX - 400) + "px"; // leave room for the bubble
      p.style.top = r.top + scrollY - 6 + "px";
    }
    if (to !== at) {
      p.classList.remove("hop");
      void p.offsetWidth;
      p.classList.add("hop");
    }
    at = to;
  }
  function goHome(state = "sleeping", delay = 0) {
    clearTimeout(homeTimer);
    homeTimer = setTimeout(() => pet(state, "home"), delay);
  }
  addEventListener("scroll", () => at === "home" && pet($("pip")?.dataset.state || "sleeping", "home"));
  addEventListener("resize", () => at === "home" && pet($("pip")?.dataset.state || "sleeping", "home"));

  // A one-line thought next to Pip at home: how restraint stays visible without a popup.
  function thought(text, ms = 3500) {
    const t = $("pip-thought");
    if (!t) return;
    t.textContent = text;
    t.classList.add("on");
    clearTimeout(t._h);
    t._h = setTimeout(() => t.classList.remove("on"), ms);
  }

  // ── Decision log: opened by clicking Pip at home ───────────────────────
  const counts = { noticed: 0, spoke: 0, held: 0 };
  const KIND = { noticed: "Noticed", held: "Held", spoke: "Spoke", asked: "Asked", acted: "Acted", learned: "Learned" };
  function decided(kind, text) {
    if (kind === "noticed") counts.noticed++;
    if (kind === "held") counts.held++;
    if (kind === "spoke" || kind === "asked") counts.spoke++;
    log("decision:", kind, text);
    const list = $("cp-log-list");
    if (!list) return;
    const t = new Date().toTimeString().slice(0, 8);
    list.insertAdjacentHTML("afterbegin", `<li data-kind="${kind}"><i></i><div><b>${KIND[kind]}</b> ${esc(text)}<time>${t}</time></div></li>`);
    while (list.children.length > 30) list.lastChild.remove();
    $("cp-log-sum").innerHTML = `<b>${counts.noticed}</b> noticed · <b>${counts.spoke}</b> spoke · <b>${counts.held}</b> held back`;
  }

  const busyReason = () => {
    const a = document.activeElement;
    if (a?.id === "body") return "you're typing the reminder";
    if (a?.id === "date") return "you're picking a date";
    if (a?.tagName === "TEXTAREA" || a?.tagName === "INPUT") return "you're typing";
    if ($("draft")?.open) return "you opened Prepare reminder yourself";
    if ($("follow")?.open) return "you opened Schedule follow-up yourself";
    return "";
  };
  const busy = () => !!busyReason();
  const caseKey = () => $("heading")?.textContent || "";
  const caseId = () => caseKey().split(" / ")[1];

  // Highlight the words Pip is relying on, inside the reply itself.
  const EVIDENCE = /\b\d{1,2}\s+(january|february|march|april|may|june|july|august|september|october|november|december)\b|\b(next week|next month|end of (the |this )?month|after [^.,]+|once [^.,]+|resend[^.,?]*|can't find[^.,?]*|soon)\b/i;
  function highlight(on) {
    const m = $("msg");
    if (!m) return;
    const text = m.textContent;
    const hit = on && text.match(EVIDENCE);
    if (!hit) return void (m.textContent = text);
    m.innerHTML = esc(text.slice(0, hit.index)) + `<mark class="pip-hl">${esc(hit[0])}</mark>` + esc(text.slice(hit.index + hit[0].length));
  }

  function clear(reason) {
    if (reason && (box || timer)) {
      log("quiet:", reason);
      decided("held", reason);
      thought("Holding · " + reason);
      if (!acting) goHome("sleeping");
    }
    clearTimeout(timer);
    timer = null;
    box?.remove();
    box = null;
    current = null;
    highlight(false);
  }

  // ── Bubble: always beside Pip, never on the content ────────────────────
  function bubble(html, cls = "") {
    box?.remove();
    box = document.createElement("div");
    box.id = "copilot";
    box.className = "pip-bubble " + cls;
    box.innerHTML = html;
    const p = $("pip");
    box.style.left = parseFloat(p.style.left) + 66 + "px";
    box.style.top = parseFloat(p.style.top) - 8 + "px";
    document.body.append(box);
    box.addEventListener("click", onBoxClick);
    requestAnimationFrame(() => {
      const r = box.getBoundingClientRect();
      if (r.right > innerWidth - 8) box.style.left = Math.max(8, innerWidth + scrollX - r.width - 8) + "px";
      if (r.bottom > innerHeight - 8) scrollBy({ top: r.bottom - innerHeight + 24, behavior: "smooth" });
    });
  }
  const head = (what, keys = true) =>
    `<div class="pip-head"><span class="pip-name">Pip</span><span class="pip-what">${what}</span>` +
    (keys ? `<kbd>Esc</kbd><button class="pip-x" data-act="dismiss" aria-label="Send Pip home">×</button>` : "") + `</div>`;
  const meta = (d) =>
    `<div class="pip-meta"><svg width="13" height="13" viewBox="0 0 16 16" aria-hidden="true"><circle cx="8" cy="8" r="6.5" fill="none" stroke="currentColor" stroke-width="1.5"/><path d="M8 4.5V8l2.5 1.5" fill="none" stroke="currentColor" stroke-width="1.5"/></svg>` +
    `<span>${esc(d.reason)}</span></div>`;
  const whyThis = () =>
    `<details class="pip-why"><summary>Why now?</summary>In your recordings people pause <b>${traces().pause_s} s</b> after reading a reply ` +
    `(vs ${traces().other_step_s} s between other steps). That's the one moment I speak up.</details>`;

  async function nudge() {
    timer = null;
    const id = caseId();
    if (busy()) {
      thought("Holding · " + busyReason());
      goHome("sleeping");
      return decided("held", busyReason());
    }
    if (waved.has(id)) {
      thought(`Holding · you waved ${id} off today`);
      goHome("sleeping");
      return decided("held", `you waved ${id} off earlier today`);
    }
    const key = caseKey();
    const name = key.split(" / ")[0];
    pet("thinking", $("msg"));
    const d = await window.copilotDecide({ id, name, reply: $("msg").textContent });
    if (busy() || caseKey() !== key) {
      const why = busyReason() || "you moved on while I was thinking";
      thought("Holding · " + why);
      goHome("sleeping");
      return decided("held", why);
    }
    current = { ...d, id, name };
    const because =
      d.action === "ask" ? "none of my routines fit this reply"
      : d.action === "reminder" ? "the reply has no payment date"
      : d.date ? "the reply names a payment date"
      : "the reply gives timing but no date";
    decided(d.action === "ask" ? "asked" : "spoke", `${id}: ${because}${d.routine ? "" : ", so I asked you"}`);
    highlight(true);
    const actions = (label) =>
      `<div class="pip-actions"><button class="pip-primary" data-act="accept">${label} <kbd>↵</kbd></button>` +
      `<button class="pip-ghost" data-act="dismiss">Not now</button></div>`;
    if (d.action === "ask") {
      pet("thinking", $("msg"));
      bubble(
        head("has a question") + `<div class="pip-title">${esc(d.question)}</div>` + meta(d) +
          `<div class="pip-chips"><button data-choice="follow_up">Schedule follow-up${d.date_label ? " · " + esc(d.date_label) : ""}</button>` +
          `<button data-choice="reminder">Draft reminder</button></div>` +
          `<div class="pip-actions"><button class="pip-ghost" data-choice="skip">Not now</button></div>` + whyThis(),
      );
      return;
    }
    pet("curious", $("msg"));
    if (d.action === "follow_up" && !d.date)
      bubble(head("noticed something") + `<div class="pip-title">Looks like a follow-up. I'll open it so you pick the date.</div>` + meta(d) + actions("Open it") + whyThis());
    else if (d.action === "follow_up")
      bubble(head("noticed something") + `<div class="pip-title">Looks like a follow-up. Schedule for <mark>${esc(d.date_label)}</mark>?</div>` + meta(d) + actions("Schedule") + whyThis());
    else
      bubble(
        head("noticed something") + `<div class="pip-title">No date yet. Draft a reminder to ${esc(name)}?</div>` + meta(d) +
          `<pre class="pip-draft">${esc(d.draft)}</pre>` + actions("Save draft") + whyThis(),
      );
  }

  function flash(html, state = "happy", ms = 3000) {
    bubble(html, "small");
    pet(state, at === "home" ? $("msg") : at);
    current = null;
    const done = box;
    setTimeout(() => {
      if (box !== done) return;
      clear();
      goHome("sleeping");
    }, ms);
  }

  const STEP_LABELS = (d) =>
    d.action === "reminder"
      ? ["Open account", "Read reply", "Open Prepare reminder", "Write the draft", "Save draft", "Check it saved"]
      : ["Open account", "Read reply", "Open Schedule follow-up", `Set date · ${d.date_label}`, "Save follow-up", "Check it saved"];

  function renderSteps(active) {
    return `<ol class="pip-steps">${steps
      .map((s, i) => `<li class="${i < active ? "done" : i === active ? "now" : ""}">${i < 2 ? "<em>you</em>" : ""}${esc(s)}</li>`)
      .join("")}</ol>`;
  }
  window.copilotStep = (i) => {
    if (!acting || !box) return;
    box.querySelector(".pip-what").textContent = `working · ${Math.min(i - 1, 4)} of 4`;
    box.querySelector(".pip-bar i").style.width = ((i - 2) / 4) * 100 + "%";
    box.querySelector(".pip-steps").outerHTML = renderSteps(i);
  };

  function accept() {
    if (!current || current.action === "ask") return;
    if (current.action === "follow_up" && !current.date) {
      window.copilotFeedback({ case: current.id, suggested: "follow_up", routine: current.routine, outcome: "accepted" });
      decided("acted", "opened the follow-up so you can pick the date");
      clear();
      thought("Your call on the date");
      goHome("sleeping");
      $("follow").open = true;
      return $("date").focus();
    }
    acting = true;
    undoable = { id: current.id, result: active.result, body: active.body || "", date: active.date || "", startedAt: performance.now() };
    steps = STEP_LABELS(current);
    pet("working", $("case"));
    const d = current;
    bubble(head("working · 0 of 4", false) + `<div class="pip-bar"><i></i></div>` + renderSteps(2) +
      `<div class="pip-foot">Click into the desk to stop me</div>`);
    current = d;
    window.copilotAct(current);
  }

  function dismiss() {
    if (!current && !box) return;
    const id = current?.id || caseId();
    window.copilotFeedback({ case: id, suggested: current?.action, outcome: "dismissed" });
    waved.add(id);
    decided("held", `you waved ${id} off, so I won't ask again today`);
    box?.remove();
    box = null;
    current = null;
    clearTimeout(timer);
    highlight(false);
    pet("waving", at === "home" ? null : at);
    thought(`OK, back to my corner. Won't ask about ${id} again today.`, 4000);
    goHome("sleeping", 900);
  }

  function onBoxClick(e) {
    const b = e.target.closest("button");
    if (!b) return;
    if (b.dataset.act === "undo") return undo();
    if (b.dataset.act === "steps") return box.querySelector(".pip-steps")?.classList.toggle("open");
    if (!current) return;
    if (b.dataset.act === "accept") return accept();
    if (b.dataset.act === "dismiss") return dismiss();
    const { choice, scope } = b.dataset;
    if (scope) {
      const { id, match, situation, chose } = current;
      window.copilotFeedback({ case: id, suggested: "ask", outcome: scope, do: chose, match, situation });
      if (scope !== "always") {
        clear();
        return goHome("sleeping");
      }
      decided("learned", `you said always: ${situation}`);
      return flash(head("learned something", false) + `<div class="pip-title">Got it. I'll suggest this whenever ${esc(situation)}.</div>`, "happy", 3000);
    }
    window.copilotFeedback({ case: current.id, suggested: "ask", outcome: "chose:" + choice });
    const panel = { reminder: "draft", follow_up: "follow" }[choice];
    if (!panel) {
      decided("held", "you said not now");
      return dismiss();
    }
    if (choice === "follow_up" && current.date) $("date").value = current.date;
    $(panel).open = true;
    current.chose = choice;
    pet("curious", $(panel));
    bubble(
      head("one more thing") + `<div class="pip-title">Do this whenever ${esc(current.situation)}?</div>` +
        `<div class="pip-hint">Next time I'll suggest it instead of asking. You can still say no.</div>` +
        `<div class="pip-actions"><button class="pip-primary" data-scope="always">Always</button>` +
        `<button class="pip-ghost" data-scope="once">Just this once</button></div>`,
    );
  }

  // ── The agent's cursor, labelled Pip ───────────────────────────────────
  window.copilotCursor = (x, y) => {
    const c = $("cp-cursor");
    c.classList.add("on");
    c.style.transform = `translate(${x}px, ${y}px)`;
  };

  window.copilotDone = ({ ok, status }) => {
    acting = false;
    $("cp-cursor").classList.remove("on");
    const { id, action, routine, date_label } = current || {};
    window.copilotFeedback({ case: id, suggested: action, routine, outcome: ok ? "accepted" : "failed", status });
    const shown = status.replace("Status: ", "");
    const secs = ((performance.now() - (undoable?.startedAt || performance.now())) / 1000).toFixed(1);
    decided("acted", `${id}: ${ok ? "saved and verified on screen" : shown}`);
    highlight(false);
    if (!ok) {
      undoable = null;
      pet("handup", $("case"));
      bubble(head("stopped", false) + `<div class="pip-title">Nothing changed.</div><div class="pip-meta"><span>${esc(status)}</span></div>`);
      current = null;
      return goHome("sleeping", 6000);
    }
    pet("happy", $("case"));
    const what = action === "reminder" ? "Reminder draft saved" : `Follow-up set for ${date_label || shown}`;
    bubble(
      head("all done", false) +
        `<div class="pip-big">Done in ${secs} s</div><div class="pip-sub">usually ~${traces().by_hand_s} s of clicks by hand</div>` +
        `<div class="pip-meta pip-ok"><span>✓ Verified on screen · ${esc(id)} · ${esc(what)}</span></div>` +
        `<div class="pip-actions"><button class="pip-ghost" data-act="undo">↶ Undo <kbd>⌘Z</kbd></button>` +
        `<button class="pip-ghost" data-act="steps">Show steps</button></div>` + renderSteps(6).replace('class="pip-steps"', 'class="pip-steps fold"') +
        `<div class="pip-foot">Back to you. Heading to my corner.</div>`,
    );
    current = null;
    const done = box;
    setTimeout(() => {
      if (box !== done) return;
      clear();
      goHome("sleeping");
    }, 9000);
  };

  function undo() {
    const u = undoable;
    if (!u || !active || !caseKey().endsWith(u.id)) return;
    Object.assign(active, { result: u.result, body: u.body, date: u.date });
    $("status").textContent = "Status: " + u.result;
    $("body").value = u.body;
    $("date").value = u.date;
    $("draft").open = $("follow").open = false;
    undoable = null;
    window.copilotFeedback({ case: u.id, outcome: "undone" });
    decided("acted", `${u.id}: undone at your request, back to ${u.result}`);
    flash(head("undone", false) + `<div class="pip-title">Undone. ${esc(u.id)} is back to “${esc(u.result)}”.</div>`, "waving", 2500);
  }

  // ── Desktop bridge: mirror Pip's state to the always-on-top window, take its clicks back ──
  // Screen position of a page rect: the window's screen origin plus the browser chrome above the page.
  function toScreen(x, y) {
    return { x: Math.round(screenX + (outerWidth - innerWidth) + x), y: Math.round(screenY + (outerHeight - innerHeight) + y) };
  }
  let lastSnap = "";
  function mirror() {
    if (!DESKTOP || !window.pipMirror) return;
    const p = $("pip"), t = $("pip-thought");
    const anchored = at !== "home" && at?.getBoundingClientRect;
    const r = anchored && at.getBoundingClientRect();
    const snap = {
      pet: { state: p?.dataset.state || "sleeping", home: !anchored, ...(anchored ? toScreen(document.body.getBoundingClientRect().right + 10, r.top - 6) : {}) },
      bubble: box ? { html: box.innerHTML, cls: box.className } : null,
      thought: { text: t?.textContent || "", on: !!t?.classList.contains("on") },
      log: { sum: $("cp-log-sum")?.innerHTML || "", list: $("cp-log-list")?.innerHTML || "", open: !!$("cp-log")?.classList.contains("open") },
      app: { title: document.title, case: caseKey() },
    };
    const json = JSON.stringify(snap);
    if (json !== lastSnap) {
      lastSnap = json;
      window.pipMirror(snap);
    }
  }
  let mirrorQueued = false;
  const queueMirror = () => DESKTOP && !mirrorQueued && (mirrorQueued = true, requestAnimationFrame(() => ((mirrorQueued = false), mirror())));
  if (DESKTOP) {
    new MutationObserver(queueMirror).observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
    addEventListener("scroll", queueMirror);
    setInterval(mirror, 500); // the browser window may move on screen
  }
  // A click from the desktop window: press the same button in the (hidden) page bubble.
  window.pipClick = (c) => {
    if (c.pet) return $("cp-log").classList.toggle("open");
    if (c.log) return $("cp-log").classList.toggle("open");
    const [k, v] = Object.entries(c)[0];
    const b = box?.querySelector(`[data-${k}="${CSS.escape(String(v))}"]`);
    if (b) b.click();
    else if (k === "act" && v === "dismiss") dismiss();
  };

  // ── Events ─────────────────────────────────────────────────────────────
  document.addEventListener(
    "click",
    (e) => {
      if (acting && e.target.closest("#queue button")) {
        e.preventDefault();
        e.stopPropagation();
        return thought(`One moment: finishing ${current?.id || "this case"} first`);
      }
      if (e.target.closest("#pip") && at === "home") return $("cp-log").classList.toggle("open");
      if (acting || box?.contains(e.target) || e.target.closest("#cp-log,#pip")) return;
      const t = e.target.closest("button,summary");
      if (!t) return;
      if (t.id === "read") {
        clear();
        pet("curious", "home");
        decided("noticed", `${caseId()} reply opened: in your recordings people pause ${traces().pause_s} s here ` +
          `(vs ${traces().other_step_s} s between other steps), the one step where the next click isn't obvious`);
        timer = setTimeout(nudge, window.PIP_DWELL_MS || DWELL_MS); // tunable in the playground
      } else if (t.tagName === "SUMMARY") clear(`you opened ${t.textContent.trim()} yourself`);
      else if (t.parentElement?.id === "queue") clear("you moved on to another case");
    },
    true,
  );

  document.addEventListener(
    "keydown",
    (e) => {
      if (undoable && !acting && (e.metaKey || e.ctrlKey) && e.key === "z" && !["TEXTAREA", "INPUT"].includes(document.activeElement?.tagName)) {
        e.preventDefault();
        return undo();
      }
      if (!box || acting) return;
      if (e.key === "Escape") dismiss();
      else if (e.key === "Enter" && current && current.action !== "ask") {
        e.preventDefault();
        accept();
      }
    },
    true,
  );

  document.addEventListener("input", () => !acting && clear("you started typing"), true);

  document.addEventListener("DOMContentLoaded", () => {
    const s = document.createElement("style");
    s.textContent = PIP_STYLE + (DESKTOP ? "#pip,.pip-bubble,#pip-thought,#cp-log{visibility:hidden!important}" : "");
    document.head.append(s);
    document.body.insertAdjacentHTML(
      "beforeend",
      `<div id="pip" data-state="sleeping" title="Pip · click for what I noticed"><div class="pip-body"></div><div class="pip-shadow"></div></div>` +
        `<div id="pip-thought" role="status"></div>` +
        `<aside id="cp-log"><button id="cp-log-head"><span>What Pip noticed</span>` +
        `<span id="cp-log-sum"><b>0</b> noticed · <b>0</b> spoke · <b>0</b> held back</span></button><ol id="cp-log-list"></ol></aside>` +
        `<div id="cp-cursor" aria-hidden="true"><svg width="20" height="24" viewBox="0 0 22 26"><path d="M2 2 L2 21 L7.5 16 L11 24 L14.5 22.5 L11 15 L18.5 15 Z" fill="#1B1C1F" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg><span>${sprite("working", 1)}Pip</span></div>`,
    );
    pet("sleeping", "home");
    setTimeout(() => ($("cp-log-head").onclick = () => $("cp-log").classList.toggle("open")));
  });

  const PIP_STYLE = window.PIP_CSS || ""; // agent/pip.css, injected by copilot.py
})();
