# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.59.0"]
# ///
"""Exercise Pip and both real embedded Marble forms in a private Chrome session."""

import argparse
import os
import sys
import threading
from pathlib import Path

from playwright.sync_api import expect, sync_playwright

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from backend.api.server import PipApp, create_server


def check_blank_draft_edits(page, app, mode, shots, timeout):
    """Issue #76: a blank or whitespace-only reminder edit must not confirm, cancel or hide Undo."""
    errors, calls = [], []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.on("request", lambda r: calls.append(r.url.rsplit("/", 1)[-1])
            if r.method == "POST" and r.url.rsplit("/", 1)[-1] in {"confirm-send", "cancel"} else None)
    page.set_default_timeout(6000)
    invoice = page.frame_locator("#invoice")
    watch, offer, panel = page.locator("#watch"), page.locator("#offer"), page.locator("#panel")
    body = invoice.locator("#body")
    keep = panel.get_by_text("Keep draft", exact=True)
    send = panel.get_by_text("Confirm & Send", exact=True)
    undo = panel.get_by_text("Undo", exact=True)
    correction = panel.locator("#draft-correction")
    ambient = page.locator("#ambient")
    outbox_before = len(app.executor.outbox)

    def save_draft():
        page.reload()
        expect(watch).to_be_enabled(timeout=20000)
        watch.click()
        invoice.get_by_text("INV-118 · Alder Studio").click()
        invoice.locator("#read").click()
        expect(offer).to_be_visible()
        offer.click()
        panel.get_by_role("button", name="Save draft").click()
        expect(send).to_be_visible(timeout=timeout)
        expect(ambient).to_have_text("Waiting for your choice")
        expect(invoice.locator("#status")).to_have_text("Status: Reminder drafted")
        expect(undo).to_be_visible()
        calls.clear()

    def expect_recoverable(edit):
        expect(correction).to_be_visible()
        expect(correction).to_contain_text("reminder")
        expect(body).to_be_focused()
        expect(body).to_have_value(edit)
        expect(body).to_have_attribute("aria-invalid", "true")
        expect(invoice.locator("#status")).to_have_text("Status: Reminder drafted")
        expect(panel.locator("h2")).to_have_text("Send this reminder to the practice outbox?")
        expect(keep).to_be_visible()
        expect(send).to_be_visible()
        expect(undo).to_be_visible()
        expect(panel.get_by_text("Stopped")).to_have_count(0)
        page.wait_for_timeout(300)
        assert calls == [], calls
        assert len(app.executor.outbox) == outbox_before

    # Blank and whitespace-only edits on both buttons, then Undo straight from the invalid state.
    save_draft()
    saved = body.input_value()
    assert saved.strip()
    for button in (keep, send):
        for edit in ("", "   \n \t"):
            body.fill(edit)
            button.click()
            expect_recoverable(edit)
    if shots:
        page.screenshot(path=shots / "blank-draft-correction.png", full_page=True)
    undo.click()
    expect(invoice.locator("#status")).to_have_text("Status: Open")
    expect(correction).to_have_count(0)
    expect(undo).to_have_count(0)
    expect(ambient).to_have_text("Undone · previous values restored")
    assert "confirm-send" not in calls and len(app.executor.outbox) == outbox_before, calls
    print("Blank Keep draft / Confirm & Send keep the draft and Undo, without confirm-send or cancel", flush=True)

    # A corrected draft is kept exactly once, with the edited text and Undo still available.
    save_draft()
    body.fill("")
    keep.click()
    expect_recoverable("")
    body.fill("Corrected practice reminder")
    expect(correction).to_have_count(0)
    expect(body).not_to_have_attribute("aria-invalid", "true")
    keep.dblclick()
    expect(panel.locator("h2")).to_have_text("Reminder drafted", timeout=timeout)
    expect(ambient).to_have_text("Saved · all done")
    expect(undo).to_be_visible()
    expect(body).to_have_value("Corrected practice reminder")
    expect(invoice.locator("#status")).to_have_text("Status: Reminder drafted")
    page.wait_for_timeout(300)
    assert calls == ["confirm-send"], calls
    assert len(app.executor.outbox) == outbox_before
    undo.click()
    expect(invoice.locator("#status")).to_have_text("Status: Open")

    # Confirm & Send still needs its own explicit confirmation after a corrected edit.
    save_draft()
    body.fill("   ")
    send.click()
    expect_recoverable("   ")
    body.fill("Corrected practice reminder")
    expect(correction).to_have_count(0)
    send.click()
    expect(invoice.locator("#status")).to_have_text("Status: Reminder sent (simulation)", timeout=timeout)
    page.wait_for_timeout(300)
    assert calls == ["confirm-send"], calls
    assert len(app.executor.outbox) == outbox_before + 1
    app.executor.outbox.clear()
    assert not errors, errors
    print("Corrected draft kept exactly once, corrected send confirmed, practice outbox checked", flush=True)


