# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.59.0", "openai>=1.40"]
# ///
"""Invoice desk copilot: overlay.js decides WHEN to nudge, decide() decides WHAT, act() clicks and verifies.

    uv run agent/copilot.py           # opens the desk with the copilot, uses agent/cases.json
    uv run agent/copilot.py --smoke   # headless end-to-end check (resets out/learned-routines.json)
    COPILOT_CHANNEL= uv run ...       # use Playwright's bundled chromium instead of Chrome
"""
import argparse
import json
import os
import re
import time
from datetime import date, timedelta
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
HERE = Path(__file__).parent
OUT = ROOT / "out"
TODAY = date(2026, 12, 7)  # the desk's "today"
LEARNED = OUT / "learned-routines.json"  # learned routines + times_applied, merged over routines.json at load
MONTHS = "january february march april may june july august september october november december".split()
DATE_RE = re.compile(r"\b(\d{1,2})\s+(" + "|".join(MONTHS) + r")\b", re.I)
VAGUE_TIMING_RE = re.compile(r"\b(next week|next month|end of (the |this )?month|after|once)\b", re.I)
TIMING_DAYS = {"next week": 7}  # timing words with an obvious follow-up date; anything else asks the person
SITUATIONS = {  # the heuristic matcher's kinds: a routine matches a case when routine["match"] == kind
    "date": "a reply names a payment date",
    "vague_timing": "a reply gives timing but no date",
    "no_timing": "a reply has no date or timing",
}
REQUEST_RE = re.compile(r"\b(resend|send (it|us|me)|can't find|cannot find|copy of|which invoice|wrong (amount|invoice))\b|\?", re.I)
SITUATIONS["request"] = "the customer asks for something instead of promising payment"
SITUATIONS["paid"] = "the customer says they already paid"
ALWAYS_ASK = {"request", "paid"}  # never auto-act on these: no routine may match them
PAID_RE = re.compile(r"\b(already paid|we paid|have paid|has been paid|was paid|paid (this|it|that|the invoice)|payment (was|has been) (sent|made))\b", re.I)
RECORDED = {"demo-01": "INV-118", "demo-02": "INV-204"}  # Marble's recordings, so reasons read "your recorded run on INV-204"


def trace_stats() -> dict:
    """Read Marble's click traces: the pause after reading the reply is where the next click stops being obvious."""
    pauses, others, totals = [], [], []
    for f in sorted((ROOT / "data/invoice-follow-up/rollouts").glob("*.json")):
        ev = json.loads(f.read_text())["events"]
        for a, b in zip(ev, ev[1:]):
            (pauses if a["node_id"] == "b" and b["node_id"] in "cd" else others).append(b["t_ms"] - a["t_ms"])
        totals.append(ev[-1]["t_ms"] - ev[0]["t_ms"])
    avg = lambda xs: round(sum(xs) / len(xs) / 1000, 1)
    return {"pause_s": avg(pauses), "other_step_s": avg(others), "by_hand_s": avg(totals), "runs": len(totals)}


PARAMS = {
    "follow_up": {"date": "from the timing words, else ask the person"},
    "reminder": {"draft": "polite reminder asking for a concrete date"},
}


def load_routines() -> list[dict]:
    """Learned routines (newest first), then the committed ones with their saved times_applied."""
    saved = json.loads(LEARNED.read_text()) if LEARNED.exists() else []
    base = json.loads((HERE / "routines.json").read_text())
    by_id, base_ids = {r["id"]: r for r in saved}, {r["id"] for r in base}
    return [r for r in reversed(saved) if r["id"] not in base_ids] + [by_id.get(r["id"], r) for r in base]


def save_routine(r: dict):
    saved = json.loads(LEARNED.read_text()) if LEARNED.exists() else []
    OUT.mkdir(exist_ok=True)
    LEARNED.write_text(json.dumps([x for x in saved if x["id"] != r["id"]] + [r], indent=2) + "\n")


