"""Optional Playwright executor for the same synthetic desks and verified steps."""

from __future__ import annotations

import importlib.util
from contextlib import ExitStack
from pathlib import Path
from tempfile import TemporaryDirectory


def probe_browser_runtime():
    installed = importlib.util.find_spec("playwright") is not None
    return {"playwright_installed": installed, "browser_ready": installed}


class BrowserDesktop:
    agent = False

    def __init__(self, watch=False):
        self.watch = watch

    def __enter__(self):
        self.stack = ExitStack()
        return self

    def __exit__(self, *_):
        self.stack.close()

    def new_page(self):
        from playwright.sync_api import sync_playwright

        pw = self.stack.enter_context(sync_playwright())
        browser = pw.chromium.launch(channel="chrome", headless=not self.watch, slow_mo=450 if self.watch else 0)
        self.stack.callback(browser.close)
        self.page = browser.new_page(viewport={"width": 1200, "height": 960}, offline=True)
        return self.page

    def open(self, html):
        tmp = self.stack.enter_context(TemporaryDirectory())
        desk = Path(tmp) / "desk.html"
        desk.write_text(html, encoding="utf-8")
        self.new_page()
        self.page.goto(desk.as_uri())
        self.page.wait_for_function("document.title.startsWith('Pip ')", timeout=5000)

    def title(self):
        return self.page.title()

    def screenshot(self):
        return self.page.screenshot()

    def click(self, x, y):
        self.page.mouse.click(x, y)

    def fill(self, control, value, left, y):
        self.page.locator("#" + control).fill(value, timeout=3000)
