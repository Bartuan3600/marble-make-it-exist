"""Routine cards: load + validate, read facts, check options, export to Marble.

A routine card (backend/recall/routines/<id>.json) is plain data that a person can
edit. This module is the only code that understands the card format; the engine
asks it "which options fit this screen?" and builds the Proposal itself.

Nothing in a card is executed: phrases are matched as words, optional patterns
(`re:` prefix) are compiled as regular expressions, actions come from a fixed list.
"""
from __future__ import annotations

import json
import re
import string
from dataclasses import dataclass, field
from datetime import date
from functools import lru_cache
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

from backend.recall.dates import find_all_dates, find_payment_date, sentence_around, short_label

SCHEMA_VERSION = 1
REPO_ROOT = Path(__file__).resolve().parents[2]
ROUTINES_DIR = Path(__file__).resolve().parent / "routines"

STATUSES = ("active", "draft", "off")
TRUST_LEVELS = ("ask_first", "auto_when_sure")
SURFACES = ("browser", "desktop")
ACTION_TYPES = ("schedule_followup", "draft_reminder", "route_purchase", "none")
FACT_TYPES = ("date", "money", "text", "name", "status_list", "status_of", "other_has_status")
DERIVED_FACT_TYPES = ("status_of", "other_has_status")
SCREEN_FLAGS = ("reply_visible", "facts_visible")
FACT_OPERATORS = ("is", "above", "at_most", "equals")
SLUG_RE = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
PILL_TEMPLATE_MAX = 48  # the engine still clips the rendered pill to 48 with the key hint
LABEL_MAX = 40

_KEYS = {
    "card": ({"schema_version", "id", "version", "status", "trust", "confirmed_by_user", "learned_from", "title",
              "question", "ask_model", "where", "workflow", "facts", "options", "limits", "thresholds"},
             {"notes", "case_records", "suggested", "words", "trust_after", "manual_seconds"}),
    "where": ({"surfaces", "workflow_hint"}, {"case_id_pattern", "signals", "min_score", "notes"}),
    "signals": (set(), {"apps", "windows", "urls", "text"}),
    "workflow": ({"nodes", "edges"}, {"open_question", "read_pause_after_node", "notes"}),
    "node": ({"id", "label"}, set()),
    "edge": ({"from", "to"}, {"condition"}),
    "fact": ({"name", "type", "description"},
             {"find", "case_sensitive", "strip_words", "first_of", "of", "in", "list", "except", "status",
              "case_record_field", "notes"}),
    "option": ({"id", "label", "when", "precedence", "action", "why"},
               {"cues", "catch_all", "always_ask", "safe_when_unsure", "operator_must_confirm", "quote_must_have_cue",
                "pill", "what",
                "ask", "alternatives", "learned_from", "origin", "quote_from", "examples", "notes",
                "auto_after", "manual_seconds", "does"}),
    "cues": (set(), {"any", "unclear_if", "never_if", "facts"}),
    "fact_condition": ({"fact"}, set(FACT_OPERATORS)),
    "action": ({"type"}, {"date", "template", "queue", "silent_reason"}),
    "date_rule": ({"next_workday_after"}, {"workdays_after"}),
    "words": ({"item", "items"}, set()),
    "limits": (set(), {"screen_flag", "text_required", "hidden_reason", "required_facts", "missing_facts_reason",
                       "confirm_before_sending", "popups_per_hour", "notes"}),
    "thresholds": ({"offer", "ask"}, set()),
    "case_records": ({"file", "id_field"}, set()),
    "example": ({"says", "expect"}, {"not", "case_id", "case_title", "followup", "source", "today", "notes"}),
}
TRUST_AFTER = 3  # accepts without edits before an option may do its work on its own (card trust_after / option auto_after)
WORKDAYS_MAX = 10
MANUAL_SECONDS_MAX = 36000
BASE_PLACEHOLDERS = {"case_id", "case_title", "label", "queue", "followup_date", "followup_date_label", "past_feedback"}


class CardError(ValueError):
    """A card failed validation. The message lists every problem with its location."""


# ----------------------------------------------------------------- validation
class _Checker:
    def __init__(self, source: str) -> None:
        self.source = source
        self.errors: List[str] = []

    def err(self, path: str, msg: str) -> None:
        self.errors.append(f"{path}: {msg}")

    def keys(self, obj: Any, kind: str, path: str) -> bool:
        if not isinstance(obj, dict):
            self.err(path, f"must be an object, got {type(obj).__name__}")
            return False
        required, optional = _KEYS[kind]
        for k in sorted(required - set(obj)):
            self.err(path, f"missing required field '{k}'")
        unknown = sorted(set(obj) - required - optional)
        if unknown:
            allowed = ", ".join(sorted(required | optional))
            self.err(path, f"unknown field(s) {unknown} (allowed: {allowed})")
        return True

    def text(self, obj: dict, key: str, path: str, required: bool = True, max_len: Optional[int] = None) -> None:
        if key not in obj:
            return
        v = obj[key]
        if not isinstance(v, str) or (required and not v.strip()):
            self.err(f"{path}.{key}", "must be a non-empty text")
        elif max_len and len(v) > max_len:
            self.err(f"{path}.{key}", f"is {len(v)} characters, max {max_len}")

    def str_list(self, obj: dict, key: str, path: str, non_empty: bool = False) -> List[str]:
        if key not in obj:
            return []
        v = obj[key]
        if not isinstance(v, list) or not all(isinstance(x, str) and x.strip() for x in v):
            self.err(f"{path}.{key}", "must be a list of non-empty texts")
            return []
        if non_empty and not v:
            self.err(f"{path}.{key}", "must not be empty")
        return v

    def pattern(self, p: str, path: str, groups: int = 0, case_sensitive: bool = False) -> None:
        try:
            rx = compile_phrase(p, case_sensitive)
        except re.error as exc:
            self.err(path, f"pattern {p!r} is not a valid regular expression ({exc})")
            return
        if groups and rx.groups < groups:
            self.err(path, f"pattern {p!r} needs {groups} capture group(s) in ( ), has {rx.groups}")

    def template(self, value: Any, path: str, allowed: set) -> None:
        if not isinstance(value, str) or not value.strip():
            self.err(path, "must be a non-empty text")
            return
        try:
            names = [f for _, f, _, _ in string.Formatter().parse(value) if f is not None]
        except ValueError as exc:
            self.err(path, f"has broken {{placeholders}} ({exc})")
            return
        for n in names:
            if n not in allowed:
                self.err(path, f"unknown placeholder {{{n}}} (allowed: {', '.join(sorted(allowed))})")