def classify(reply: str) -> tuple[str, date | None]:
    """Heuristic matcher: the situation kind, plus a follow-up date when one is obvious."""
    if PAID_RE.search(reply):
        return "paid", None
    if m := DATE_RE.search(reply):
        d = date(TODAY.year, MONTHS.index(m.group(2).lower()) + 1, int(m.group(1)))
        return "date", d if d >= TODAY else d.replace(year=d.year + 1)
    if REQUEST_RE.search(reply):
        return "request", None
    if VAGUE_TIMING_RE.search(reply):
        days = next((n for words, n in TIMING_DAYS.items() if words in reply.lower()), None)
        return "vague_timing", days and TODAY + timedelta(days=days)
    return "no_timing", None


def _rules_evidence(kind: str, reply: str) -> str | None:
    rx = {"paid": PAID_RE, "date": DATE_RE, "request": REQUEST_RE, "vague_timing": VAGUE_TIMING_RE}.get(kind)
    m = rx and rx.search(reply)
    return m.group(0) if m and m.group(0) != "?" else None


KINDS = ["date", "vague_timing", "no_timing", "request", "paid"]
LLM_SCHEMA = {
    "type": "object",
    "additionalProperties": False,
    "required": ["kind", "date", "evidence"],
    "properties": {
        "kind": {"type": "string", "enum": KINDS},
        "date": {"type": ["string", "null"], "description": "ISO YYYY-MM-DD follow-up date, only when clear"},
        "evidence": {"type": ["string", "null"], "description": "the exact short phrase from the reply that decided it"},
    },
}
LLM_PROMPT = f"""You read a customer's reply to an overdue-invoice email and classify it for an accounts-receivable clerk.
Today is {TODAY:%Y-%m-%d} ({TODAY:%A}). Weeks start on Monday.

Kinds:
- date: the customer commits to paying on a specific, resolvable day (e.g. "11 December", "this Friday", "by the 18th", "Friday after next").
- vague_timing: the customer gives timing but no exact day (e.g. "next week", "after the board meeting", "once the project closes", "next month").
- no_timing: the customer promises or implies payment with no timing at all (e.g. "we'll pay soon", "looking into it").
- request: the customer asks for something instead of promising payment (resend the invoice, a copy, wrong amount, which invoice, a question).
- paid: the customer says they already paid or the payment was already sent. This wins over everything else.

date: an ISO date (YYYY-MM-DD) for when to follow up, only when it is clear. For kind=date give the promised day.
For vague_timing give a date only if the words pin one down ("end of next week" -> that Friday; "next week" -> next Monday); otherwise null.
For no_timing, request and paid: null. Never invent a date; never return a date before today.
evidence: the exact short phrase copied from the reply that decided the kind (null if none)."""

_CLASSIFY_CACHE: dict[str, tuple[str, date | None, str | None, str]] = {}


def _langfuse_observe():
    """Langfuse tracing when LANGFUSE_* keys are set; a no-op otherwise (or if langfuse isn't installed)."""
    if not (os.environ.get("LANGFUSE_PUBLIC_KEY") and os.environ.get("LANGFUSE_SECRET_KEY")):
        return lambda f: f
    try:
        from langfuse import observe
        return observe(name="classify_llm", as_type="generation")
    except Exception:
        return lambda f: f


@_langfuse_observe()
def classify_llm(reply: str) -> tuple[str, date | None, str | None]:
    """Model reads the reply: (kind, follow-up date or None, evidence phrase or None). Raises on any failure."""
    from openai import OpenAI

    client = OpenAI(timeout=float(os.environ.get("COPILOT_LLM_TIMEOUT", "4")), max_retries=0)
    res = client.chat.completions.create(
        model=os.environ.get("COPILOT_MODEL", "gpt-4.1-mini"),
        temperature=0,
        messages=[{"role": "system", "content": LLM_PROMPT}, {"role": "user", "content": reply}],
        response_format={"type": "json_schema", "json_schema": {"name": "reply_kind", "strict": True, "schema": LLM_SCHEMA}},
    )
    out = json.loads(res.choices[0].message.content)
    kind = out["kind"]
    if kind not in KINDS:
        raise ValueError(f"unknown kind {kind!r}")
    d = date.fromisoformat(out["date"]) if out.get("date") and kind in ("date", "vague_timing") else None
    if d and d < TODAY:
        d = None
    if kind == "date" and d is None:  # a "date" we can't pin down is just timing: let the person pick
        kind = "vague_timing"
    ev = out.get("evidence")
    return kind, d, ev if ev and ev.lower() in reply.lower() else None  # only quote what the customer really wrote


