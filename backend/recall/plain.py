"""Plain sentences for a routine card (#55), built by code from the card (no model).

describe(card) -> title, one sentence per option ("When the customer commits to paying on a
concrete day → set a follow-up for the next workday after that day."), the limits ("Never sends
without your click."), the trust state per option ("Does this on its own" / "Asks first") and
what was learned, each with the id to undo it. The text has no ids, no jargon and no percent.

Also the day lines (morning_line, day_summary) from real counts and the routine's plain words.
"""
from __future__ import annotations

import re
from typing import Any, Dict, List, Optional

from backend.recall import cards as cardlib
from backend.recall import trust as trustlib

TRUST_TEXT = {"auto": "Does this on its own", "ask_first": "Asks first", "always_ask": "Always asks (your choice)",
              "never": "Always waits for your click"}
LEARNED_STATUS = {"active": "on", "pending": "waiting for your OK"}


def _clause(when: str) -> str:
    t = re.split(r"\s*(?:;|:|→|->)\s*", str(when or "").strip(), maxsplit=1)[0].strip().rstrip(".")
    words = t.split()
    if words and not (len(words[0]) > 1 and words[0][1:2].isupper()):
        t = t[0].lower() + t[1:]
    return t


def action_phrase(option: dict) -> str:
    if option.get("does") and option["action"]["type"] != "schedule_followup":
        return str(option["does"])
    action = option["action"]
    atype = action["type"]
    if atype == "schedule_followup":
        n = int((action.get("date") or {}).get("workdays_after") or 1)
        return ("set a follow-up for the next workday after that day" if n == 1
                else f"set a follow-up {n} workdays after that day")
    if atype == "draft_reminder":
        return "write a reminder draft for you to check and send"
    if atype == "route_purchase":
        return f"send it to {action.get('queue')}"
    return "stay quiet"


def option_sentence(option: dict) -> str:
    if option.get("catch_all"):
        return "Anything else → stay quiet."
    return f"When {_clause(option['when'])} → {action_phrase(option)}."


def _quoted(items: List[str]) -> str:
    q = [f'"{x}"' for x in items]
    return q[0] if len(q) == 1 else ", ".join(q[:-1]) + " or " + q[-1]


def _user_phrases(phrases: List[str]) -> List[str]:
    return [p for p in phrases if not str(p).startswith("re:")][:4]


def option_extras(option: dict, base: Optional[dict]) -> List[str]:
    """Phrases the person added or removed compared with `base` (the card before their edits)."""
    if base is None or option.get("catch_all"):
        return []
    old = cardlib.option_by_id(base, option["id"]) or {}
    out = []
    for key, add_text, drop_text in (("any", "Also when they say {}.", "No longer when they say {}."),
                                     ("never_if", "Not when they say {}.", "Again also when they say {}.")):
        now = list((option.get("cues") or {}).get(key) or [])
        was = list((old.get("cues") or {}).get(key) or [])
        added = _user_phrases([p for p in now if p not in was])
        dropped = _user_phrases([p for p in was if p not in now])
        if added:
            out.append(add_text.format(_quoted(added)))
        if dropped:
            out.append(drop_text.format(_quoted(dropped)))
    if option["action"]["type"] == "draft_reminder":
        t_now, t_was = option["action"].get("template") or "", (old.get("action") or {}).get("template") or ""
        if t_now != t_was:
            extra = [ln.strip() for ln in t_now.splitlines() if ln.strip() and ln.strip() not in t_was]
            if extra:
                out.append("The draft also says: " + " ".join(extra)[:160])
    return out


def _nice(name: str) -> str:
    return str(name).replace("_", " ")


def limit_sentences(card: dict) -> List[str]:
    limits = card.get("limits") or {}
    atypes = {o["action"]["type"] for o in card["options"]}
    out = []
    if "draft_reminder" in atypes or limits.get("confirm_before_sending"):
        out.append("Never sends without your click.")
    if "schedule_followup" in atypes:
        out.append("Never sets a follow-up on a weekend, a holiday or a day that has passed.")
    if atypes & set(trustlib.UNDOABLE):
        out.append("You can undo anything it does.")
    flag = limits.get("screen_flag")
    if flag == "reply_visible":
        out.append("Stays quiet when it cannot read the reply.")
    elif limits.get("text_required") and not flag:
        out.append("Stays quiet when it cannot read the screen.")
    elif flag == "facts_visible":
        out.append("Stays quiet when the numbers are not on screen.")
    req = limits.get("required_facts") or []
    if req:
        names = [_nice(n) for n in req]
        joined = names[0] if len(names) == 1 else ", ".join(names[:-1]) + " and " + names[-1]
        out.append(f"Needs the {joined} first.")
    if not card.get("ask_model"):
        out.append("Decides by what is written on screen, never by a guess.")
    pph = limits.get("popups_per_hour")
    if isinstance(pph, int):
        out.append(f"Pops up at most {pph} time{'s' if pph != 1 else ''} an hour.")
    meta = card.get("suggested") or {}
    if card.get("status") == "draft" and meta:
        n = int(meta.get("activate_after") or 3)
        out.append(f"It asks first until you have said yes {n} times and it matches what you did before.")
    if card.get("status") == "off":
        out.append("It is off.")
    return out