def _whole(c: "_Checker", obj: dict, key: str, path: str, lo: int, hi: int) -> None:
    v = obj.get(key)
    if key in obj and (not isinstance(v, int) or isinstance(v, bool) or not lo <= v <= hi):
        c.err(f"{path}.{key}", f"must be a whole number from {lo} to {hi}")


def _seconds(c: "_Checker", obj: dict, path: str) -> None:
    v = obj.get("manual_seconds")
    if "manual_seconds" in obj and (not isinstance(v, (int, float)) or isinstance(v, bool)
                                    or not 0 <= v <= MANUAL_SECONDS_MAX):
        c.err(f"{path}.manual_seconds", f"must be a number of seconds from 0 to {MANUAL_SECONDS_MAX}")


def validate_card(card: Any, source: str = "card") -> dict:
    """Return the card if valid, else raise CardError listing every problem."""
    c = _Checker(source)
    if not c.keys(card, "card", "card"):
        raise CardError(f"{source}: " + "; ".join(c.errors))
    if card.get("schema_version") != SCHEMA_VERSION:
        c.err("card.schema_version", f"must be {SCHEMA_VERSION}, got {card.get('schema_version')!r}")
    cid = card.get("id")
    if not isinstance(cid, str) or not SLUG_RE.match(cid):
        c.err("card.id", "must be lower-case letters, digits, '-' or '_' (e.g. invoice-follow-up)")
    if not isinstance(card.get("version"), int) or isinstance(card.get("version"), bool) or card.get("version", 0) < 1:
        c.err("card.version", "must be a whole number >= 1")
    if card.get("status") not in STATUSES:
        c.err("card.status", f"must be one of {', '.join(STATUSES)}")
    if card.get("trust") not in TRUST_LEVELS:
        c.err("card.trust", f"must be one of {', '.join(TRUST_LEVELS)}")
    if not isinstance(card.get("confirmed_by_user"), bool):
        c.err("card.confirmed_by_user", "must be true or false")
    elif card.get("status") == "active" and not card["confirmed_by_user"]:
        c.err("card.status", "an active card must be confirmed by a person first (confirmed_by_user: true); "
                             "leave new or generated cards as 'draft'")
    if card.get("trust") == "auto_when_sure" and card.get("confirmed_by_user") is not True:
        c.err("card.trust", "auto_when_sure needs confirmed_by_user: true")
    if not isinstance(card.get("ask_model"), bool):
        c.err("card.ask_model", "must be true or false")
    card_runs = set(c.str_list(card, "learned_from", "card"))
    if "suggested" in card and not isinstance(card["suggested"], dict):
        c.err("card.suggested", "must be an object (lifecycle of a suggested routine)")
    c.text(card, "title", "card")
    c.text(card, "question", "card")
    if "words" in card and c.keys(card["words"], "words", "card.words"):
        c.text(card["words"], "item", "card.words", max_len=40)
        c.text(card["words"], "items", "card.words", max_len=40)
    _whole(c, card, "trust_after", "card", 1, 20)
    _seconds(c, card, "card")

    # where
    where = card.get("where")
    if c.keys(where, "where", "card.where"):
        surfaces = c.str_list(where, "surfaces", "card.where", non_empty=True)
        for s in surfaces:
            if s not in SURFACES:
                c.err("card.where.surfaces", f"{s!r} is not one of {', '.join(SURFACES)}")
        c.text(where, "workflow_hint", "card.where")
        if "case_id_pattern" in where:
            c.pattern("re:" + str(where["case_id_pattern"]), "card.where.case_id_pattern")
        if "signals" in where and c.keys(where["signals"], "signals", "card.where.signals"):
            for k in _KEYS["signals"][1]:
                c.str_list(where["signals"], k, "card.where.signals")
        if "min_score" in where and (not isinstance(where["min_score"], int) or where["min_score"] < 1):
            c.err("card.where.min_score", "must be a whole number >= 1")

    # facts
    fact_types: Dict[str, str] = {}
    facts = card.get("facts")
    if not isinstance(facts, list):
        c.err("card.facts", "must be a list (may be empty)")
        facts = []
    for i, f in enumerate(facts):
        p = f"card.facts[{i}]"
        if not c.keys(f, "fact", p):
            continue
        name, ftype = f.get("name"), f.get("type")
        if not isinstance(name, str) or not SLUG_RE.match(name):
            c.err(f"{p}.name", "must be lower-case letters, digits or '_'")
            continue
        if name in fact_types:
            c.err(f"{p}.name", f"duplicate fact name {name!r}")
        if ftype not in FACT_TYPES:
            c.err(f"{p}.type", f"{ftype!r} is not one of {', '.join(FACT_TYPES)}")
            continue
        c.text(f, "description", p)
        cs = bool(f.get("case_sensitive"))
        if ftype in ("money", "text", "name", "status_list"):
            pats = c.str_list(f, "find", p, non_empty=(ftype != "name"))
            for j, pat in enumerate(pats):
                c.pattern(pat if pat.startswith("re:") else "re:" + pat, f"{p}.find[{j}]",
                          groups=2 if ftype == "status_list" else 1, case_sensitive=cs)
        if ftype == "name" and "first_of" in f and fact_types.get(f["first_of"]) != "status_list":
            c.err(f"{p}.first_of", "must name an earlier status_list fact")
        if ftype == "status_of":
            if fact_types.get(f.get("of")) not in ("name", "text"):
                c.err(f"{p}.of", "must name an earlier name/text fact")
            if fact_types.get(f.get("in")) != "status_list":
                c.err(f"{p}.in", "must name an earlier status_list fact")
        if ftype == "other_has_status":
            if fact_types.get(f.get("list")) != "status_list":
                c.err(f"{p}.list", "must name an earlier status_list fact")
            if fact_types.get(f.get("except")) not in ("name", "text"):
                c.err(f"{p}.except", "must name an earlier name/text fact")
            c.text(f, "status", p)
            if "status" not in f:
                c.err(p, "missing required field 'status'")
        if "case_record_field" in f and ftype in DERIVED_FACT_TYPES:
            c.err(f"{p}.case_record_field", "derived facts are computed, they cannot come from a case record")
        fact_types[name] = ftype
    placeholders = BASE_PLACEHOLDERS | set(fact_types) | {n + "_label" for n, t in fact_types.items() if t == "date"}

    # options
    options = card.get("options")
    option_ids: List[str] = []
    if not isinstance(options, list) or len(options) < 2:
        c.err("card.options", "must be a list with at least one real option and the catch-all")
        options = options if isinstance(options, list) else []
    catch_alls = 0
    for i, o in enumerate(options):
        p = f"card.options[{i}]"
        if not c.keys(o, "option", p):
            continue
        oid = o.get("id")
        if not isinstance(oid, str) or not SLUG_RE.match(oid):
            c.err(f"{p}.id", "must be lower-case letters, digits, '-' or '_'")
            continue
        p = f"card.options[{i}:{oid}]"
        if oid in option_ids:
            c.err(f"{p}.id", "duplicate option id")
        option_ids.append(oid)
        c.text(o, "label", p, max_len=LABEL_MAX)
        c.text(o, "when", p)
        prec = o.get("precedence")
        if not isinstance(prec, int) or isinstance(prec, bool) or prec < 0:
            c.err(f"{p}.precedence", "must be a whole number >= 0 (higher wins when two options match)")
        for flag in ("catch_all", "always_ask", "safe_when_unsure", "operator_must_confirm", "quote_must_have_cue"):
            if flag in o and not isinstance(o[flag], bool):
                c.err(f"{p}.{flag}", "must be true or false")
        runs = c.str_list(o, "learned_from", p)
        for r in runs:
            if r not in card_runs:
                c.err(f"{p}.learned_from", f"{r!r} is not in the card's learned_from list")
        if not runs and not o.get("catch_all"):
            if not isinstance(o.get("origin"), str) or not o["origin"].strip():
                c.err(p, "needs learned_from (real rollout ids) or an 'origin' saying who added it")
        c.str_list(o, "alternatives", p)
        _whole(c, o, "auto_after", p, 1, 20)
        _seconds(c, o, p)
        c.text(o, "does", p, max_len=60)
        action = o.get("action")
        atype = None
        if c.keys(action, "action", f"{p}.action"):
            atype = action.get("type")
            if atype not in ACTION_TYPES:
                c.err(f"{p}.action.type", f"{atype!r} is not one of {', '.join(ACTION_TYPES)}")
            elif atype == "schedule_followup":
                rule = action.get("date")
                if c.keys(rule, "date_rule", f"{p}.action.date"):
                    if fact_types.get(rule.get("next_workday_after")) != "date":
                        c.err(f"{p}.action.date.next_workday_after", "must name a fact of type date")
                    _whole(c, rule, "workdays_after", f"{p}.action.date", 1, WORKDAYS_MAX)
            elif atype == "draft_reminder":
                c.template(action.get("template"), f"{p}.action.template", placeholders)
                if "{case_id}" not in str(action.get("template", "")):
                    c.err(f"{p}.action.template", "must mention {case_id} so the draft names the case")
            elif atype == "route_purchase":
                c.text(action, "queue", f"{p}.action")
                if "queue" not in action:
                    c.err(f"{p}.action", "missing required field 'queue'")
            elif atype == "none":
                sr = action.get("silent_reason")
                if not isinstance(sr, str) or not SLUG_RE.match(sr):
                    c.err(f"{p}.action.silent_reason", "must be a short reason like payment_already_made")
            extra = set(action) - {"type", {"schedule_followup": "date", "draft_reminder": "template",
                                            "route_purchase": "queue", "none": "silent_reason"}.get(atype, "")}
            if extra:
                c.err(f"{p}.action", f"field(s) {sorted(extra)} do not belong to action {atype!r}")
        c.template(o.get("why"), f"{p}.why", placeholders)
        if atype and atype != "none":
            for key in ("pill", "what", "ask"):
                if key not in o:
                    c.err(p, f"missing '{key}' (needed for an action that does something)")
                else:
                    c.template(o[key], f"{p}.{key}", placeholders)
            for key in ("pill", "ask"):
                if isinstance(o.get(key), str) and len(o[key]) > PILL_TEMPLATE_MAX:
                    c.err(f"{p}.{key}", f"is {len(o[key])} characters, keep it under {PILL_TEMPLATE_MAX}")
        if o.get("catch_all"):
            catch_alls += 1
            if i != len(options) - 1:
                c.err(p, "the catch-all option must be the last option")
            if atype != "none":
                c.err(f"{p}.action.type", "the catch-all option must use action 'none'")
            if o.get("cues"):
                c.err(f"{p}.cues", "the catch-all option has no cues; it is chosen when nothing else fits")
        else:
            cues = o.get("cues")
            if not c.keys(cues, "cues", f"{p}.cues"):
                continue
            if not cues.get("any") and not cues.get("facts"):
                c.err(f"{p}.cues", "needs 'any' phrases or 'facts' conditions, otherwise it can never match")
            for key in ("any", "unclear_if", "never_if"):
                for j, phrase in enumerate(c.str_list(cues, key, f"{p}.cues")):
                    c.pattern(phrase, f"{p}.cues.{key}[{j}]")
            conds = cues.get("facts", [])
            if not isinstance(conds, list):
                c.err(f"{p}.cues.facts", "must be a list")
                conds = []
            for j, cond in enumerate(conds):
                cp = f"{p}.cues.facts[{j}]"
                if not c.keys(cond, "fact_condition", cp):
                    continue
                if cond.get("fact") not in fact_types:
                    c.err(f"{cp}.fact", f"unknown fact {cond.get('fact')!r}")
                ops = [k for k in FACT_OPERATORS if k in cond]
                if len(ops) != 1:
                    c.err(cp, f"needs exactly one of {', '.join(FACT_OPERATORS)}")
                elif ops[0] == "is" and cond["is"] not in ("present", "missing"):
                    c.err(f"{cp}.is", "must be 'present' or 'missing'")
                elif ops[0] in ("above", "at_most"):
                    ref = cond[ops[0]]
                    if not (isinstance(ref, (int, float)) and not isinstance(ref, bool)) and ref not in fact_types:
                        c.err(f"{cp}.{ops[0]}", "must be a number or another fact's name")
            qf = o.get("quote_from")
            if qf is not None and qf != "cue" and qf not in fact_types:
                c.err(f"{p}.quote_from", "must be 'cue' or a fact name")
            examples = o.get("examples")
            if not isinstance(examples, list) or not examples:
                c.err(f"{p}.examples", "needs at least one example (they are the regression tests)")
    if catch_alls != 1:
        c.err("card.options", f"needs exactly one catch-all option (catch_all: true), found {catch_alls}")
    for i, o in enumerate(options):
        if not isinstance(o, dict):
            continue
        for j, ex in enumerate(o.get("examples") or []):
            ep = f"card.options[{i}:{o.get('id')}].examples[{j}]"
            if not c.keys(ex, "example", ep):
                continue
            if not isinstance(ex.get("says"), str):
                c.err(f"{ep}.says", "must be a text (may be empty when facts come from a case record)")
            for key in ("expect", "not"):
                if key in ex and ex[key] not in option_ids:
                    c.err(f"{ep}.{key}", f"{ex[key]!r} is not an option id of this card")
            if ex.get("not") is not None and ex.get("not") == ex.get("expect"):
                c.err(f"{ep}.not", "cannot equal 'expect'")
            for key in ("followup", "today"):
                if key in ex:
                    try:
                        date.fromisoformat(str(ex[key]))
                    except ValueError:
                        c.err(f"{ep}.{key}", "must be a date like 2026-12-14")

    # workflow (Marble nodes/edges with every condition filled)
    wf = card.get("workflow")
    if c.keys(wf, "workflow", "card.workflow"):
        node_ids = set()
        for i, n in enumerate(wf.get("nodes") or []):
            if c.keys(n, "node", f"card.workflow.nodes[{i}]"):
                node_ids.add(n.get("id"))
        used = set()
        for i, e in enumerate(wf.get("edges") or []):
            ep = f"card.workflow.edges[{i}]"
            if not c.keys(e, "edge", ep):
                continue
            for end in ("from", "to"):
                if e.get(end) not in node_ids:
                    c.err(f"{ep}.{end}", f"unknown node {e.get(end)!r}")
            if "condition" in e:
                cond = e["condition"]
                ids = cond if isinstance(cond, list) else [cond]
                if not ids or not all(isinstance(x, str) and x in option_ids for x in ids):
                    c.err(f"{ep}.condition", "must be the id (or list of ids) of the option(s) that take this edge")
                used.update(x for x in ids if isinstance(x, str))
        for o in options:
            if isinstance(o, dict) and (o.get("action") or {}).get("type") not in (None, "none") and o.get("id") not in used:
                c.err("card.workflow.edges", f"option {o.get('id')!r} does something but no edge has it as condition")
        rp = wf.get("read_pause_after_node")
        if rp is not None and rp not in node_ids:
            c.err("card.workflow.read_pause_after_node", f"unknown node {rp!r}")

    # limits + thresholds + case records
    limits = card.get("limits")
    if c.keys(limits, "limits", "card.limits"):
        if limits.get("screen_flag") not in (None,) + SCREEN_FLAGS:
            c.err("card.limits.screen_flag", f"must be one of {', '.join(SCREEN_FLAGS)} (or left out)")
        for key in ("hidden_reason", "missing_facts_reason"):
            if key in limits and (not isinstance(limits[key], str) or not SLUG_RE.match(limits[key])):
                c.err(f"card.limits.{key}", "must be a short reason like reply_not_visible")
        for name in c.str_list(limits, "required_facts", "card.limits"):
            if name not in fact_types:
                c.err("card.limits.required_facts", f"unknown fact {name!r}")
        pph = limits.get("popups_per_hour")
        if pph is not None and (not isinstance(pph, int) or isinstance(pph, bool) or pph < 0):
            c.err("card.limits.popups_per_hour", "must be a whole number >= 0")
        drafts = any(isinstance(o, dict) and (o.get("action") or {}).get("type") == "draft_reminder" for o in options)
        if drafts and limits.get("confirm_before_sending") is not True:
            c.err("card.limits.confirm_before_sending", "must be true: anything that sends waits for the person")
    th = card.get("thresholds")
    if c.keys(th, "thresholds", "card.thresholds"):
        o_, a_ = th.get("offer"), th.get("ask")
        if not all(isinstance(x, (int, float)) and not isinstance(x, bool) and 0 < x <= 1 for x in (o_, a_)):
            c.err("card.thresholds", "offer and ask must be numbers between 0 and 1")
        elif a_ >= o_:
            c.err("card.thresholds", "ask must be lower than offer")
    if "case_records" in card and c.keys(card["case_records"], "case_records", "card.case_records"):
        f = str(card["case_records"].get("file", ""))
        try:
            inside = (REPO_ROOT / f).resolve().is_relative_to(REPO_ROOT)  # type: ignore[attr-defined]
        except AttributeError:  # Python 3.8
            inside = str((REPO_ROOT / f).resolve()).startswith(str(REPO_ROOT))
        if not f or Path(f).is_absolute() or not inside:
            c.err("card.case_records.file", "must be a path inside the repository")
    if card.get("ask_model") and not any(isinstance(o, dict) and not o.get("catch_all") for o in options):
        c.err("card.ask_model", "needs real options to choose from")

    if c.errors:
        raise CardError(f"{source}: {len(c.errors)} problem(s): " + "; ".join(c.errors))
    return card


