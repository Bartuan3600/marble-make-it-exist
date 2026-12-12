#!/usr/bin/env python3
"""Real-Chromium proof for issue #73 (live card + inline cue while editing the ghost preview).

Needs a Playwright Chromium: set PIP_CHROMIUM to its executable (default: Playwright's own).
Runs the REAL shared pill (browser/pip-browser.js) on the synthetic Invoice Desk against the local mock API:
    python browser/testing/chromium_live_edit.py
Reproduces the three steps of the issue for INV-204 (date) and INV-118 (draft) and counts execute requests.
"""
import os
import socket
import sys
import threading
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
os.environ.setdefault("MOCK_MODE", "true")
from backend.api.server import PipApp, create_server  # noqa: E402

DESK = "docs/marble-reference/upstream/app/index.html"
requests = []
handle = PipApp.handle


def observe(self, method, path, payload=None):
    requests.append((method, path, payload))
    return handle(self, method, path, payload)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def count(path):
    return len([r for r in requests if r[0] == "POST" and r[1] == path])


def card(page):
    return page.evaluate("document.querySelector('.pip-card') ? document.querySelector('.pip-card').innerText : ''")


def cues(page):
    return page.evaluate("""[...document.querySelectorAll('.pip-edit-cue')].filter(c => !c.hidden && c.getBoundingClientRect().height > 0)
        .map(c => ({text: c.textContent, top: c.getBoundingClientRect().top, left: c.getBoundingClientRect().left,
                    prev: c.previousElementSibling ? c.previousElementSibling.tagName : null, parent: c.parentElement.tagName}))""")


def open_case(page, case_id, tag):
    page.click("#queue button:has-text('%s')" % case_id)
    page.wait_for_function("document.querySelector('#heading').textContent.includes('%s')" % case_id)
    page.click("#read")
    page.wait_for_selector(".pip-pill:not([hidden])", timeout=8000)
    page.keyboard.press("Alt+ArrowUp")
    page.wait_for_selector(".pip-card:not([hidden])")
    page.wait_for_function("document.querySelector('.pip-card').innerText.includes('%s')" % tag)


