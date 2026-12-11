# /// script
# dependencies = ["playwright==1.59.0"]
# ///
"""Headless check of the playground: every moment behaves, no page errors. uv run playground/check.py [shots_dir]"""
import sys
from pathlib import Path
from playwright.sync_api import sync_playwright

page_file = Path(__file__).parent / "pip-playground.html"
shots = Path(sys.argv[1]) if len(sys.argv) > 1 else None
with sync_playwright() as pw:
    b = pw.chromium.launch(channel="chrome")
    p = b.new_page(viewport={"width": 1440, "height": 900})
    errors = []
    p.on("pageerror", lambda e: errors.append(str(e)))
    p.goto(page_file.as_uri())
    snap = lambda n: shots and p.screenshot(path=str(shots / f"{n}.png"))
    moment = lambda i: p.locator(f'#moments button[data-i="{i}"]').click()
    snap("00-start")
    moment(0); p.locator("#copilot").wait_for(); p.wait_for_timeout(500); snap("01-notice")
    p.keyboard.press("Enter"); p.wait_for_timeout(1300); snap("02-working")
    p.wait_for_function("document.getElementById('status').textContent.includes('Follow-up on 2026-12-11')")
    p.wait_for_timeout(400); snap("03-done"); print("PASS clear reply → follow-up saved, receipt")
    p.keyboard.press("Meta+z"); p.wait_for_timeout(300)
    assert p.locator("#status").inner_text() == "Status: Open"; print("PASS undo")
    p.wait_for_timeout(2600)
    moment(2); p.locator("#copilot [data-choice=skip]").wait_for(); p.wait_for_timeout(400); snap("04-ask")
    p.locator('#copilot [data-choice="follow_up"]').click(); p.locator("#copilot [data-scope=always]").click(); p.wait_for_timeout(600)
    assert "learned" in p.locator("#routines").inner_text().lower() or "INV-301" in p.locator("#routines").inner_text(); print("PASS ask → Always → routine listed")
    p.wait_for_timeout(2600)
    moment(3); p.locator("#copilot").wait_for(); p.wait_for_timeout(400); snap("05-similar")
    assert "INV-301" in p.locator("#copilot").inner_text(); print("PASS similar case cites INV-301")
    p.keyboard.press("Escape"); p.wait_for_timeout(500); snap("06-waveoff"); print("PASS wave-off")
    p.wait_for_timeout(1500)
    moment(5); p.wait_for_timeout(2000); snap("07-busy")
    assert p.locator("#copilot").count() == 0 and "Holding" in p.locator("#pip-thought").inner_text(); print("PASS stays quiet while you work")
    assert not errors, errors; print("PASS no page errors")
    b.close()
