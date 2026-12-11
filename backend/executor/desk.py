"""Trace-guided actions and receipt checks shared by the two real executors."""

from __future__ import annotations

import json
import time
from collections import Counter
from pathlib import Path

UPSTREAM = Path(__file__).resolve().parents[2] / "docs/marble-reference/upstream"
PURCHASE = UPSTREAM / "app/purchase"
CASES = {row["id"]: row for row in json.loads((PURCHASE / "cases.json").read_text("utf-8"))}
# Synthetic holdout. There is deliberately no P-105 rollout or recorded outcome.
CASES["P-105"] = {
    "id": "P-105",
    "item": "Label printers",
    "total": 760,
    "budget": 600,
    "preferred": "River Pine",
    "vendors": [
        {"name": "River Pine", "status": "Inactive"},
        {"name": "North Maple", "status": "Active"},
    ],
}
QUEUES = ("Purchasing", "Vendor review", "Budget review")
FIELDS = {"schedule_followup": "followup-date", "draft_reminder": "reminder-draft"}


def trace(workflow, name):
    path = UPSTREAM / "data" / workflow / "rollouts" / (name + ".json")
    return json.loads(path.read_text("utf-8"))["events"]


INVOICE_TRACES = [trace("invoice-follow-up", name) for name in ("demo-01", "demo-02")]
INVOICE_IDS = {events[0]["target"].split()[0] for events in INVOICE_TRACES}
PURCHASE_TRACES = {
    path.stem: trace("purchase-routing", path.stem)
    for path in sorted((UPSTREAM / "data/purchase-routing/rollouts").glob("*.json"))
}


def shared_sequence(paths, required):
    """Use only a repeated, majority-supported order of approved controls."""
    counts = Counter(tuple(path) for path in paths)
    if counts:
        order, support = counts.most_common(1)[0]
        if (
            support >= 2
            and support * 2 > sum(counts.values())
            and len(order) == len(required)
            and set(order) == set(required)
        ):
            return order, support
    raise RuntimeError("The demonstrations disagree or are missing required steps.")


def purchase_checks(case_id):
    # Exclude the current example, its clicks on a queue and all past answers.
    paths = (
        [e["node_id"] for e in events if e["type"] == "click" and e["node_id"] != "route"]
        for name, events in PURCHASE_TRACES.items()
        if name != case_id
    )
    return shared_sequence(paths, {"budget", "vendor"})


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
    preferred = case["preferred"]
    inactive = not any(v["name"] == preferred and v["status"] == "Active" for v in case["vendors"])
    if case["total"] > case["budget"]:
        if inactive:
            gap = case["total"] - case["budget"]
            return f"{case_id} is €{gap} over budget and {preferred} is inactive. Which queue first?"
        return f"{case_id} exceeds the remaining budget. Route to Budget review?"
    if inactive:
        return f"{preferred} is inactive. Route {case_id} to Vendor review?"
    return None


def actions(case_id, action, queue=None):
    """Reuse the recorded branch, substituting only this case and approved values."""
    if action == "route_purchase":
        labels = {"budget": "Check budget", "vendor": "Inspect vendors"}
        checks, _ = purchase_checks(case_id)
        for name in checks:
            yield name, labels[name]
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


class ScreenTrace:
    """Keep control identities and layout only. Always read values and coordinates afresh."""

    def __init__(self, previous, on_change):
        self.previous = previous
        self.on_change = on_change
        self.visited = []

    def matches(self, control, bounds):
        index = len(self.visited)
        step = (control, tuple(bounds))
        self.visited.append(step)
        if not self.previous:
            return False
        if index < len(self.previous) and self.previous[index] == step:
            return True
        # Switch at the current step. Never restart or repeat a previous click.
        self.previous = None
        self.on_change()
        return False


def act_on_screen(desktop, state, control, label, progress, check_active, text=None, trace=None):
    """Resolve a visible target in a screenshot and check it again immediately before use."""
    check_active()
    bounds = state["controls"][control]
    matched = trace is not None and trace.matches(control, bounds)
    frame = None if matched else desktop.screenshot()
    progress(label, frame, bounds)
    left, top, right, bottom = bounds
    x, y = (left + right) // 2, (top + bottom) // 2
    if desktop.agent and not matched:
        x, y = desktop.locate(frame, label)
        if not (left <= x < right and top <= y < bottom):
            raise RuntimeError("The model pointed outside the approved control. Stopped.")
    verify_screen(desktop, state)
    check_active()
    if text is not None:
        desktop.fill(control, text, left, y)
    else:
        desktop.click(x, y)


def run_desk(desktop, case_id, action, value, queue, progress, check_active, *, trace=None):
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
        text = value if control in ("date", "body") else None
        act_on_screen(desktop, state, control, label, progress, check_active, text, trace)
        if control in ("date", "body"):
            read_screen(desktop, lambda s: s.get("filled"))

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