def trust_text(t: Dict[str, Any]) -> str:
    if not t.get("can_be_auto"):
        return TRUST_TEXT["never"] if t.get("never_auto") in ("sends", "not_undoable") else TRUST_TEXT["ask_first"]
    if t.get("state") == "auto":
        return TRUST_TEXT["auto"]
    if t.get("choice") == "always_ask":
        return TRUST_TEXT["always_ask"]
    return TRUST_TEXT["ask_first"]


def learned_sentence(item: Dict[str, Any], card: dict) -> str:
    opt = cardlib.option_by_id(card, item.get("option_id") or "") or {"label": "this", "action": {"type": "none"}}
    kind = item.get("kind")
    if kind == "use":
        n = len(item.get("learned_from") or [])
        return f'Replies like the {n} you answered before mean "{opt["label"]}", so I {action_phrase(opt)}.'
    if kind == "stop":
        verb = {"schedule_followup": "setting follow-ups", "draft_reminder": "writing reminder drafts"}.get(
            opt["action"]["type"], "offering this")
        return f'Stops {verb} when they say "{item.get("display") or "this"}".'
    if kind == "note":
        return f'For "{opt["label"]}": {item.get("display") or "your change"}.'
    return str(item.get("name") or "")


def describe(card: dict, trust_states: List[Dict[str, Any]], learned: List[Dict[str, Any]],
             base: Optional[dict] = None) -> Dict[str, Any]:
    by_option = {t["option_id"]: t for t in trust_states}
    options = []
    for o in card["options"]:
        row: Dict[str, Any] = {"option": o["id"], "sentence": option_sentence(o)}
        extras = option_extras(o, base)
        if extras:
            row["also"] = extras
        t = by_option.get(o["id"])
        if t is not None:
            row.update(trust=trust_text(t), trust_undo_id=t["id"],
                       progress={"accepts": t["streak"], "needed": t["needed"]})
        options.append(row)
    learned_rows = []
    for item in learned:
        if item.get("kind") == "trust" or item.get("card_id") != card["id"] or item.get("status") not in LEARNED_STATUS:
            continue
        status = LEARNED_STATUS[item["status"]]
        if item.get("expires_on"):
            status = "today only"
        learned_rows.append({"sentence": learned_sentence(item, card), "status": status, "undo_id": item["id"]})
    limits = limit_sentences(card)
    status = {"active": "On", "draft": "Suggested, asks first", "off": "Off"}.get(card.get("status"), "Off")
    sentences = [card["title"] + "."]
    for row in options:
        sentences.append(row["sentence"] + (f" {row['trust']}." if row.get("trust") else ""))
        sentences += row.get("also") or []
    sentences += limits + [r["sentence"] for r in learned_rows]
    return {"title": card["title"], "status": status, "options": options, "limits": limits, "learned": learned_rows,
            "sentences": sentences}


# ------------------------------------------------------------------ day lines
def words(card: Optional[dict]) -> Dict[str, str]:
    w = (card or {}).get("words") or {}
    if w.get("item") and w.get("items"):
        return {"item": w["item"], "items": w["items"]}
    title = (card or {}).get("title") or "other work"
    return {"item": f"case for {title}", "items": f"cases for {title}"}


def does_phrase(option: dict) -> str:
    if option.get("does"):
        return str(option["does"])
    atype = option["action"]["type"]
    return {"schedule_followup": "set the follow-up", "draft_reminder": "write the reminder draft",
            "route_purchase": f"send it to {option['action'].get('queue')}"}.get(atype, "handle it")


def done_phrase(atype: str, n: int, card: Optional[dict]) -> str:
    s = "s" if n != 1 else ""
    if atype == "schedule_followup":
        return f"set {n} follow-up{s}"
    if atype == "draft_reminder":
        return f"wrote {n} reminder draft{s}"
    w = words(card)
    return f"handled {n} {w['item'] if n == 1 else w['items']}"


def join_and(parts: List[str]) -> str:
    return parts[0] if len(parts) == 1 else ", ".join(parts[:-1]) + " and " + parts[-1]
