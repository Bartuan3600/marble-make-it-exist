"""Hand-over (#101): when a run stops or Pip is unsure midway, tell the person where things stand.

Built by code from the card's workflow, the diary and the last offer: what is done (ticked), what is
left, the value Pip would have used, why it stopped (a reason enum -> one plain sentence) and what
the person can do next. Plain sentences only: no ids beyond the case id, and no screen text beyond
the evidence quote the person already saw on the offer.
"""
from __future__ import annotations

from datetime import date
from typing import Any, Dict, List, Optional

from backend.recall.dates import short_label

TICK = "✓"
REASONS = {
    "user_stopped": "You stopped the run.",
    "run_failed": "The run broke off before the end.",
    "unsure": "I was not sure enough to go on by myself.",
    "screen_changed": "The screen changed while I was working.",
    "needs_input": "I need an answer from you to go on.",
    "send_waiting": "The draft is waiting for your Confirm & Send.",
    "timeout": "It took too long, so I stopped.",
    "in_progress": "The run has not reported back yet.",
    "not_started": "Nothing has run yet.",
    "finished": "It is done.",
    "undone": "You undid it.",
}
STOP_REASONS = ("user_stopped", "run_failed", "unsure", "screen_changed", "needs_input", "send_waiting", "timeout")
DEFAULT_FOR_KIND = {"stopped": "user_stopped", "failed": "run_failed"}


def reason_enum(reason: Any, default: str = "run_failed") -> str:
    r = str(reason or "").strip().lower().replace(" ", "_").replace("-", "_")
    if r in STOP_REASONS:
        return r
    return DEFAULT_FOR_KIND.get(r, default)


def path(card: dict, option_id: Optional[str]) -> List[Dict[str, Any]]:
    """Workflow nodes this option walks through: unconditional edges, or the edge whose condition names it.
    Each node: {label, act} where act marks the node reached through the option's own edge."""
    wf = card.get("workflow") or {}
    nodes = {n["id"]: n for n in wf.get("nodes") or []}
    if not nodes:
        return []
    out, seen = [], set()
    cur = (wf.get("nodes") or [])[0]["id"]
    act_from_edge = False
    while cur in nodes and cur not in seen:
        seen.add(cur)
        out.append({"label": nodes[cur]["label"], "act": act_from_edge})
        nxt, act_from_edge = None, False
        for e in wf.get("edges") or []:
            if e.get("from") != cur:
                continue
            cond = e.get("condition")
            ids = cond if isinstance(cond, list) else ([cond] if cond else [])
            if ids and option_id in ids:
                nxt, act_from_edge = e["to"], True
                break
            if not ids and nxt is None:
                nxt = e["to"]
        cur = nxt
    if out and not any(n["act"] for n in out):
        out[-1]["act"] = True  # no conditional edge: the last step is the action
    return out


def value_sentence(action_type: str, proposal: Dict[str, Any]) -> Optional[str]:
    ghosts = {g.get("field_id"): g.get("value") for g in proposal.get("ghost_fields") or []}
    if action_type == "schedule_followup" and ghosts.get("followup-date"):
        try:
            day = short_label(date.fromisoformat(str(ghosts["followup-date"])))
        except ValueError:
            return None
        return f"I would have set the follow-up to {day}."
    if action_type == "draft_reminder" and ghosts.get("reminder-draft"):
        return "I would have used the reminder draft I showed you."
    if action_type == "route_purchase":
        what = str(proposal.get("what") or "")
        if "→" in what:
            return f"I would have sent it to {what.split('→')[-1].strip()}."
    return None


def build(case_id: str, card: Optional[dict], offer: Dict[str, Any], outcomes: List[Dict[str, Any]],
          stop: Optional[Dict[str, Any]]) -> Dict[str, Any]:
    """offer: the remembered last offer (diary memory), outcomes: diary lines of this case after it,
    stop: the last `stopped` diary line (detail.reason, detail.step_index) or None."""
    proposal = dict(offer.get("proposal") or {})
    atype = str(proposal.get("action_type") or "none")
    kinds = [e["kind"] for e in outcomes]
    last = next((k for k in reversed(kinds) if k in ("finished", "stopped", "undone")), None)
    finished = last == "finished"
    if finished:
        reason = "finished"
    elif last == "undone":
        reason = "undone"
    elif stop is not None and last == "stopped":
        reason = reason_enum((stop.get("detail") or {}).get("reason"))
    elif proposal.get("decision") == "ask_mid_run":
        reason = "needs_input"
    elif proposal.get("kind") == "question":
        reason = "unsure"
    elif any(k in ("accepted", "edited", "answered") for k in kinds):
        reason = "send_waiting" if atype == "draft_reminder" and not finished else "in_progress"
    else:
        reason = "not_started"
    steps = path(card, offer.get("option_id")) if card else []
    act_i = next((i for i, s in enumerate(steps) if s["act"]), len(steps))
    out_steps = [{"label": s["label"], "done": bool(finished or i < act_i)} for i, s in enumerate(steps)]
    done = [f"{TICK} {s['label']}" for s in out_steps if s["done"]]
    left = [s["label"] for s in out_steps if not s["done"]]
    value = None if finished else value_sentence(atype, proposal)
    nxt: List[str] = []
    if left:
        nxt.append(f"Finish \"{left[0]}\" yourself" + (", the value is above." if value else "."))
        nxt.append("Or open the case again and I will offer it once more.")
    if reason == "send_waiting":
        nxt = ["Read the draft, then press Confirm & Send, or change it first."]
    if reason == "needs_input":
        nxt = ["Answer my question on the case, then I go on."]
    sentences = [f"Where {case_id} stands: {REASONS[reason]}"]
    if done:
        sentences.append("Done: " + "; ".join(s["label"] for s in out_steps if s["done"]) + ".")
    if left:
        sentences.append("Left: " + "; ".join(left) + ".")
    if value:
        sentences.append(value)
    sentences += nxt
    out = {"case_id": case_id, "routine_name": (card or {}).get("title"), "reason": reason,
           "reason_text": REASONS[reason], "steps": out_steps, "done": done, "left": left, "value_text": value,
           "evidence_quote": proposal.get("evidence_quote"), "next": nxt, "sentences": sentences,
           "finished": bool(finished)}
    idx = (stop or {}).get("detail", {}) or {}
    if isinstance(idx.get("step_index"), int):
        out["stopped_at_step"] = idx["step_index"]
    return out


def nothing(case_id: str) -> Dict[str, Any]:
    return {"case_id": case_id, "routine_name": None, "reason": "not_started", "reason_text": REASONS["not_started"],
            "steps": [], "done": [], "left": [], "value_text": None, "evidence_quote": None, "next": [],
            "sentences": [f"I have nothing started for {case_id}."], "finished": False}
