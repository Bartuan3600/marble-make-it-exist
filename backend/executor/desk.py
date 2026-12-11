"""Trace-guided actions and receipt checks shared by the two real executors."""

from __future__ import annotations

import json
import time
from pathlib import Path

UPSTREAM = Path(__file__).resolve().parents[2] / "docs/marble-reference/upstream"
PURCHASE = UPSTREAM / "app/purchase"
CASES = {row["id"]: row for row in json.loads((PURCHASE / "cases.json").read_text("utf-8"))}
QUEUES = ("Purchasing", "Vendor review", "Budget review")
FIELDS = {"schedule_followup": "followup-date", "draft_reminder": "reminder-draft"}


def trace(workflow, name):
    path = UPSTREAM / "data" / workflow / "rollouts" / (name + ".json")
    return json.loads(path.read_text("utf-8"))["events"]


INVOICE_TRACES = [trace("invoice-follow-up", name) for name in ("demo-01", "demo-02")]
INVOICE_IDS = {events[0]["target"].split()[0] for events in INVOICE_TRACES}


def purchase_html(case_id):
    template = (PURCHASE / "desk.html").read_text("utf-8")
    return template.replace("/*CASE*/ null", json.dumps(CASES[case_id]).replace("<", r"\u003c"))


def desk_html(case_id, value):
    if case_id in CASES:
        html = purchase_html(case_id)
    else:
        html = (UPSTREAM / "app/index.html").read_text("utf-8").replace("</html>", "")
    probe = Path(__file__).with_name("desk_probe.js").read_text("utf-8")
    expected = json.dumps({"caseId": case_id, "value": value}).replace("<", r"\u003c")
    return html + "<script>" + probe.replace("/*EXPECTED*/ {}", expected) + "</script>"


def question(case_id):
    case = CASES[case_id]
    if case["total"] > case["budget"]:
        return f"{case_id} exceeds the remaining budget. Route to Budget review?"
    preferred = case["preferred"]
    if not any(v["name"] == preferred and v["status"] == "Active" for v in case["vendors"]):
        return f"{preferred} is inactive. Route {case_id} to Vendor review?"
    return None


def actions(case_id, action, queue=None):
    """Reuse the recorded branch, substituting only this case and approved values."""
    if action == "route_purchase":
        controls = {"budget": "budget", "vendor": "vendor"}
        for event in trace("purchase-routing", case_id):
            if event["type"] == "click" and event["node_id"] in controls:
                yield event["node_id"], event["target"]
        if queue:
            yield queue, "Route to " + queue
        return

    save = "Save draft" if action == "draft_reminder" else "Save follow-up"
    events = next(row for row in INVOICE_TRACES if row[-1]["target"] == save)
    controls = {
        "Read latest reply": "read",
        "Schedule follow-up": "follow",
        "Prepare reminder": "draft",
        "Reminder draft": "body",
        "Follow-up date": "date",
        "Save draft": "saveDraft",
        "Save follow-up": "saveDate",
    }
    yield "account", "Open " + case_id
    for event in events[1:]:
        if event["type"] != "type":  # Type during the recorded field click.
            yield controls[event["target"]], event["target"]


def read_screen(desktop, ready):
    deadline = time.monotonic() + 4
    while time.monotonic() < deadline:
        title = desktop.title()
        if title.startswith("Marble purchase desk | "):
            # The stock desk updates its title synchronously before the next paint.
            time.sleep(0.05)
            continue
        if not title.startswith("Pip "):
            raise RuntimeError("The practice desk lost focus.")
        state, _ = json.JSONDecoder().raw_decode(title[4:])
        if ready(state):
            return state
        time.sleep(0.08)
    raise RuntimeError("Could not verify the next control or the exact saved result on screen.")


def run_desk(desktop, case_id, action, value, queue, progress, check_active):
    """All writes go through the UI. The probe only reads visible controls and results."""
    desktop.open(desk_html(case_id, value))
    for control, label in actions(case_id, action, queue):
        state = read_screen(
            desktop,
            lambda s, target=control: (
                target in s["controls"]
                and (target != "vendor" or s.get("facts") == f"Budget €{CASES[case_id]['budget']}")
            ),
        )
        if control in QUEUES:
            verify_facts(case_id, state)
        frame = desktop.screenshot()
        progress(label, frame)
        left, top, right, bottom = state["controls"][control]
        x, y = (left + right) // 2, (top + bottom) // 2
        if desktop.agent:
            x, y = desktop.locate(frame, label)
            if not (left <= x < right and top <= y < bottom):
                raise RuntimeError("The model pointed outside the approved control. Stopped.")
        check_active()
        verify_screen(desktop, state)
        if control in ("date", "body"):
            desktop.fill(control, value, left, y)
            read_screen(desktop, lambda s: s.get("filled"))
        else:
            desktop.click(x, y)

    if action == "route_purchase" and not queue:
        state = read_screen(desktop, lambda s: all(q in s["controls"] for q in QUEUES))
        verify_facts(case_id, state)
        progress("Review budget and vendors", desktop.screenshot())
        return state["facts"]

    expected = receipt_text(action, case_id, value, queue)
    state = read_screen(desktop, lambda s: s.get("receipt") == expected)
    progress("Verified on screen", desktop.screenshot())
    return state["receipt"]


def verify_screen(desktop, expected):
    title = desktop.title()
    if not title.startswith("Pip ") or json.JSONDecoder().raw_decode(title[4:])[0] != expected:
        raise RuntimeError("The active case or form changed.")


def verify_facts(case_id, state):
    case = CASES[case_id]
    facts = state.get("facts", "")
    vendors = " / ".join(v["name"] + ": " + v["status"] for v in case["vendors"])
    if facts != f"Budget €{case['budget']} | {vendors}":
        raise RuntimeError("The displayed budget or vendors changed.")


def receipt_text(action, case_id, value, queue):
    if action == "route_purchase":
        return f"{case_id} → {queue}"
    return "Reminder drafted" if action == "draft_reminder" else "Follow-up on " + value
