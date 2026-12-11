// Draws Pip on the real screen from the engine's live state (copilot.py DesktopBridge on :47821).
const BRIDGE = "http://127.0.0.1:47821/";
const $ = (id) => document.getElementById(id);
const wa = window.pipHost.workArea;

function sprite(name, px = 3) {
  const rows = window.PIP_SPRITES[name] || window.PIP_SPRITES.sleeping, pal = window.PIP_PALETTE;
  let r = "";
  rows.forEach((row, y) => [...row].forEach((c, x) => c !== "." && (r += `<rect x="${x}" y="${y}" width="1" height="1" fill="${pal[c]}"/>`)));
  return `<svg width="${18 * px}" height="${18 * px}" viewBox="0 0 18 18" shape-rendering="crispEdges" aria-hidden="true">${r}</svg>`;
}

let petPos = null, bubbleHtml = null, bubbleEl = null;

function placePet(state, x, y) {
  const p = $("pip");
  if (p.dataset.state !== state || !p.firstElementChild.innerHTML) {
    p.querySelector(".pip-body").innerHTML = sprite(state);
    p.dataset.state = state;
  }
  x = Math.max(8, Math.min(innerWidth - 64, x));
  y = Math.max(8, Math.min(innerHeight - 70, y));
  const key = `${Math.round(x)},${Math.round(y)}`;
  if (key !== petPos) {
    p.classList.remove("hop");
    void p.offsetWidth;
    p.classList.add("hop");
    p.style.left = x + "px";
    p.style.top = y + "px";
    petPos = key;
  }
  return { x, y };
}

function placeBubble(b, pet, home) {
  if (!b) {
    bubbleEl?.remove();
    bubbleEl = null;
    bubbleHtml = null;
    window.pipHost.shortcuts(false);
    return;
  }
  if (b.html !== bubbleHtml) {
    if (!bubbleEl) {
      bubbleEl = document.createElement("div");
      document.body.append(bubbleEl);
    }
    bubbleEl.className = b.cls;
    bubbleEl.innerHTML = b.html;
    bubbleHtml = b.html;
    window.pipHost.shortcuts(!!bubbleEl.querySelector('[data-act="accept"],[data-act="dismiss"]'));
  }
  const w = bubbleEl.offsetWidth, h = bubbleEl.offsetHeight;
  let left = pet.x + 66, top = pet.y - 8;
  const flip = home || left + w > innerWidth - 12; // no room on the right: sit on Pip's left
  if (flip) left = pet.x - w - 14;
  if (home) top = pet.y - h + 50;
  bubbleEl.classList.toggle("flip", flip);
  bubbleEl.style.left = Math.max(8, left) + "px";
  bubbleEl.style.top = Math.max(8, Math.min(innerHeight - h - 12, top)) + "px";
}

function render(s) {
  if (!s) return;
  const home = s.pet.home;
  const pos = home ? placePet(s.pet.state, innerWidth - 96, innerHeight - 92) : placePet(s.pet.state, s.pet.x - wa.x, s.pet.y - wa.y);
  placeBubble(s.bubble, pos, home);
  const t = $("pip-thought");
  t.textContent = s.thought.text;
  t.classList.toggle("on", s.thought.on);
  $("cp-log-sum").innerHTML = s.log.sum || $("cp-log-sum").innerHTML;
  $("cp-log-list").innerHTML = s.log.list;
  $("cp-log").classList.toggle("open", s.log.open);
}

// ── Talk to the engine ───────────────────────────────────────────────────
const send = (c) => fetch(BRIDGE, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(c) }).catch(() => {});

function connect() {
  const es = new EventSource(BRIDGE);
  es.onmessage = (e) => render(JSON.parse(e.data));
  es.onerror = () => {
    es.close();
    placeBubble(null);
    placePet("sleeping", innerWidth - 96, innerHeight - 92);
    setTimeout(connect, 2000);
  };
}

document.addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (e.target.closest("#pip")) return send({ pet: 1 });
  if (e.target.closest("#cp-log-head")) return send({ log: 1 });
  if (!b || !bubbleEl?.contains(b)) return;
  const { act, choice, scope } = b.dataset;
  if (act === "steps") return bubbleEl.querySelector(".pip-steps")?.classList.toggle("open");
  if (act) send({ act });
  else if (choice) send({ choice });
  else if (scope) send({ scope });
});

window.pipHost.onKey((k) => send({ act: k }));

// Click-through everywhere except Pip, its bubble and its log.
let interactive = false;
document.addEventListener("mousemove", (e) => {
  const on = !!e.target.closest("#pip, .pip-bubble, #cp-log.open");
  if (on !== interactive) window.pipHost.interactive((interactive = on));
});

placePet("sleeping", innerWidth - 96, innerHeight - 92);
connect();
