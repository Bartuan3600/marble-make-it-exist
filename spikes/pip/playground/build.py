"""Build playground/pip-playground.html: Marble's invoice desk + the real Pip (agent/pip.js, pip.css, sprites)
+ an in-page engine (engine.js) + a "Try it" panel. One self-contained file; open it in any browser.

    python3 playground/build.py
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HERE = Path(__file__).parent
read = lambda p: (ROOT / p).read_text()

desk = read("app/index.html")
cases = json.loads(read("agent/cases.json"))

PANEL_CSS = """
:root{color-scheme:light}
#try{position:fixed;left:16px;top:16px;bottom:16px;width:286px;overflow:auto;z-index:45;box-sizing:border-box;padding:16px;
  background:#fff;border:2px solid #1B1C1F;border-radius:14px;box-shadow:5px 5px 0 #1B1C1F;font:14px/1.45 Inter,system-ui,sans-serif;color:#1B1C1F}
#try h1{display:flex;align-items:center;gap:8px;margin:0;font:600 22px 'Pixelify Sans',Inter,sans-serif}
#try p{margin:6px 0 0;color:#5F646D;font-size:13px}
#try h2{margin:16px 0 6px;font:600 15px 'Pixelify Sans',Inter,sans-serif}
#try ol{list-style:none;margin:0;padding:0;display:grid;gap:6px}
#try li button{all:unset;box-sizing:border-box;display:block;width:100%;padding:8px 10px;border:2px solid #1B1C1F;border-radius:10px;cursor:pointer;
  background:#fff;box-shadow:2px 2px 0 #1B1C1F;transition:transform .08s,box-shadow .08s}