def llm_enabled() -> bool:
    return bool(os.environ.get("OPENAI_API_KEY")) and os.environ.get("MOCK_MODE", "").lower() not in ("1", "true", "yes")


def read_reply(reply: str) -> tuple[str, date | None, str | None, str]:
    """(kind, date, evidence, source): the model when available, the rules otherwise. Cached per reply text."""
    if reply in _CLASSIFY_CACHE:
        return _CLASSIFY_CACHE[reply]
    mock = os.environ.get("MOCK_MODE", "").lower() in ("1", "true", "yes")
    why = "MOCK_MODE" if mock else "no OPENAI_API_KEY"
    if llm_enabled():
        try:
            t = time.time()
            kind, d, ev = classify_llm(reply)
            print(f"  [decide] llm {kind} {d or '-'} ({time.time() - t:.1f}s)")
            _CLASSIFY_CACHE[reply] = (kind, d, ev, "llm")
            return _CLASSIFY_CACHE[reply]
        except Exception as e:  # timeout, network, bad output: the rules still work
            why = f"llm failed: {type(e).__name__}"
    kind, d = classify(reply)
    print(f"  [decide] rules {kind} {d or '-'} ({why})")
    _CLASSIFY_CACHE[reply] = (kind, d, _rules_evidence(kind, reply), "rules")
    return _CLASSIFY_CACHE[reply]


def decide(case: dict, routines: list[dict]) -> dict:
    """WHAT to suggest. Pure: same case and routines, same answer.

    The reply is read by read_reply(): an LLM when OPENAI_API_KEY is set (and not MOCK_MODE), the regex rules otherwise.
    Contract: return {action: follow_up|reminder|ask, reason, source: llm|rules, routine?, date?, date_label?, draft?,
    question?, match?, situation?, evidence?}. request and paid always ask.
    A follow_up without a date means: open the follow-up panel and let the person pick the date.
    """
    reply, name, cid = case["reply"], case["name"], case["id"]
    kind, d, ev, source = read_reply(reply)
    extra = {"date": d.isoformat(), "date_label": f"{d:%a} {d.day} {d:%b}"} if d else {}
    extra["source"] = source
    if ev:
        extra["evidence"] = ev
    if kind == "date":
        extra["reason"] = f'{name} promised "{ev}".' if ev else f"{name} promised {d:%a} {d.day} {d:%b}."
    elif kind == "paid":
        extra["reason"] = f"{name} says it's already paid. Check the payment before reminding."
    elif kind == "request":
        extra["reason"] = f"{name} is asking for something, not promising payment."
    elif kind == "vague_timing":
        extra["reason"] = f"{name} gave timing but no date."
    else:
        extra["reason"] = "No payment date in the reply."
    r = None if kind in ALWAYS_ASK else next((r for r in routines if r.get("match") == kind), None)
    if r is None:
        return {
            **extra,
            "action": "ask",
            "question": f"{extra['reason']} What should I do?",
            "reason": "I never act on this alone." if kind in ALWAYS_ASK else "None of my routines cover this yet.",
            "match": kind,
            "situation": SITUATIONS[kind],
        }
    src = ", ".join("your recorded run on " + RECORDED[x] if x in RECORDED else x for x in r["learned_from"])
    extra["reason"] += f" Learned from {src}."
    if r["do"] == "reminder":
        extra["draft"] = f"Hi {name},\n\nA friendly reminder that invoice {cid} is overdue. Could you confirm a payment date?\n\nThanks!"
    if r["scope"] == "ask":
        return {"action": "ask", "question": f"Apply '{r['when']}'?", **extra}
    return {"action": r["do"], "routine": r["id"], **extra}


CURSOR_MS = 450  # ghost-cursor travel time; 0 in --smoke


