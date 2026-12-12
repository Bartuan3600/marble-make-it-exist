#!/usr/bin/env python3
"""Real-Chromium proof for issue #97: the FIRST pointer click on Run after editing the ghost preview.

Needs a Playwright Chromium: set PIP_CHROMIUM to its executable (default: Playwright's own).
Runs the REAL shared pill (browser/pip-browser.js) on the synthetic Invoice Desk against the local mock API:
    PIP_CHROMIUM=~/.cache/ms-playwright/chromium-1194/chrome-linux/chrome /workspace/scrapling-venv/bin/python \
        browser/testing/chromium_first_click_run.py
Uses real mouse clicks (mousedown -> blur/change -> mouseup -> click) for INV-118:
direct edit, clear then edit, Tab first, unchanged draft, blank draft, repeated clicks. The simulated
practice outbox must stay empty: Run only saves a draft and waits for the separate confirmation.
"""
import os
import sys
import threading
from pathlib import Path

from playwright.sync_api import sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chromium_live_edit as live  # noqa: E402  (shared server + desk helpers)

ROOT = live.ROOT
DESK = live.DESK
NEW = "Hi Alder Studio, short valid nudge about INV-118."
CLEARED_NEW = "Hi Alder Studio, written again after clearing INV-118."


def state(page):
    return page.evaluate("window.pip.getState().mode")


def run_button(page):
    return page.locator('.pip-pill .pip-btn[data-action="accept"]')


def main():
    exe = os.environ.get("PIP_CHROMIUM")
    live.PipApp.handle = live.observe
    app = live.PipApp()
    api_port, web_port = live.free_port(), live.free_port()
    os.environ["WEB_PORT"] = str(web_port)
    results = []
    with live.create_server(port=api_port, app=app) as api, live.create_server(port=web_port, app=app, web=True) as web:
        threading.Thread(target=api.serve_forever, daemon=True).start()
        threading.Thread(target=web.serve_forever, daemon=True).start()
        base = "http://127.0.0.1:%d/" % web.server_port
        api_url = "http://127.0.0.1:%d" % api.server_port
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
                    window.seq = [];
                    for (const t of ['mousedown', 'change', 'blur', 'mouseup', 'click'])
                        document.addEventListener(t, (e) => window.seq.push(t), true);
                }""", api_url)
                live.open_case(page, "INV-118", "Reminder draft")

            def executes():
                return [r for r in live.requests if r[0] == "POST" and r[1] == "/api/v1/execute"]

            def confirms():
                return [r for r in live.requests if r[0] == "POST" and r[1] == "/api/v1/confirm-send"]

            def replace(text):
                page.focus("#body")
                page.keyboard.press("ControlOrMeta+A")
                if text:
                    page.keyboard.type(text)
                else:
                    page.keyboard.press("Delete")

            def first_click(label, expect_text, tab_first=False, clicks=1):
                fresh()
                before_exec, before_conf = len(executes()), len(confirms())
                if label == "clear then edit":
                    replace("")
                    assert "(empty)" in live.card(page), live.card(page)
                    page.keyboard.type(expect_text)
                elif label == "blank":
                    replace("")
                elif expect_text is not None:
                    replace(expect_text)
                if expect_text:
                    assert expect_text in live.card(page), "preview must follow the edit: " + live.card(page)
                if tab_first:
                    page.keyboard.press("Tab")
                page.evaluate("window.seq = []")
                btn = run_button(page)
                assert btn.inner_text().strip().startswith("Run"), btn.inner_text()
                btn.click()  # real mouse: mousedown, blur/change of #body, mouseup, click
                for _ in range(clicks - 1):
                    page.mouse.down()
                    page.mouse.up()
                page.wait_for_timeout(600)
                seq = page.evaluate("window.seq")
                ex = executes()[before_exec:]
                if label == "blank":
                    assert len(ex) == 0, (label, ex)
                    assert state(page) == "offer", state(page)
                    results.append("%s: first click -> 0 execute, offer stays open (%s)" % (label, " ".join(seq)))
                else:
                    assert len(ex) == 1, "%s: first click posted %d executes (events: %s)" % (label, len(ex), seq)
                    if expect_text:
                        assert ex[0][2]["edited_values"]["reminder-draft"] == expect_text, ex
                    assert state(page) == "confirm_send", (label, state(page))
                    if not tab_first and expect_text:
                        assert "change" in seq and seq.index("mousedown") < seq.index("change") < seq.index("mouseup"), seq
                    results.append("%s: first click -> 1 execute%s, confirm_send (%s)" % (
                        label, " with edited text" if expect_text else "", " ".join(seq)))
                assert len(confirms()) == before_conf, "Run must never confirm/send"
                assert app.executor.outbox == {}, app.executor.outbox

            first_click("direct edit", NEW)
            first_click("clear then edit", CLEARED_NEW)
            first_click("Tab first", NEW, tab_first=True)
            first_click("unchanged", None)
            first_click("blank", None)
            first_click("direct edit + repeated clicks", NEW, clicks=3)
            assert not errors, errors
            browser.close()
    for r in results:
        print("OK  " + r)
    print("execute requests total:", live.count("/api/v1/execute"),
          "| confirm-send requests total:", live.count("/api/v1/confirm-send"),
          "| simulated outbox entries:", len(app.executor.outbox))


if __name__ == "__main__":
    main()