def load_card_file(path: Path) -> dict:
    path = Path(path)
    try:
        card = json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise CardError(f"{path.name}: not valid JSON (line {exc.lineno}, column {exc.colno}: {exc.msg})")
    validate_card(card, path.name)
    if card["id"] != path.stem:
        raise CardError(f"{path.name}: card.id {card['id']!r} must match the file name {path.stem!r}")
    return card


_LOAD_CACHE: Dict[Any, Tuple[List[dict], List[str]]] = {}


def load_cards(directory: Optional[Path] = None) -> Tuple[List[dict], List[str]]:
    """All valid cards in `directory` (sorted by id) and one error line per skipped card.

    Cached per directory until a file changes (the API builds an engine per request)."""
    directory = Path(directory) if directory else ROUTINES_DIR
    paths = sorted(directory.glob("*.json"))
    try:
        key = (str(directory.resolve()), tuple((p.name, p.stat().st_mtime_ns, p.stat().st_size) for p in paths))
    except OSError:
        key = None
    if key is not None and key in _LOAD_CACHE:
        cards, errors = _LOAD_CACHE[key]
        return list(cards), list(errors)
    cards, errors = [], []
    for path in paths:
        try:
            cards.append(load_card_file(path))
        except (CardError, OSError) as exc:
            errors.append(str(exc))
    if key is not None:
        _LOAD_CACHE[key] = (cards, errors)
    return list(cards), list(errors)


