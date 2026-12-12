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
    first = f"{token}. Our finance team will pay INV-204 on 15 December.\n> We paid INV-118 on 11 December."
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
    stale = inspect_offer("followup-date", "2026-12-16", "finance team will pay INV-204 on 15 December")
    expect(date).to_have_value("2026-12-16")
    mismatch = "Regarding INV-118 only. We will pay on 18 December."
    reply.fill(mismatch)
    expect(date).to_have_value("")
    expect(status).to_contain_text("Reply changed")
    cancelled(stale)
    withheld = (
        mismatch, "We will pay INV-118 on 18 December.",
        "Please confirm whether you received our payment on Friday.",
        "Friday is the management meeting, but we'll pay Monday.",
        "We will pay on 15 December or 18 December.",
        "We'll settle this after our board meeting next week.",
        "We have paid this invoice already.", "The workshop was postponed to Tuesday.",
        "Our payment cleared today. Please check your records.",
        "Our payment went through today. Please check your records.",
        "Our payment was completed today. Please check your records.",
        "We completed the transfer today.", "Payment is complete today.",
        "Our payment cleared on 8 December. Please check your records.",
        "Our payment went through on 8 December. Please check your records.",
        "Please send another copy of this invoice so we can pay on 18 December.",
        "Please send the invoice once more before we pay on 18 December.",
        "We will not pay on 18 December. The invoice is disputed.",
        "We will not pay on 11 December. We will pay on 18 December.",
    )
    for text in withheld:
        check(text)
        expect(status).to_have_text("No suggestion for this reply.")
        expect(page.locator(".pip-pill")).to_be_hidden()
        expect(page.get_by_role("button", name="Approve", exact=True)).to_have_count(0)
        expect(date).to_have_value("")
        expect(body).to_have_value("")
        assert not saves()
    print(f"PASS fresh reply · no implicit notice, stale edits revoked, {len(withheld)} withheld replies", flush=True)

    for context, promise, expected in (
        ("We have not yet paid the invoice.", "We will pay on 18 December.", "2026-12-21"),
        ("We haven’t paid it yet.", "We’ll pay on 18 December.", "2026-12-21"),
        ("We have not yet paid it.", "We will pay tomorrow.", "2026-12-09"),
    ):
        check(context + " " + promise)
        stale = inspect_offer("followup-date", expected, promise)
        expect(date).to_have_value(expected)
        reply.fill(mismatch)
        expect(date).to_have_value("")
        cancelled(stale)
    print("PASS unpaid status followed by a definite commitment · 3 reviews, 0 saves", flush=True)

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
