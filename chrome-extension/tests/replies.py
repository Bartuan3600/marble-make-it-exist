"""One acceptance flow for both loaded builds. Every run uses new synthetic wording."""
from uuid import uuid4

from playwright.sync_api import expect


def exercise_replies(page, *, notices, waiting, resume, inspect_offer, cancelled, saves):
    page.locator("#queue button", has_text="INV-204").click()
    page.locator("#pip-try-reply").click()
    reply = page.locator("#pip-practice-reply")
    submit = page.locator("#pip-check-reply")
    status = page.locator("#pip-reply-status")
    date = page.locator("#date")
    body = page.locator("#body")
    token = "Test-" + uuid4().hex[:12]
    first = f"{token}. Our finance team will pay on 15 December."
    weekend = f"{token}. The transfer is booked for Saturday, 19 December."
    count = len(notices())
    reply.fill(first)
    page.wait_for_timeout(1100)
    assert len(notices()) == count
    waiting.clear()
    resume.clear()
    try:
        submit.click()
        assert waiting.wait(7), "The shared notice API did not receive the submitted text"
        assert notices()[-1]["visible_text"] == first
        reply.fill(weekend)
    finally:
        resume.set()
    expect(status).to_contain_text("Reply changed")
    page.wait_for_timeout(900)
    expect(date).to_have_value("")
    assert not saves()

    def check(text):
        before = len(notices())
        reply.fill(text)
        submit.click()
        expect(status).not_to_contain_text("Checking locally", timeout=7000)
        assert len(notices()) == before + 1 and notices()[-1]["visible_text"] == text
        assert notices()[-1]["case_id"] == "INV-204"

    check(first)
    stale = inspect_offer("followup-date", "2026-12-16", "finance team will pay on 15 December")
    expect(date).to_have_value("2026-12-16")
    uncertain = "Please confirm whether you received our payment on Friday."
    reply.fill(uncertain)
    expect(date).to_have_value("")
    expect(status).to_contain_text("Reply changed")
    cancelled(stale)
    for text in (uncertain, "Friday is the management meeting, but we'll pay Monday.",
                 "We will pay on 15 December or 18 December.",
                 "We'll settle this after our board meeting next week.",
                 "We have paid this invoice already.", "The workshop was postponed to Tuesday."):
        check(text)
        expect(status).to_have_text("No suggestion for this reply.")
        expect(page.locator(".pip-pill")).to_be_hidden()
        expect(date).to_have_value("")
        assert not saves()
    print("PASS fresh reply · no implicit notice, late and reviewed edits revoked, six withheld replies", flush=True)

    check(f"{token}. Our accounts team expects to pay soon.")
    draft = inspect_offer("reminder-draft", None, "to pay soon")
    expect(body).to_have_attribute("data-pip-ghost", "true")
    reply.fill(weekend)
    expect(body).to_have_value("")
    cancelled(draft)
    check(weekend)
    current = inspect_offer("followup-date", "2026-12-21", "Saturday, 19 December")
    expect(date).to_have_value("2026-12-21")
    assert not saves()
    print("PASS one INV-204 · Tue 15 → Wed 16, local draft, Sat 19 → Mon 21, zero saves so far", flush=True)
    return token, current