# ------------------------------------------------------------- text matching
# Where an older mail starts. Besides ">" and "On … wrote:": Gmail's two-line form, German "Am <date> … schrieb …:"
# (a date and a name, so "Am Montag schrieb ich Ihnen:" stays), and the header block Outlook and Mail put above a quote.
# That block counts when the day follows the sender, as Outlook writes it (Mail's own header names the subject first); a window that joined all lines into one still matches.
_QUOTE = re.compile(
    r"^[ \t]*(?:>|on [^\n]{1,250} wrote:|on [^\n]{0,120}\d[^\n]{0,160}\n[^\n]{0,120}\bwrote:[ \t]*$"
    r"|am [^\n]{0,60}\d[^\n]{0,120}?\s+schrieb (?!(?:ich|wir|sie|er|es|man|ihr|du)\b)[^\n:]{1,200}(?:\n[^\n:]{1,200})?:[ \t]*$"
    r"|--+[ \t]*(?:original|forwarded) message|--+[ \t]*(?:ursprüngliche|weitergeleitete|original)[ -]?nachricht)"
    r"|(?P<block>(?:^|(?<=\s))\*?(?:from|von):(?:(?!\b(?:subject|betreff):).){0,300}?(?:^|(?<=\s))\*?(?:sent|gesendet|date|datum):"
    r"(?:[^\n]{0,200}\n){0,4}?[^\n]{0,200}?(?:^|(?<=\s))\*?(?:to|an|cc|subject|betreff):)",
    re.I | re.M | re.S)