def main():
    exe = os.environ.get("PIP_CHROMIUM")
    PipApp.handle = observe
    app = PipApp()
    api_port, web_port = free_port(), free_port()
    os.environ["WEB_PORT"] = str(web_port)  # the API only allows its own origin and the practice-desk origin
    with create_server(port=api_port, app=app) as api, create_server(port=web_port, app=app, web=True) as web:
        threading.Thread(target=api.serve_forever, daemon=True).start()
        threading.Thread(target=web.serve_forever, daemon=True).start()
        base = "http://127.0.0.1:%d/" % web.server_port
        api_url = "http://127.0.0.1:%d" % api.server_port
        results = []
        with sync_playwright() as pw:
            kwargs = {"executable_path": exe} if exe else {}
            browser = pw.chromium.launch(headless=True, args=["--no-proxy-server"], **kwargs)
            page = browser.new_page(viewport={"width": 1280, "height": 900}, locale="en-US")
            errors = []
            page.on("pageerror", lambda e: errors.append(str(e)))

            def fresh():
                page.goto(base + DESK)
                page.evaluate("""async (api) => {
                    const m = await import('/browser/pip-browser.js');
                    window.pip = m.mountPipBrowser({ baseUrl: api, mockMode: false, watching: true });
                }""", api_url)

            fresh()

            # ---- INV-204: date -------------------------------------------------------------------------
            open_case(page, "INV-204", "Mon 14 Dec")
            step0 = card(page)
            assert "Mon 14 Dec" in step0 and "2026-12-14" in step0, step0
            quote0 = page.evaluate("document.querySelector('.pip-card blockquote').textContent")
            # 2. clear the date with the real keyboard (Backspace on each date segment)
            page.focus("#date")
            for _ in range(3):
                page.keyboard.press("Backspace")
                page.keyboard.press("ArrowRight")
            assert page.input_value("#date") == "", page.input_value("#date")
            c = card(page)
            assert "14 Dec" not in c and "2026-12-14" not in c, "stale card after clear: " + c
            assert "(empty)" in c, c
            cs = cues(page)
            assert len(cs) == 1 and "valid follow-up date" in cs[0]["text"], cs
            box = page.evaluate("(() => { const r = document.querySelector('#date').getBoundingClientRect(); return {bottom: r.bottom, left: r.left}; })()")
            assert cs[0]["top"] >= box["bottom"] - 1, ("cue is not below the field", cs, box)
            assert page.evaluate("document.querySelector('.pip-edit-cue').parentElement.id") == "follow"
            assert page.evaluate("document.querySelector('.pip-card blockquote').textContent") == quote0, "quote must stay separate"
            page.screenshot(path="/tmp/issue73-inv204-cleared.png")
            page.keyboard.press("Tab")  # #42: Tab never approves
            page.keyboard.press("Alt+ArrowRight")  # the one accept key: blocked by the #65 guard
            page.wait_for_timeout(300)
            assert count("/api/v1/execute") == 0, requests
            results.append("INV-204 cleared: card+cue refreshed on first input, Alt+Right -> 0 execute")
            # 3. type 17 Dec (mm/dd/yyyy segments), the card must follow
            for digits in ("12172026", "17122026"):  # macOS Chrome orders the segments by system region, not by page locale
                page.evaluate("document.activeElement.blur()")  # focus restarts on the first segment
                page.focus("#date")
                page.keyboard.type(digits)
                if page.input_value("#date") == "2026-12-17":
                    break
            assert page.input_value("#date") == "2026-12-17", page.input_value("#date")
            c = card(page)
            assert "Schedule follow-up: Thu 17 Dec" in c and "Follow-up date: 2026-12-17" in c, c
            assert "Mon 14 Dec" not in c and "2026-12-14" not in c, c
            assert cues(page) == [], cues(page)
            page.screenshot(path="/tmp/issue73-inv204-fixed.png")
            assert count("/api/v1/execute") == 0
            page.keyboard.press("Alt+ArrowRight")
            page.wait_for_function("window.pip.getState().mode !== 'offer'")
            page.wait_for_timeout(300)
            ex = [r for r in requests if r[1] == "/api/v1/execute"]
            assert len(ex) == 1 and ex[0][2]["edited_values"]["followup-date"] == "2026-12-17", ex
            assert page.evaluate("document.querySelectorAll('.pip-edit-cue').length") == 0
            results.append("INV-204 corrected: heading+field = 17 Dec, cue gone, 1 execute with 2026-12-17")

            fresh()  # new page: executed invoices are in cooldown

            # ---- INV-118: draft ------------------------------------------------------------------------
            before = count("/api/v1/execute")
            open_case(page, "INV-118", "Reminder draft")
            c = card(page)
            assert "Reminder draft: Hi" in c, c
            quote1 = page.evaluate("document.querySelector('.pip-card blockquote').textContent")
            page.focus("#body")
            page.keyboard.press("ControlOrMeta+A")
            page.keyboard.press("Delete")
            assert page.input_value("#body") == ""
            c = card(page)
            assert "Reminder draft: (empty)" in c and "Hi " not in c.split("WHY")[0], c
            cs = cues(page)
            assert len(cs) == 1 and "reminder draft" in cs[0]["text"], cs
            assert cs[0]["parent"] == "DETAILS", cs
            bb = page.evaluate("document.querySelector('#body').getBoundingClientRect().bottom")
            assert cs[0]["top"] >= bb - 1, (cs, bb)
            assert page.evaluate("document.querySelector('.pip-card blockquote').textContent") == quote1
            page.screenshot(path="/tmp/issue73-inv118-cleared.png")
            page.keyboard.press("Control+Enter")
            page.keyboard.press("Tab")
            page.keyboard.press("Alt+ArrowRight")  # blocked by the #65 guard
            page.wait_for_timeout(300)
            assert count("/api/v1/execute") == before, "blank draft must not execute"
            results.append("INV-118 cleared: card+cue refreshed on first input, Alt+Right -> 0 execute")
            # paste via a real paste event path: dispatch an InputEvent exactly like Chromium does for paste
            page.evaluate("""() => { const t = document.querySelector('#body'); t.focus();
                t.value = 'Hi Alder Studio, quick nudge about INV-118.';
                t.dispatchEvent(new InputEvent('input', {bubbles: true, inputType: 'insertFromPaste'})); }""")
            c = card(page)
            assert "Reminder draft: Hi Alder Studio, quick nudge about INV-118." in c, c
            assert cues(page) == []
            assert count("/api/v1/execute") == before
            page.keyboard.press("Alt+ArrowRight")
            page.wait_for_timeout(500)
            ex = [r for r in requests if r[1] == "/api/v1/execute"]
            assert len(ex) == before + 1 and ex[-1][2]["edited_values"]["reminder-draft"].startswith("Hi Alder Studio, quick nudge"), ex
            results.append("INV-118 pasted draft: card updated, cue gone, 1 execute after approval")

            # ---- cue is cleared by dismissal and by a case change -------------------------------------
            fresh()
            open_case(page, "INV-204", "Mon 14 Dec")
            page.fill("#date", "")
            assert len(cues(page)) == 1
            page.keyboard.press("Escape")
            assert page.evaluate("document.querySelectorAll('.pip-edit-cue').length") == 0, "cue must go on dismissal"
            page.evaluate("window.pip.openDetails()")
            assert len(cues(page)) == 1
            page.click("#queue button:has-text('INV-118')")
            assert page.evaluate("document.querySelectorAll('.pip-edit-cue').length") == 0, "cue must go on case change"
            results.append("cue removed on dismissal and on case change")
            assert not errors, errors
            browser.close()
    for r in results:
        print("OK  " + r)
    print("execute requests total:", count("/api/v1/execute"))


if __name__ == "__main__":
    main()
