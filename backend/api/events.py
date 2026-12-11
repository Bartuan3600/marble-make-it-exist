"""Translate the local HTTP contract into Recall's diary and card types."""

from __future__ import annotations

STEP_FIELDS = {"session_id", "surface", "app", "window_title", "case_id", "kind", "target", "value", "ts_ms"}
STEP_KINDS = ("open", "read", "click", "type", "save", "switch")
OUTCOME_FIELDS = {"session_id", "case_id", "proposal_id", "kind", "detail", "learned_id"}
FEEDBACK = ("accepted", "waved_off", "edited", "answered", "undone")
LEARNING = ("confirm_learning", "undo_learning")


def valid_step(step):
    return (
        isinstance(step, dict)
        and step.keys() <= STEP_FIELDS
        and all(isinstance(step.get(k), str) for k in ("session_id", "app", "window_title", "target"))
        and bool(step["session_id"])
        and step.get("surface") in ("desktop", "browser")
        and step.get("kind") in STEP_KINDS
        and isinstance(step.get("case_id", ""), str)
        and len(step["target"]) <= 80
        and isinstance(step.get("value", ""), str)
        and len(step.get("value", "")) <= 120
        and type(step.get("ts_ms")) is int
        and step["ts_ms"] >= 0
    )


def observe(recall, body):
    steps = body["events"] if body.keys() == {"events"} else [body]
    if not isinstance(steps, list) or not all(valid_step(step) for step in steps):
        return 400, {"error": "Invalid observation."}
    # Validate the entire batch before recording anything. Recall handles
    # structured metadata and redacts secure fields.
    for step in steps:
        recall.record_step(step["session_id"], step)
    return 200, {"accepted": len(steps)}


def valid_outcome(event):
    if not (
        event.keys() <= OUTCOME_FIELDS
        and all(isinstance(value, str) for value in event.values())
        and event.get("session_id")
        and event.get("case_id")
        and ("proposal_id" not in event or event["proposal_id"])
    ):
        return False
    kind = event.get("kind")
    if kind in LEARNING:
        return bool(event.get("learned_id")) and (
            kind == "undo_learning" or event.get("detail", "Yes").lower() in ("yes", "just today")
        )
    # Only the executor can report a verified finish.
    return kind in FEEDBACK and "learned_id" not in event


def routine_cards(recall):
    fields = ("id", "title", "version", "status", "trust", "options_count")
    return [{k: card[k] for k in fields} for card in recall.list_routines()]


def learned_items(recall):
    # The internal records also contain the original examples and match patterns.
    return [
        {
            "id": item["id"],
            "name": item["name"],
            "routine_id": item["card_id"],
            "learned_from": ", ".join(item["learned_from"]),
            "status": item["status"],
        }
        for item in recall.list_learned()
    ]