_HEADER_LINE = re.compile(r"\*?[^\W\d_][\w-]{1,13}:")


def _own_header(text: str, start: int) -> bool:
    """The block at the very top belongs to the mail being read, not to a quote."""
    return all(_HEADER_LINE.match(line.strip()) for line in text[:start].splitlines() if line.strip())


def latest_reply(text: str) -> str:
    """Keep the original span offsets. An interleaved reply cannot be attributed reliably."""
    header = next((m for m in _QUOTE.finditer(text) if not (m["block"] and _own_header(text, m.start()))), None)
    if not header:
        return text
    if header[0].endswith(">") and any(line.strip() and not line.lstrip().startswith(">")
                                      for line in text[header.start():].splitlines()):
        return ""
    return text[:header.start()].rstrip()


def normalize(text: str) -> str:
    """Same length as the input (spans stay valid): curly quotes -> straight."""
    return str(text or "").translate({0x2019: "'", 0x2018: "'", 0x201C: '"', 0x201D: '"'})


@lru_cache(maxsize=2048)
def compile_phrase(phrase: str, case_sensitive: bool = False) -> "re.Pattern":
    """'re:<pattern>' -> regex; anything else -> whole words, any spacing, any case."""
    flags = 0 if case_sensitive else re.I
    if phrase.startswith("re:"):
        return re.compile(phrase[3:], flags)
    words = normalize(phrase).split()
    body = r"\s+".join(re.escape(w) for w in words)
    left = r"\b" if words and words[0][0].isalnum() else ""
    right = r"\b" if words and words[-1][-1].isalnum() else ""
    return re.compile(left + body + right, flags)