#try li button:hover{transform:translate(-1px,-1px);box-shadow:3px 3px 0 #1B1C1F;background:#E8F8F3}
#try li button:focus-visible{outline:3px solid #3DD6B5;outline-offset:2px}
#try li b{display:block;font-size:14px}
#try li small{display:block;color:#5F646D;font-size:12.5px;line-height:1.35}
#try label{display:flex;justify-content:space-between;font-size:13px;font-weight:600}
#try input[type=range]{width:100%;accent-color:#3DD6B5}
#try .note{font-size:12px;color:#5F646D}
#try .keys{display:flex;flex-wrap:wrap;gap:6px;font-size:12.5px;color:#5F646D}
#try kbd{font:600 11px Inter,sans-serif;padding:1px 6px;border:1.5px solid currentColor;border-radius:5px}
#routines{display:grid;gap:6px}
#routines div{padding:7px 9px;border:1.5px solid #E4E5E1;border-radius:9px;font-size:12.5px}
#routines div b{display:block;font-size:13px}
#routines div.new{border-color:#3DD6B5;background:#E8F8F3}
#routines button{all:unset;cursor:pointer;color:#1E7D66;font-weight:600;font-size:12px}
#reset{all:unset;cursor:pointer;margin-top:14px;font-weight:600;font-size:13px;color:#1E7D66}
html body{margin-left:326px!important;max-width:700px!important}
@media (max-width:1100px){#try{position:static;width:auto;margin:12px}html body{margin-left:auto!important}}
"""

PANEL = """
<aside id="try" aria-label="Try Pip">
  <h1><span id="try-pip"></span>Pip playground</h1>
  <p>Marble's invoice desk with Pip on it. You play the clerk; Pip decides when to help, when to ask and when to stay out of your way.</p>
  <h2>Try a moment</h2>
  <ol id="moments"></ol>
  <h2>Timing</h2>
  <label for="dwell">Pip waits after you read a reply <span id="dwell-v">1.2 s</span></label>
  <input id="dwell" type="range" min="0.4" max="3" step="0.2" value="1.2">
  <p class="note">In Marble's recordings people pause 2.6 s here, versus 1.1 s between other steps. That pause is the only place Pip speaks.</p>
  <h2>Pip's routines</h2>
  <div id="routines"></div>
  <h2>Keys</h2>
  <div class="keys"><span><kbd>↵</kbd> accept</span><span><kbd>Esc</kbd> wave off</span><span><kbd>⌘Z</kbd> undo</span><span>click Pip: what it noticed</span></div>
  <button id="reset">↺ Start over</button>
</aside>
"""

PANEL_JS = """
{
  const $ = (id) => document.getElementById(id);
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  pack = CASES; start();
  const openCase = (id) => [...document.querySelectorAll("#queue button")].find((b) => b.textContent.startsWith(id))?.click();
  const readReply = async (id) => { openCase(id); await wait(250); $("read").click(); };
  const MOMENTS = [
    ["A clear reply", "Fern names a date. Pip hops over and offers the follow-up. Press ↵.", () => readReply("INV-204")],
    ["A vague reply", "Alder says 'soon'. Pip drafts a reminder for you to save.", () => readReply("INV-118")],
    ["An unclear reply", "Birch gives timing, no date. Pip asks instead of guessing. Pick one, then Always.", () => readReply("INV-301")],
    ["A similar case", "Oakridge is like Birch. If you taught Pip in the last step it suggests directly; otherwise it asks.", () => readReply("INV-330")],
    ["A request, not a promise", "Saltmarsh asks to resend the invoice. Pip asks, never auto-reminds.", () => readReply("INV-322")],
    ["You're already on it", "You open the reminder yourself. Pip stays asleep and says why.", async () => { await readReply("INV-317"); await wait(450); $("draft").querySelector("summary").click(); $("body").focus(); }],
  ];
  $("moments").innerHTML = MOMENTS.map(([t, s], i) => `<li><button data-i="${i}"><b>${i + 1} · ${t}</b><small>${s}</small></button></li>`).join("");
  $("moments").onclick = (e) => { const b = e.target.closest("button"); if (b) MOMENTS[b.dataset.i][2](); };
  const dw = $("dwell");
  dw.oninput = () => { window.PIP_DWELL_MS = dw.value * 1000; $("dwell-v").textContent = (+dw.value).toFixed(1) + " s"; };
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const SRC = { "demo-01": "your recorded run on INV-118", "demo-02": "your recorded run on INV-204" };
  const DO = { follow_up: "schedule a follow-up", reminder: "draft a reminder" };
  function routines() {
    $("routines").innerHTML = window.pipRoutines.map((r) =>
      `<div class="${r.learned ? "new" : ""}"><b>${esc(r.when)} → ${DO[r.do]}</b>Learned from ${esc(r.learned_from.map((x) => SRC[x] || x).join(", "))} · used ${r.times_applied}×` +
      (r.learned ? ` · <button data-id="${esc(r.id)}">Forget</button>` : "") + `</div>`).join("");
  }
  $("routines").onclick = (e) => { const b = e.target.closest("button"); if (b) window.pipForget(b.dataset.id); };
  document.addEventListener("pip-routines", routines);
  routines();
  $("reset").onclick = () => location.reload();
  const rows = PIP_SPRITES.happy, pal = PIP_PALETTE;
  let r = ""; rows.forEach((row, y) => [...row].forEach((c, x) => c !== "." && (r += `<rect x="${x}" y="${y}" width="1" height="1" fill="${pal[c]}"/>`)));
  $("try-pip").innerHTML = `<svg width="36" height="36" viewBox="0 0 18 18" shape-rendering="crispEdges" aria-hidden="true">${r}</svg>`;
}
"""

head = (
    '<meta name="claude:search" content="An interactive playground for Pip, a pixel-art pet copilot that sits on an invoice desk. '
    "You play an accounts clerk opening overdue invoices; Pip decides when to suggest a follow-up or reminder, asks when unsure, "
    'learns routines and stays quiet while you work. Like a desktop pet or Clippy, but with timing rules.">'
    '<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;600;700&family=Pixelify+Sans:wght@500;600&display=swap">'
    f"<style>{PANEL_CSS}</style>"
)
html = desk.replace("<title>Marble · Invoice desk</title>", "<title>Pip playground</title>" + head)
html = html.replace("</script></html>", "</script>" + PANEL + "".join(
    f"<script>{s}</script>" for s in [
        read("agent/pip-sprites.js"),
        f"window.PIP_CSS = {json.dumps(read('agent/pip.css'))};",
        read("playground/engine.js"),
        read("agent/pip.js"),
        f"const CASES = {json.dumps(cases)};" + PANEL_JS,
    ]
) + "</html>")
out = HERE / "pip-playground.html"
out.write_text(html)
print(f"wrote {out} ({len(html) // 1024} KB)")