def exercise(page, app, mode, shots):
    errors = []
    notices = []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.on("request", lambda r: notices.append(r) if r.url.endswith("/notice") else None)
    page.set_default_timeout(6000)
    timeout = 180000 if mode == "cua" else 30000
    invoice = page.frame_locator("#invoice")
    purchase = page.frame_locator("#purchase")
    watch, offer = page.locator("#watch"), page.locator("#offer")
    panel = page.locator("#panel")

    def capture(name):
        if shots:
            page.screenshot(path=shots / (name + ".png"), full_page=True)

    def verify_mode():
        expected = {
            "mock": "Offline replay",
            "browser": "Chrome · trace replay",
            "cua": "Cua · trace replay",
        }
        expect(page.locator("#mode")).to_have_text(expected[mode])
        if mode != "mock":
            expect(page.locator("#view")).to_be_visible()

    expect(watch).to_be_enabled(timeout=20000)
    expect(watch).to_have_attribute("aria-checked", "false")
    capture("start")
    invoice.get_by_text("INV-204 · Fern Workshop").click()
    invoice.locator("#read").click()
    page.wait_for_timeout(800)
    assert not notices
    watch.click()
    invoice.locator("#read").click()
    invoice.locator("#draft summary").click()
    invoice.locator("#body").fill("I am still typing")
    page.wait_for_timeout(800)
    assert not notices
    invoice.get_by_text("INV-118 · Alder Studio").click()
    invoice.locator("#read").click()
    expect(offer).to_be_visible()
    page.keyboard.press("Escape")
    invoice.locator("#read").click()
    page.wait_for_timeout(800)
    expect(offer).to_be_hidden()
    assert len(notices) == 1

    invoice.get_by_text("INV-204 · Fern Workshop").click()
    invoice.locator("#read").click()
    expect(offer).to_be_visible()
    expect(invoice.locator("#date")).to_have_value("")
    capture("offer")
    offer.click()
    expect(invoice.locator("#date")).to_have_value("2026-12-14")
    capture("preview")
    invoice.locator("#date").fill("2026-12-15")
    panel.get_by_role("button", name="Save follow-up").click()
    expect(invoice.locator("#status")).to_have_text("Status: Follow-up on 2026-12-15", timeout=timeout)
    verify_mode()
    panel.get_by_text("Undo", exact=True).click()
    expect(invoice.locator("#status")).to_have_text("Status: Open")
    expect(invoice.locator("#date")).to_have_value("")
    print("Quiet gates, edited date and undo passed", flush=True)

    page.reload()
    expect(watch).to_be_enabled(timeout=20000)
    watch.click()
    invoice.get_by_text("INV-118 · Alder Studio").click()
    invoice.locator("#read").click()
    offer.click()
    capture("draft")
    panel.get_by_role("button", name="Save draft").click()
    send = panel.get_by_text("Confirm & Send", exact=True)
    expect(send).to_be_visible(timeout=timeout)
    expect(invoice.locator("#status")).to_have_text("Status: Reminder drafted")
    verify_mode()
    capture("confirm")
    invoice.locator("#body").fill("Edited practice reminder")
    send.click()
    expect(invoice.locator("#status")).to_have_text("Status: Reminder sent (simulation)")
    expect(panel.get_by_text("Undo", exact=True)).to_have_count(0)
    print("Draft and explicit practice confirmation passed", flush=True)

    check_blank_draft_edits(page, app, mode, shots, timeout)

    page.reload()
    expect(watch).to_be_enabled(timeout=20000)
    watch.click()
    page.locator("#purchases").click()
    purchase.locator("#budget").click()
    purchase.locator("#vendor").click()
    offer.click()
    panel.get_by_text("Check request").click()
    choice = panel.get_by_text("Vendor review", exact=True)
    expect(choice).to_be_visible(timeout=timeout)
    verify_mode()
    expect(purchase.locator("#receipt")).to_have_text("Not routed")
    capture("ask")
    choice.click()
    expect(purchase.locator("#receipt")).to_have_text("P-104 → Vendor review", timeout=timeout)
    verify_mode()
    capture("routed")
    assert not errors, errors
    print("Purchase pause, queue choice and verified receipt passed", flush=True)

    page.locator("#next-case").click()
    expect(watch).to_be_enabled(timeout=20000)
    expect(purchase.locator("#item")).to_contain_text("P-105")
    expect(watch).to_have_attribute("aria-checked", "false")
    watch.click()
    purchase.locator("#budget").click()
    purchase.locator("#vendor").click()
    offer.click()
    panel.get_by_text("Check request").click()
    expect(panel.locator("h2")).to_contain_text("€160 over budget", timeout=timeout)
    expect(panel.locator("h2")).to_contain_text("inactive")
    expect(purchase.locator("#receipt")).to_have_text("Not routed")
    panel.get_by_role("button", name="Budget review").click()
    expect(purchase.locator("#receipt")).to_have_text("P-105 → Budget review", timeout=timeout)
    verify_mode()
    assert not errors, errors
    print("Unseen P-105, two exceptions and verified operator choice passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mode", choices=["mock", "browser", "cua"], default="mock")
    parser.add_argument("--shots", type=Path)
    args = parser.parse_args()
    # Automated tests never use the model or send traces.
    for key in ("OPENAI_API_KEY", "LANGFUSE_PUBLIC_KEY", "LANGFUSE_SECRET_KEY"):
        os.environ.pop(key, None)
    os.environ.update(MOCK_MODE=str(args.mode == "mock"), PIP_EXECUTOR=args.mode)
    app = PipApp()
    with create_server(port=0, web=True, app=app) as server, sync_playwright() as pw:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        browser = pw.chromium.launch(channel="chrome")
        try:
            page = browser.new_page(viewport={"width": 1366, "height": 900})
            if args.mode == "cua":
                app.executor.prepare_live()
            page.goto(f"http://127.0.0.1:{server.server_port}/")
            exercise(page, app, args.mode, args.shots)
        except Exception:
            print(page.locator("aside").inner_text(), flush=True)
            raise
        finally:
            app.executor.close()
            browser.close()
            server.shutdown()
            thread.join()


if __name__ == "__main__":
    main()