def point(page, loc):
    """Glide the ghost cursor to a control first, so people can see what the agent is about to touch."""
    loc.scroll_into_view_if_needed()
    if CURSOR_MS and (b := loc.bounding_box()):
        page.evaluate("([x, y]) => window.copilotCursor(x, y)", [b["x"] + min(b["width"] / 2, 60), b["y"] + b["height"] / 2])
        page.wait_for_timeout(CURSOR_MS)
    return loc


class WrongCase(Exception):
    pass


def act(page, d: dict) -> dict:
    """Real, visible clicks on the case we decided about, then read the result back from the screen."""

    n = iter(range(2, 6))  # Pip's checklist: steps 0-1 were the person's (open account, read reply)

    def on_case(loc):  # the person may have switched cases: never touch another invoice
        if not page.locator("#heading").inner_text().endswith(d["id"]):
            raise WrongCase
        page.evaluate("i => window.copilotStep && window.copilotStep(i)", next(n))
        return point(page, loc)

    try:
        if d["action"] == "follow_up":
            on_case(page.get_by_text("Schedule follow-up", exact=True)).click()
            on_case(page.get_by_label("Follow-up date")).fill(d["date"])
            on_case(page.get_by_role("button", name="Save follow-up")).click()
            expected = "Follow-up on " + d["date"]
        else:
            on_case(page.get_by_text("Prepare reminder", exact=True)).click()
            on_case(page.get_by_label("Reminder draft")).fill(d["draft"])
            on_case(page.get_by_role("button", name="Save draft")).click()
            expected = "Reminder drafted"
    except WrongCase:
        return {"ok": False, "status": f"Stopped: {d['id']} is no longer open, nothing was saved"}
    page.evaluate("() => window.copilotStep && window.copilotStep(5)")  # check it saved
    heading, status = page.locator("#heading").inner_text(), page.locator("#status").inner_text()
    return {"ok": heading.endswith(d["id"]) and expected in status, "status": status, "case": heading}


def record(event: dict):
    """Log every reaction; 'always' saves a routine, an accepted suggestion counts toward its routine."""
    OUT.mkdir(exist_ok=True)
    with open(OUT / "copilot-feedback.jsonl", "a") as f:
        f.write(json.dumps({"t": time.time(), **event}) + "\n")
    print("  feedback:", event)
    if event.get("outcome") == "always" and event.get("match") not in ALWAYS_ASK:
        kind, do = event["match"], event["do"]
        save_routine({
            "id": f"learned-{kind}-{do}".replace("_", "-"),
            "match": kind,
            "when": SITUATIONS[kind].capitalize(),
            "do": do,
            "params": PARAMS[do],
            "scope": "always",
            "learned_from": [event["case"]],
            "confirmed_by_user": True,
            "times_applied": 0,
        })
    elif event.get("outcome") == "accepted" and event.get("routine"):
        r = next(r for r in load_routines() if r["id"] == event["routine"])
        save_routine({**r, "times_applied": r["times_applied"] + 1})


class DesktopBridge:
    """Local bridge to the always-on-top Pip window (desktop/): Pip's state streams out (SSE), its clicks come back."""

    def __init__(self, port=47821):
        import threading
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

        self.snap, self.version, self.clicks = None, 0, []
        self.cond = threading.Condition()
        bridge = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def _cors(self):
                self.send_header("Access-Control-Allow-Origin", "*")
                self.send_header("Access-Control-Allow-Headers", "content-type")

            def do_OPTIONS(self):
                self.send_response(204)
                self._cors()
                self.end_headers()

            def do_POST(self):  # a click in the Pip window
                body = self.rfile.read(int(self.headers.get("content-length", 0)) or 0)
                with bridge.cond:
                    bridge.clicks.append(json.loads(body or b"{}"))
                self.send_response(204)
                self._cors()
                self.end_headers()

            def do_GET(self):  # live state for the Pip window
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self._cors()
                self.end_headers()
                seen = -1
                try:
                    while True:
                        with bridge.cond:
                            bridge.cond.wait_for(lambda: bridge.version != seen, timeout=15)
                            seen, snap = bridge.version, bridge.snap
                        self.wfile.write(f"data: {json.dumps(snap)}\n\n".encode())
                        self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError):
                    pass

        self.server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
        self.server.daemon_threads = True
        threading.Thread(target=self.server.serve_forever, daemon=True).start()

    def publish(self, snap):
        with self.cond:
            self.snap, self.version = snap, self.version + 1
            self.cond.notify_all()

    def take_clicks(self):
        with self.cond:
            clicks, self.clicks = self.clicks, []
        return clicks