def find_phrase(phrases: List[str], text: str, start: int = 0, end: Optional[int] = None) -> Optional[Tuple[str, int, int]]:
    """Earliest hit of any phrase in text[start:end] -> (phrase, start, end)."""
    norm = normalize(text)
    end = len(norm) if end is None else end
    best = None
    for p in phrases:
        m = compile_phrase(p).search(norm, start, end)
        if m and (best is None or m.start() < best[1]):
            best = (p, m.start(), m.end())
    return best


# --------------------------------------------------------------------- facts
@dataclass
class Facts:
    values: Dict[str, Any] = field(default_factory=dict)
    spans: Dict[str, Tuple[int, int]] = field(default_factory=dict)
    source: str = "none"  # screen | screen+case_record | case_record | none

    def label(self, name: str) -> str:
        v = self.values.get(name)
        if isinstance(v, date):
            return short_label(v)
        return "" if v is None else str(v)


def _to_number(raw: str) -> Optional[float]:
    raw = str(raw).rstrip(".,")
    if re.fullmatch(r"\d{1,3}(?:\.\d{3})+", raw):  # 1.000 (European thousands)
        raw = raw.replace(".", "")
    raw = raw.replace(",", "")
    try:
        return float(raw)
    except ValueError:
        return None


def _strip_words(name: str, words: List[str]) -> str:
    name = name.strip()
    for w in words or []:
        if name.lower().startswith(w.lower() + " "):
            name = name[len(w) + 1:].strip()
    return name


def _fact_patterns(f: dict) -> List["re.Pattern"]:
    cs = bool(f.get("case_sensitive"))
    return [compile_phrase(p if p.startswith("re:") else "re:" + p, cs) for p in f.get("find") or []]


def _read_raw(f: dict, text: str, today: date, facts: Facts) -> None:
    name, ftype = f["name"], f["type"]
    if ftype == "date":
        m = find_payment_date(text, today)
        if m:
            facts.values[name], facts.spans[name] = m.value, (m.start, m.end)
        return
    if ftype == "status_list":
        seen, items = set(), []
        for rx in _fact_patterns(f):
            for m in rx.finditer(text):
                item = _strip_words(m.group(1), f.get("strip_words"))
                if item.lower() in seen:
                    continue
                seen.add(item.lower())
                items.append((item, m.group(2).lower()))
                facts.spans[f"{name}:{item.lower()}"] = m.span()
                facts.spans.setdefault(name, m.span())
        if items:
            facts.values[name] = items
        return
    for rx in _fact_patterns(f):
        m = rx.search(text)
        if not m:
            continue
        raw = m.group(1)
        value: Any = _to_number(raw) if ftype == "money" else _strip_words(raw, f.get("strip_words"))
        if value is not None and value != "":
            facts.values[name], facts.spans[name] = value, m.span()
            return
    if ftype == "name" and f.get("first_of") and facts.values.get(f["first_of"]):
        facts.values[name] = facts.values[f["first_of"]][0][0]  # lists show the preferred entry first


def _derive(f: dict, facts: Facts) -> None:
    name, ftype = f["name"], f["type"]
    facts.values.pop(name, None)
    facts.spans.pop(name, None)
    if ftype == "status_of":
        who, items = facts.values.get(f["of"]), facts.values.get(f["in"]) or []
        if who:
            for item, status in items:
                if item.lower() == str(who).lower():
                    facts.values[name] = status
                    span = facts.spans.get(f"{f['in']}:{item.lower()}")
                    if span:
                        facts.spans[name] = span
                    return
    elif ftype == "other_has_status":
        items, who = facts.values.get(f["list"]), facts.values.get(f["except"])
        if items is not None and who:
            facts.values[name] = any(
                s == str(f["status"]).lower() for n, s in items if n.lower() != str(who).lower()
            )


def _from_record(f: dict, raw: Any) -> Any:
    if f["type"] == "money":
        return _to_number(raw) if not isinstance(raw, (int, float)) else float(raw)
    if f["type"] == "status_list":
        return [(str(v.get("name", "")), str(v.get("status", "")).lower()) for v in raw or [] if v.get("name")]
    if f["type"] == "date":
        return date.fromisoformat(str(raw))
    return str(raw)


