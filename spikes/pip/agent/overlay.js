// Copilot overlay, injected into the invoice desk before the page loads.
// It decides WHEN to speak up and makes its state legible. Python (copilot.py) decides WHAT and does the clicking.
(() => {
  const DWELL_MS = 1200; // pause after "Read latest reply" before we nudge
  const $ = (id) => document.getElementById(id);
  const log = (...a) => console.log("[copilot]", ...a);
  const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  let timer = null, box = null, current = null, acting = false, target = null, pillTimer = null, undoable = null;
  // From Marble's click traces (copilot.py trace_stats): people pause after reading the reply, nowhere else.
  const traces = () => window.copilotTraces || { pause_s: 2.6, other_step_s: 1.1, by_hand_s: 6.6 };

  // ── Presence: one small pill that always says what the copilot is doing ─────────────
  // Each state says what it is doing AND why: holding back is a decision, so we show it like one.
  const STATES = {
    watching: ["Watching", "I'll only speak up at a decision point"],
    reading: ["Noticed", "giving you a moment to act first"],
    quiet: ["Holding", ""],
    thinking: ["Thinking", "checking the reply against your routines"],
    suggest: ["Nudging", ""],
    acting: ["Acting", "clicking through it, then checking the result"],
    done: ["Done", ""],
  };
  function presence(state, revert, why) {
    const pill = $("cp-pill");
    if (!pill) return;
    clearTimeout(pillTimer);
    pill.dataset.state = state;
    pill.querySelector("b").textContent = STATES[state][0];
    pill.querySelector("small").textContent = why || STATES[state][1];
    if (revert) pillTimer = setTimeout(() => presence("watching"), revert);
  }

  // ── Decision log: every time it noticed a moment, and whether it spoke or held back ──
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
    $("cp-log-sum").innerHTML =
      `<b>${counts.noticed}</b> noticed · <b>${counts.spoke}</b> spoke · <b>${counts.held}</b> held back`;
  }

  // The person is working: a panel is open or a field has focus. Say exactly why we hold.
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

  function clear(reason) {
    if (reason && (box || timer)) {
      log("quiet:", reason);
      presence("quiet", 3500, reason);
      decided("held", reason);
    }
    clearTimeout(timer);
    timer = null;
    box?.remove();
    box = null;
    current = null;
    target?.classList.remove("cp-target");
    target = null;
  }

  // ── Card: anchored to the control it is about, with a soft highlight on that control ──
  function show(html, anchor, highlight) {
    box?.remove();
    target?.classList.remove("cp-target");
    target = highlight || null;
    target?.classList.add("cp-target");
    box = document.createElement("div");
    box.id = "copilot";
    box.className = "cp-card";
    box.innerHTML = html;
    const r = (anchor || $("read")).getBoundingClientRect();
    box.style.left = r.left + scrollX + "px";
    box.style.top = r.bottom + scrollY + 12 + "px";
    document.body.append(box);
    box.addEventListener("click", onBoxClick);
    box.scrollIntoView({ block: "nearest", behavior: "smooth" });
  }

  const quote = () => `<blockquote class="cp-quote">“${esc($("msg").textContent)}”</blockquote>`;
  const why = (d) => `<div class="cp-why"><span class="cp-chip">${d.routine ? "Your routine" : "New situation"}</span>${esc(d.reason)}</div>`;
  const actions = (label) =>
    `<div class="cp-actions"><button class="cp-primary" data-act="accept">${label} <kbd>⏎</kbd></button>` +
    `<button class="cp-ghost" data-act="dismiss">Dismiss <kbd>Esc</kbd></button></div>`;

  async function nudge() {
    timer = null;
    if (busy()) {
      presence("quiet", 3500, busyReason());
      return decided("held", busyReason());
    }
    const key = caseKey();
    const [name, id] = key.split(" / ");
    presence("thinking");
    const d = await window.copilotDecide({ id, name, reply: $("msg").textContent });
    if (busy() || caseKey() !== key) {
      const why = busyReason() || "you moved on while I was thinking";
      presence("quiet", 3500, why);
      return decided("held", why);
    }
    current = { ...d, id, name };
    const because =
      d.action === "ask" ? "none of my routines fit this reply"
      : d.action === "reminder" ? "the reply has no payment date"
      : d.date ? "the reply names a payment date"
      : "the reply gives timing but no date";
    presence(d.action === "ask" ? "suggest" : "suggest", 0, `you paused on ${name}'s reply · ${because}`);
    decided(d.action === "ask" ? "asked" : "spoke", `${id}: ${because}${d.routine ? "" : ", so I asked you"}`);
    log(`nudge after ${DWELL_MS}ms dwell →`, d.action, d.routine || "");
    const eyebrow = `<div class="cp-eyebrow"><i></i>Copilot</div>`;
    if (d.action === "follow_up" && !d.date)
      show(
        `${eyebrow}<div class="cp-title">Schedule a follow-up?</div>${quote()}${why(d)}` +
          `<div class="cp-hint">No clear date, so I'll open it and you pick one.</div>${actions("Open follow-up")}`,
        $("follow"), $("follow").querySelector("summary"),
      );
    else if (d.action === "follow_up")
      show(
        `${eyebrow}<div class="cp-title">Schedule a follow-up for <mark>${esc(d.date_label)}</mark>?</div>${quote()}${why(d)}${actions("Schedule")}`,
        $("follow"), $("follow").querySelector("summary"),
      );
    else if (d.action === "reminder")
      show(
        `${eyebrow}<div class="cp-title">Send ${esc(name)} a reminder?</div>${quote()}${why(d)}` +
          `<pre class="cp-draft">${esc(d.draft)}</pre>${actions("Save draft")}`,
        $("follow"), $("draft").querySelector("summary"),
      );
    else
      show(
        `${eyebrow}<div class="cp-title">${esc(d.question)}</div>${quote()}${why(d)}` +
          `<div class="cp-choices"><button data-choice="reminder">Draft reminder</button>` +
          `<button data-choice="follow_up">Schedule follow-up</button></div>` +
          `<div class="cp-actions"><button class="cp-ghost" data-choice="skip">Not now</button></div>`,
        $("follow"),
      );
  }

  function flash(html, anchor) {
    show(html, anchor);
    current = null;
    const done = box;
    setTimeout(() => box === done && clear(), 2500); // only hide this confirmation, never a newer nudge
  }

  function accept() {
    if (!current || current.action === "ask") return;
    if (current.action === "follow_up" && !current.date) {
      // No obvious date: hand the panel to the person instead of guessing.
      window.copilotFeedback({ case: current.id, suggested: "follow_up", routine: current.routine, outcome: "accepted" });
      clear();
      presence("quiet", 3500, "your call on the date");
      decided("acted", "opened the follow-up so you can pick the date");
      $("follow").open = true;
      return $("date").focus();
    }
    acting = true;
    // Snapshot the case so the receipt can offer a real undo (the desk keeps its records in page globals).
    undoable = { id: current.id, result: active.result, body: active.body || "", date: active.date || "", startedAt: performance.now() };
    presence("acting");
    box.style.display = "none"; // don't cover the controls Python is about to click
    target?.classList.remove("cp-target");
    window.copilotAct(current); // queued; Python moves the cursor, clicks, then calls copilotDone
  }

  function dismiss() {
    window.copilotFeedback({ case: current?.id, suggested: current?.action, outcome: "dismissed" });
    clear("you dismissed it, so I'm backing off");
  }

  function onBoxClick(e) {
    const b = e.target.closest("button");
    if (!b) return;
    if (b.dataset.act === "undo") return undo();
    if (!current) return;
    if (b.dataset.act === "accept") return accept();
    if (b.dataset.act === "dismiss") return dismiss();
    if (b.dataset.act === "undo") return undo();
    const { choice, scope } = b.dataset;
    if (scope) {
      const { id, match, situation, chose } = current;
      window.copilotFeedback({ case: id, suggested: "ask", outcome: scope, do: chose, match, situation });
      if (scope !== "always") return clear();
      presence("done", 3500, "new routine saved");
      decided("learned", `you said always: ${situation}`);
      return flash(
        `<div class="cp-done"><b>✓</b><div>Got it, I'll remember<small>I'll suggest this whenever ${esc(situation)}.</small></div></div>`,
        $("follow"),
      );
    }
    // "Ask" mode: the person chooses, we hand the panel back, then offer to remember the choice.
    window.copilotFeedback({ case: current.id, suggested: "ask", outcome: "chose:" + choice });
    const panel = { reminder: "draft", follow_up: "follow" }[choice];
    if (!panel) {
      clear();
      decided("held", "you said not now");
      return presence("watching");
    }
    if (choice === "follow_up" && current.date) $("date").value = current.date;
    $(panel).open = true;
    current.chose = choice;
    presence("suggest", 0, "you just made a call I hadn't seen before");
    show(
      `<div class="cp-eyebrow"><i></i>Copilot</div><div class="cp-title">Do this whenever ${esc(current.situation)}?</div>` +
        `<div class="cp-hint">I'll suggest it next time instead of asking. You can still say no.</div>` +
        `<div class="cp-actions"><button class="cp-primary" data-scope="always">Always</button>` +
        `<button class="cp-ghost" data-scope="once">Just this once</button></div>`,
      $(panel).querySelector("button") || $(panel),
    );
  }

  // ── Ghost cursor: Python points before every click, so people see the agent act ────
  window.copilotCursor = (x, y) => {
    const c = $("cp-cursor");
    c.classList.add("on");
    c.style.transform = `translate(${x}px, ${y}px)`;
  };

  window.copilotDone = ({ ok, status }) => {
    acting = false;
    $("cp-cursor").classList.remove("on");
    const { id, action, routine } = current || {};
    window.copilotFeedback({ case: id, suggested: action, routine, outcome: ok ? "accepted" : "failed", status });
    const shown = status.replace("Status: ", "");
    const secs = ((performance.now() - (undoable?.startedAt || performance.now())) / 1000).toFixed(1);
    presence("done", 6000, ok ? `verified on screen: ${id} · ${shown}` : "the screen didn't confirm it");
    decided("acted", `${id}: ${ok ? "saved and verified on screen" : shown}`);
    const what = action === "reminder" ? "Reminder draft saved" : `Follow-up set for ${current?.date_label || shown}`;
    show(
      ok
        ? `<div class="cp-done"><b>✓</b><div>${esc(what)}<small>Verified on screen · ${esc(id)} · ${esc(status)}</small>` +
            `<small>Done in ${secs} s · by hand ≈ ${traces().by_hand_s} s of clicks</small></div></div>` +
            `<div class="cp-actions"><button class="cp-ghost" data-act="undo">Undo <kbd>⌘Z</kbd></button></div>`
        : `<div class="cp-done warn"><b>!</b><div>Nothing changed<small>${esc(status)}</small></div></div>`,
      $("status"),
    );
    if (!ok) undoable = null;
    current = null;
    const done = box;
    setTimeout(() => box === done && clear(), 9000);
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
    presence("watching", 0, `undone: ${u.id} is back to ${u.result}`);
    flash(`<div class="cp-done"><b>↺</b><div>Undone<small>${esc(u.id)} is back to “${esc(u.result)}”</small></div></div>`, $("status"));
  }

  document.addEventListener(
    "click",
    (e) => {
      if (acting && e.target.closest("#queue button")) {
        e.preventDefault();
        e.stopPropagation();
        return presence("acting", 0, `one moment: finishing ${current?.id || "this case"} first`);
      }
      if (acting || box?.contains(e.target) || e.target.closest("#cp-log")) return;
      const t = e.target.closest("button,summary");
      if (!t) return;
      if (t.id === "read") {
        clear();
        presence("reading");
        decided("noticed", `${caseKey().split(" / ")[1]} reply opened: in your recordings people pause ${traces().pause_s} s here ` +
          `(vs ${traces().other_step_s} s between other steps), the one step where the next click isn't obvious`);
        timer = setTimeout(nudge, DWELL_MS);
      } else if (t.tagName === "SUMMARY") clear(`you opened ${t.textContent.trim()} yourself`);
      else if (t.parentElement?.id === "queue") {
        clear("you moved on to another case");
        presence("watching");
      }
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
    s.textContent = CSS;
    document.head.append(s);
    setTimeout(() => {
      const head = $("cp-log-head");
      head.onclick = () => {
        const open = $("cp-log").classList.toggle("open");
        head.setAttribute("aria-expanded", String(open));
      };
    });
    document.body.insertAdjacentHTML(
      "beforeend",
      `<div id="cp-pill" data-state="watching" role="status"><i></i><div><b>${STATES.watching[0]}</b><small>${STATES.watching[1]}</small></div></div>` +
        `<aside id="cp-log"><button id="cp-log-head" aria-expanded="false"><span>Decision log</span>` +
        `<span id="cp-log-sum"><b>0</b> noticed · <b>0</b> spoke · <b>0</b> held back</span></button><ol id="cp-log-list"></ol></aside>` +
        `<svg id="cp-cursor" width="22" height="26" viewBox="0 0 22 26" aria-hidden="true">` +
        `<path d="M2 2 L2 21 L7.5 16 L11 24 L14.5 22.5 L11 15 L18.5 15 Z" fill="#233e34" stroke="#fff" stroke-width="1.6" stroke-linejoin="round"/></svg>`,
    );
  });

  const CSS = `
    :root{--cp-ink:#192f31;--cp-deep:#233e34;--cp-lime:#bfd383;--cp-lime-soft:#f2f7e4;--cp-muted:#5d7268;--cp-line:#d3dacf}
    .cp-card{position:absolute;z-index:20;width:400px;max-width:calc(100vw - 32px);background:#fff;color:var(--cp-ink);
      border:1px solid var(--cp-line);border-radius:14px;padding:14px 16px 14px;font:15px/1.45 system-ui;
      box-shadow:0 1px 2px #1a2e2a14,0 18px 40px -12px #1a2e2a55;animation:cp-in .24s cubic-bezier(.2,.9,.25,1)}
    .cp-card::before{content:"";position:absolute;top:-7px;left:26px;width:12px;height:12px;background:#fff;
      border-left:1px solid var(--cp-line);border-top:1px solid var(--cp-line);transform:rotate(45deg)}
    @keyframes cp-in{from{opacity:0;transform:translateY(-6px) scale(.98)}to{opacity:1;transform:none}}
    .cp-eyebrow{display:flex;align-items:center;gap:7px;font-size:11.5px;font-weight:700;letter-spacing:.09em;
      text-transform:uppercase;color:var(--cp-muted);margin-bottom:4px}
    .cp-eyebrow i{width:8px;height:8px;border-radius:50%;background:var(--cp-lime);box-shadow:0 0 0 3px var(--cp-lime-soft)}
    .cp-title{font-size:17.5px;font-weight:650;letter-spacing:-.01em;line-height:1.3}
    .cp-title mark{background:var(--cp-lime-soft);color:var(--cp-deep);padding:0 5px;border-radius:5px;box-shadow:inset 0 -2px 0 var(--cp-lime)}
    .cp-quote{margin:10px 0 8px;padding:7px 11px;border-left:3px solid var(--cp-lime);background:#f7f9f2;
      border-radius:0 8px 8px 0;font-style:italic;color:#34494a;font-size:14.5px}
    .cp-why{display:flex;flex-wrap:wrap;align-items:baseline;gap:6px;font-size:13px;color:var(--cp-muted)}
    .cp-chip{font-size:11px;font-weight:650;padding:1px 7px;border-radius:99px;background:#eef3ea;color:var(--cp-deep);border:1px solid var(--cp-line)}
    .cp-draft{white-space:pre-wrap;margin:10px 0 0;padding:9px 11px;background:#fafaf6;border:1px solid var(--cp-line);
      border-radius:8px;font:13px/1.45 ui-monospace,SFMono-Regular,monospace;color:#2c4140}
    .cp-actions,.cp-choices{display:flex;gap:8px;margin-top:12px;align-items:center}
    .cp-card button{margin:0;font:600 14px system-ui;border-radius:8px;padding:7px 12px;cursor:pointer;transition:background .15s,transform .1s}
    .cp-card button:active{transform:scale(.97)}
    .cp-primary{background:var(--cp-deep);color:#fff;border:1px solid var(--cp-deep)}
    .cp-primary:hover{background:#16291f}
    .cp-ghost{background:transparent;color:var(--cp-muted);border:1px solid transparent}
    .cp-ghost:hover{background:#f1f3ee;color:var(--cp-ink)}
    .cp-choices button{flex:1;background:var(--cp-lime-soft);color:var(--cp-deep);border:1px solid #cfe0a4}
    .cp-choices button:hover{background:var(--cp-lime)}
    .cp-card kbd{font:600 11px system-ui;padding:1px 5px;margin-left:4px;border-radius:4px;border:1px solid currentColor;opacity:.65}
    .cp-hint{margin-top:8px;font-size:13.5px;color:var(--cp-muted)}
    .cp-done{display:flex;gap:10px;align-items:center;font-weight:650}
    .cp-done b{display:grid;place-items:center;width:28px;height:28px;border-radius:50%;background:var(--cp-lime);color:var(--cp-deep)}
    .cp-done.warn b{background:#f3c98b}
    .cp-done+.cp-actions{margin-top:8px}
    .cp-done small{display:block;font-weight:400;color:var(--cp-muted);font-size:13px}
    .cp-target{width:fit-content;outline:2px solid #9fbf4a;outline-offset:4px;border-radius:6px;background:var(--cp-lime-soft);animation:cp-pulse 1.6s ease-in-out infinite}
    @keyframes cp-pulse{50%{outline-color:#9fbf4a44;outline-offset:7px}}
    #cp-pill{position:fixed;right:18px;bottom:18px;z-index:30;display:flex;align-items:center;gap:9px;padding:8px 14px 8px 12px;
      background:#fffffff2;backdrop-filter:blur(6px);border:1px solid var(--cp-line);border-radius:99px;
      font:600 13.5px system-ui;color:var(--cp-ink);box-shadow:0 6px 20px -8px #1a2e2a40;transition:all .2s}
    #cp-pill{max-width:380px;align-items:flex-start;border-radius:16px;padding:9px 15px 9px 12px}
    #cp-pill>div{display:flex;flex-direction:column;line-height:1.3}
    #cp-pill small{font-weight:450;font-size:12.5px;color:var(--cp-muted)}
    #cp-pill i{margin-top:5px;flex:none;width:9px;height:9px;border-radius:50%;background:#a9b7ae;transition:background .2s}
    #cp-pill[data-state=reading] i,#cp-pill[data-state=thinking] i{background:var(--cp-lime);animation:cp-blink 1s ease-in-out infinite}
    #cp-pill[data-state=suggest] i,#cp-pill[data-state=done] i{background:#8fb33a;box-shadow:0 0 0 4px #bfd38355}
    #cp-pill[data-state=acting] i{background:var(--cp-deep);animation:cp-blink .6s ease-in-out infinite}
    #cp-pill[data-state=quiet]{color:var(--cp-muted)}
    #cp-pill[data-state=quiet] i{background:#d4dbd5}
    @keyframes cp-blink{50%{opacity:.35}}
    #cp-log{position:fixed;top:16px;right:16px;z-index:30;width:250px;background:#fffffff2;backdrop-filter:blur(6px);
      border:1px solid var(--cp-line);border-radius:14px;box-shadow:0 6px 20px -8px #1a2e2a40;font:13px/1.4 system-ui;
      color:var(--cp-ink);overflow:hidden;transition:width .2s}
    #cp-log.open{width:330px}
    #cp-log-head{all:unset;box-sizing:border-box;display:flex;flex-direction:column;gap:2px;width:100%;padding:10px 14px;cursor:pointer}
    #cp-log-head>span:first-child{font-size:11px;font-weight:700;letter-spacing:.09em;text-transform:uppercase;color:var(--cp-muted)}
    #cp-log-head>span:first-child::after{content:" ▸";letter-spacing:0}
    #cp-log.open #cp-log-head>span:first-child::after{content:" ▾"}
    #cp-log-sum{font-size:13.5px;color:var(--cp-ink)}
    #cp-log-sum b{font-weight:700}
    #cp-log-list{display:none;list-style:none;margin:0;padding:4px 10px 10px;max-height:52vh;overflow:auto;border-top:1px solid var(--cp-line)}
    #cp-log.open #cp-log-list{display:block}
    #cp-log li{display:flex;gap:9px;padding:7px 4px;border-bottom:1px solid #eef1ec;animation:cp-in .2s ease-out}
    #cp-log li:last-child{border-bottom:0}
    #cp-log li i{flex:none;width:8px;height:8px;margin-top:5px;border-radius:50%;background:#a9b7ae}
    #cp-log li[data-kind=spoke] i,#cp-log li[data-kind=asked] i{background:#8fb33a}
    #cp-log li[data-kind=acted] i,#cp-log li[data-kind=learned] i{background:var(--cp-deep)}
    #cp-log li[data-kind=held] i{background:#fff;border:2px solid #a9b7ae;width:6px;height:6px}
    #cp-log li b{font-weight:650}
    #cp-log li time{display:block;font-size:11px;color:#94a39a}
    #cp-cursor{position:fixed;left:0;top:0;z-index:40;pointer-events:none;opacity:0;
      transform:translate(50vw,90vh);transition:transform .45s cubic-bezier(.3,.8,.3,1),opacity .2s;filter:drop-shadow(0 3px 4px #0003)}
    #cp-cursor.on{opacity:1}
    @media (prefers-reduced-motion:reduce){.cp-card,.cp-target,#cp-pill i{animation:none!important}#cp-cursor{transition:opacity .2s}}`;
})();