def launch_desktop():
    """Start the always-on-top Pip window (Electron). Returns the process, or None if it isn't installed."""
    import subprocess

    electron = ROOT / "desktop/node_modules/.bin/electron"
    if not electron.exists():
        print("Desktop Pip not installed (cd desktop && npm install); Pip stays inside the browser.")
        return None
    return subprocess.Popen([str(electron), str(ROOT / "desktop")], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def main():
    from playwright.sync_api import Error, sync_playwright  # lazy: decide() and its tests don't need a browser

    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--smoke", action="store_true", help="Headless end-to-end check")
    cli.add_argument("--fresh", action="store_true", help="Forget learned routines (start the demo from scratch)")
    cli.add_argument("--ui", choices=["pip", "card"], default="pip", help="pip: pixel companion (default); card: pill + card")
    cli.add_argument("--no-desktop", action="store_true", help="Keep Pip inside the browser instead of the always-on-top desktop window")
    args = cli.parse_args()
    global CURSOR_MS
    CURSOR_MS = 0 if args.smoke else CURSOR_MS
    pending = []
    if args.smoke:
        os.environ["MOCK_MODE"] = "true"  # deterministic: smoke always reads replies with the rules
    if args.smoke or args.fresh:
        LEARNED.unlink(missing_ok=True)  # repeatable: start without learned routines

    with sync_playwright() as pw:
        channel = os.environ.get("COPILOT_CHANNEL", "chrome") or None  # COPILOT_CHANNEL= uses Playwright's chromium
        browser = pw.chromium.launch(channel=channel, headless=args.smoke, slow_mo=0 if args.smoke else 120)
        size = {"width": 1440, "height": 900} if args.ui == "pip" else {"width": 1100, "height": 820}
        ctx = browser.new_context(offline=args.smoke, viewport=size)  # live runs may load Pip's pixel font
        ctx.expose_function("copilotDecide", lambda c: decide(c, load_routines()))
        ctx.expose_function("copilotAct", lambda d: pending.append(d))  # queued: act() runs in the main loop
        ctx.expose_function("copilotFeedback", record)
        stats = trace_stats()
        ctx.add_init_script(f"window.copilotTraces = {json.dumps(stats)}")
        print(f"Traces: people pause {stats['pause_s']} s after reading the reply (other steps {stats['other_step_s']} s); "
              f"a run takes {stats['by_hand_s']} s by hand.")
        desktop = args.ui == "pip" and not args.smoke and not args.no_desktop
        bridge = DesktopBridge() if desktop else None
        if bridge:
            ctx.expose_function("pipMirror", bridge.publish)
            ctx.add_init_script("window.PIP_DESKTOP = true")
        if args.ui == "pip":
            ctx.add_init_script(f"window.PIP_CSS = {json.dumps((HERE / 'pip.css').read_text())}")
            ctx.add_init_script(path=str(HERE / "pip-sprites.js"))
            ctx.add_init_script(path=str(HERE / "pip.js"))
        else:
            ctx.add_init_script(path=str(HERE / "overlay.js"))
        page = ctx.new_page()
        page.on("console", lambda m: "[copilot]" in m.text and print(" ", m.text))
        page.goto((ROOT / "app/index.html").as_uri())
        page.locator("#load").set_input_files(str(HERE / "cases.json"))

        def pump(ms):
            end = time.time() + ms / 1000
            while time.time() < end:
                page.wait_for_timeout(50)
                while pending:
                    d = pending.pop(0)
                    page.evaluate("r => window.copilotDone(r)", act(page, d))
                for c in bridge.take_clicks() if bridge else []:
                    page.evaluate("c => window.pipClick(c)", c)

        if args.smoke:
            smoke(page, pump)
            browser.close()
            return
        pip_window = launch_desktop() if desktop else None
        print("Copilot running. Open a case and click 'Read latest reply'. Close the window to quit.")
        try:
            while True:
                pump(1000)
        except (Error, KeyboardInterrupt):
            pass
        finally:
            if pip_window:
                pip_window.terminate()


def smoke(page, pump):
    def open_and_read(label):
        page.get_by_role("button", name=label).click()
        page.get_by_role("button", name="Read latest reply").click()

    for label, expected in [("INV-204 · Fern Workshop", "Follow-up on 2026-12-11"), ("INV-118 · Alder Studio", "Reminder drafted")]:
        open_and_read(label)
        page.locator("#copilot").wait_for()
        page.keyboard.press("Enter")
        pump(1500)
        status = page.locator("#status").inner_text()
        assert expected in status, (label, status)
        assert "Verified on screen" in page.locator("#copilot").inner_text()
        print(f"PASS nudge + accept + receipt: {label} → {status}")
    page.get_by_role("button", name="Undo").click()
    assert page.locator("#status").inner_text() == "Status: Open"
    print("PASS undo restores INV-118 to Open")

    open_and_read("INV-322 · Saltmarsh Co")
    page.get_by_role("button", name="Not now").wait_for()
    page.get_by_role("button", name="Not now").click()
    print("PASS customer request ('resend the invoice?') → asks, never auto-reminds")

    open_and_read("INV-301 · Birch Lane")
    page.get_by_role("button", name="Not now").wait_for()
    print("PASS ambiguous reply → asks instead of acting")

    page.get_by_role("button", name="Schedule follow-up").click()
    assert page.locator("#follow").evaluate("e => e.open") and page.locator("#date").input_value() == "2026-12-14"
    page.get_by_role("button", name="Always").click()
    pump(300)
    learned = [r for r in load_routines() if "INV-301" in r["learned_from"]]
    assert learned and learned[0]["do"] == "follow_up", learned
    print(f"PASS ask → follow-up (prefilled 'next week' = 2026-12-14) → Always saves {learned[0]['id']}")

    open_and_read("INV-330 · Oakridge Labs")
    page.locator("#copilot").wait_for()
    text = page.locator("#copilot").inner_text()
    assert "Learned from INV-301" in text and page.locator("#copilot [data-choice]").count() == 0, text
    page.keyboard.press("Enter")
    pump(300)
    assert page.locator("#follow").evaluate("e => e.open") and page.locator("#date").input_value() == ""
    r = next(r for r in load_routines() if r["id"] == learned[0]["id"])
    assert r["times_applied"] == 1, r
    print("PASS similar case → suggests directly, cites INV-301, opens follow-up for the date, times_applied=1")

    open_and_read("INV-317 · Heron Print")
    page.get_by_text("Prepare reminder", exact=True).click()  # person starts working before the dwell ends
    pump(2000)
    assert page.locator("#copilot").count() == 0
    log = page.locator("#cp-log").text_content()
    assert "Held" in log and "you opened Prepare reminder yourself" in log, log
    print("PASS decision log records why it held back:", page.locator("#cp-log-sum").inner_text())
    print("PASS stays quiet once the person takes over")

    # case safety: the person switches cases while the agent is about to act
    open_and_read("INV-204 · Fern Workshop")
    page.locator("#copilot").wait_for()
    page.keyboard.press("Enter")
    page.evaluate("() => document.querySelector('#queue button:nth-child(5)').click()")  # blocked while acting
    pump(1500)
    assert page.locator("#heading").inner_text().endswith("INV-204"), page.locator("#heading").inner_text()
    d = {"action": "follow_up", "id": "INV-204", "date": "2026-12-11"}
    page.get_by_role("button", name="INV-301 · Birch Lane").click()
    res = act(page, d)
    assert not res["ok"] and "nothing was saved" in res["status"], res
    assert page.locator("#status").inner_text() == "Status: Open"
    print("PASS case-safe: switching cases is blocked while acting, and act() refuses to touch another invoice")


if __name__ == "__main__":
    main()