def read_facts(card: dict, text: str, today: date, record: Optional[dict] = None) -> Facts:
    """Read every card fact from the screen text; fill required gaps from the case record."""
    facts = Facts()
    raw_facts = [f for f in card["facts"] if f["type"] not in DERIVED_FACT_TYPES]
    derived = [f for f in card["facts"] if f["type"] in DERIVED_FACT_TYPES]
    for f in card["facts"]:
        if f["type"] in DERIVED_FACT_TYPES:
            _derive(f, facts)
        else:
            _read_raw(f, text or "", today, facts)
    if card.get("id") == "invoice-follow-up" and "payment_date" in facts.values:
        # A notice may give the invoice date, a meeting date and a payment date.
        # Keep a date only when exactly one day has a promise in its own sentence.
        days = find_all_dates(text, today)
        if len({m.value for m in days}) > 1:
            option = option_by_id(card, "promises_date")
            cues = (option or {}).get("cues", {}).get("any", [])
            matches = {m.value: m for m in days
                       if find_phrase(cues, sentence_around(text, m.start, m.end))}
            if len(matches) == 1:
                m = next(iter(matches.values()))
                facts.values["payment_date"] = m.value
                facts.spans["payment_date"] = (m.start, m.end)
            else:
                facts.values.pop("payment_date")
                facts.spans.pop("payment_date", None)
    if any(facts.values.get(f["name"]) is not None for f in raw_facts):
        facts.source = "screen"
    required = (card.get("limits") or {}).get("required_facts") or []
    missing = [n for n in required if facts.values.get(n) is None]
    if not missing or not record:
        return facts
    used = False
    for f in raw_facts:  # 1) fill gaps only: what is on screen wins
        fld = f.get("case_record_field")
        if fld and facts.values.get(f["name"]) is None and record.get(fld) is not None:
            facts.values[f["name"]] = _from_record(f, record[fld])
            used = True
    for f in derived:
        _derive(f, facts)
    still = [f for f in derived if f["name"] in required and facts.values.get(f["name"]) is None]
    by_name = {f["name"]: f for f in raw_facts}
    for f in still:  # 2) a derived fact still has no answer: take its inputs from the record
        for key in ("of", "in", "list", "except"):
            src = by_name.get(f.get(key))
            fld = src and src.get("case_record_field")
            if fld and record.get(fld) is not None:
                facts.values[src["name"]] = _from_record(src, record[fld])
                facts.spans.pop(src["name"], None)
                used = True
    for f in derived:
        _derive(f, facts)
    if used:
        facts.source = "screen+case_record" if facts.source == "screen" else "case_record"
    return facts


def load_case_record(card: dict, case_id: str) -> Optional[dict]:
    spec = card.get("case_records")
    if not spec or not case_id:
        return None
    try:
        rows = json.loads((REPO_ROOT / spec["file"]).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    for row in rows if isinstance(rows, list) else []:
        if isinstance(row, dict) and str(row.get(spec["id_field"])) == str(case_id):
            return row
    return None


# ------------------------------------------------------------- option checks
@dataclass
class OptionCheck:
    option: dict
    code_ok: bool = False  # hard facts hold and nothing on screen contradicts it
    rule_ok: bool = False  # code_ok and a cue clearly says so (offline may act)
    quote_span: Optional[Tuple[int, int]] = None
    blocked_by: Optional[str] = None
    learned_id: Optional[str] = None  # set by the engine when a learned item matched
    cue_hits: List[str] = field(default_factory=list)  # every 'any' phrase found in the quoted sentence
    model_only_ok: bool = False  # set by the engine: the model's pick may be asked as a question (#101)


def _fact_condition(cond: dict, facts: Facts) -> bool:
    v = facts.values.get(cond["fact"])
    if "is" in cond:
        return (v is not None) == (cond["is"] == "present")
    if v is None:
        return False
    if "equals" in cond:
        want = cond["equals"]
        return v is want if isinstance(want, bool) else str(v).lower() == str(want).lower()
    for op in ("above", "at_most"):
        if op in cond:
            ref = cond[op]
            other = facts.values.get(ref) if isinstance(ref, str) else ref
            if not isinstance(v, (int, float)) or not isinstance(other, (int, float)):
                return False
            return v > other if op == "above" else v <= other
    return False


def check_option(option: dict, text: str, facts: Facts) -> OptionCheck:
    """Code check (contradictions, hard facts) and rule check (a clear cue) for one option."""
    res = OptionCheck(option)
    if option.get("catch_all"):
        return res
    cues = option.get("cues") or {}
    hit = find_phrase(cues.get("never_if") or [], text)
    if hit:
        res.blocked_by = hit[0]
        return res
    for cond in cues.get("facts") or []:
        if not _fact_condition(cond, facts):
            res.blocked_by = f"fact:{cond['fact']}"
            return res
    any_cues = cues.get("any") or []
    quote_from = option.get("quote_from") or ("cue" if any_cues else None)
    if quote_from is None:  # fact-only option: quote the first fact it relies on
        quote_from = next((c["fact"] for c in cues.get("facts") or [] if c["fact"] in facts.spans), None)
    scope = (0, len(text))
    if quote_from and quote_from != "cue":
        span = facts.spans.get(quote_from)
        if span is None and facts.source in ("screen",) and facts.values.get(quote_from) is not None:
            res.blocked_by = f"no_quote:{quote_from}"
            return res
        if span is not None:
            res.quote_span = span
            sentence = sentence_around(text, span[0], span[1])
            left = text.find(sentence)
            if left >= 0:
                scope = (left, left + len(sentence))
    cue = find_phrase(any_cues, text, *scope) if any_cues else None
    if option.get("quote_must_have_cue") and any_cues and cue is None:
        res.blocked_by = "no_cue_in_quote"  # e.g. a date without any promise words around it
        return res
    res.code_ok = True
    if any_cues and cue is None:
        return res
    if find_phrase(cues.get("unclear_if") or [], text, *scope):
        return res
    res.cue_hits = [p for p in any_cues if find_phrase([p], text, *scope)]
    if quote_from == "cue" and cue:
        res.quote_span = (cue[1], cue[2])
    res.rule_ok = True
    return res


def model_only_ok(card: dict, chk: OptionCheck, checks: List[OptionCheck], text: str, facts: Facts,
                  today: date) -> bool:
    """#101: the model picked this option and only the cue word is missing from the quoted sentence
    (new wording, e.g. "Earliest we can do is the 22nd of December."). Code still has to confirm
    everything else before Pip may ASK (never offer as sure, never run on its own):
    - the option is safe_when_unsure and does something; its facts held and no never_if matched
      (check_option stopped only at `no_cue_in_quote`), and none of its unclear_if phrases is on screen;
    - no OTHER option's cue phrase is on screen and no other option matches by its rules;
    - every date fact the option relies on: exactly one distinct day named on screen, not in the past.
    """
    opt = chk.option
    if chk.blocked_by != "no_cue_in_quote" or opt.get("catch_all") or not opt.get("safe_when_unsure") \
            or opt["action"]["type"] == "none":
        return False
    cues = opt.get("cues") or {}
    if find_phrase(cues.get("unclear_if") or [], text) or find_phrase(cues.get("never_if") or [], text):
        return False
    for c in checks:
        if c is chk or c.option.get("catch_all"):
            continue
        other = (c.option.get("cues") or {}).get("any") or []
        if c.rule_ok or (other and find_phrase(other, text)):
            return False
    date_facts = {f["name"] for f in card["facts"] if f["type"] == "date"}
    needed = {cond["fact"] for cond in cues.get("facts") or [] if cond.get("fact") in date_facts}
    if opt["action"]["type"] == "schedule_followup":
        needed.add(opt["action"]["date"]["next_workday_after"])
    if needed:
        days = {m.value for m in find_all_dates(text, today)}
        if len(days) != 1:
            return False  # none, or two different days: a real conflict
        for name in needed:
            v = facts.values.get(name)
            if not isinstance(v, date) or v < today or v not in days:
                return False
    return True


def quote_for(text: str, span: Optional[Tuple[int, int]]) -> Optional[str]:
    """Verbatim sentence around span; None when it would not be a substring of text."""
    if not span or not text:
        return None
    q = sentence_around(text, span[0], span[1])
    return q if q and q in text else None


# ------------------------------------------------------------------ helpers
def catch_all(card: dict) -> dict:
    return next(o for o in card["options"] if o.get("catch_all"))


def option_by_id(card: dict, option_id: str) -> Optional[dict]:
    return next((o for o in card["options"] if o["id"] == option_id), None)


def followup_for(action: dict, base: date) -> date:
    """The follow-up day: `workdays_after` (default 1) workdays after the named day (dates.py rules)."""
    from backend.recall.dates import next_workday
    n = int(((action or {}).get("date") or {}).get("workdays_after") or 1)
    d = base
    for _ in range(max(1, n)):
        d = next_workday(d)
    return d


def trust_after(card: dict, option: dict) -> int:
    return int(option.get("auto_after") or card.get("trust_after") or TRUST_AFTER)


def silent_reason_for(option: dict) -> str:
    return str((option.get("action") or {}).get("silent_reason") or "no_option_fits")


def export_marble_workflow(card: dict) -> dict:
    """The card's workflow in Marble's workflow.json shape, every edge condition filled in."""
    wf = card["workflow"]
    edges = []
    for e in wf["edges"]:
        out = {"from": e["from"], "to": e["to"]}
        if "condition" in e:
            ids = e["condition"] if isinstance(e["condition"], list) else [e["condition"]]
            out["condition"] = " OR ".join(option_by_id(card, i)["when"] for i in ids)
        edges.append(out)
    data = {
        "version": card["version"],
        "workflow_id": card["id"],
        "title": card["title"],
        "nodes": [{"id": n["id"], "label": n["label"]} for n in wf["nodes"]],
        "edges": edges,
    }
    if wf.get("open_question"):
        data["open_question"] = wf["open_question"]
    return data


# ----------------------------------------------------------------- examples
EXAMPLE_TODAY = date(2026, 12, 11)


def example_event(card: dict, example: dict, index: int = 0) -> dict:
    """A NoticeEvent that shows the example's text on the card's first surface."""
    where = card["where"]
    hint = where["workflow_hint"]
    known = hint in ("invoice-follow-up", "purchase-routing")
    surface = "browser" if known and "browser" in where["surfaces"] else "desktop"
    case_id = example.get("case_id") or f"EX-{index + 1}"
    ev = {
        "session_id": f"examples-{card['id']}-{index}",
        "surface": surface,
        "workflow_hint": hint if known else "unknown",
        "case_id": case_id,
        "case_title": example.get("case_title") or case_id,
        "visible_text": example["says"],
        "idle_ms": 900,
        "user_typing": False,
    }
    flag = (card.get("limits") or {}).get("screen_flag")
    if flag:
        ev[flag] = True
    return ev


def example_today(example: dict) -> date:
    return date.fromisoformat(example["today"]) if example.get("today") else EXAMPLE_TODAY


def expected_outcome(card: dict, example: dict) -> dict:
    """What the engine must do offline for this example (decision, option and details)."""
    opt = option_by_id(card, example["expect"])
    action = opt["action"]
    want: dict = {"option": opt["id"]}
    if action["type"] == "none" or (opt.get("always_ask") and not opt.get("safe_when_unsure")):
        want["decision"] = "stay_silent"
        want["reason"] = "unsure" if action["type"] != "none" else (
            None if opt.get("catch_all") else action["silent_reason"])
        return want
    if opt.get("always_ask"):
        want["tier"] = "unsure"  # offered as a question
    want["decision"] = "ask_mid_run" if opt.get("operator_must_confirm") else "offer"
    want["action_type"] = action["type"]
    if action["type"] == "route_purchase":
        want["queue"] = action["queue"]
    if action["type"] == "draft_reminder":
        want["confirm"] = True
    if example.get("followup"):
        want["followup"] = example["followup"]
    return want


def iter_examples(cards: List[dict]):
    """(card, option, example, index) for every example of every active card (drafts are not live yet)."""
    for card in cards:
        if card.get("status") != "active":
            continue
        n = 0
        for opt in card["options"]:
            for ex in opt.get("examples") or []:
                yield card, opt, ex, n
                n += 1
