"""Pip's judgment core: NoticeEvent -> Proposal (contracts/schemas.json).

Generic over routine cards (backend/recall/routines/*.json); there is no
routine-specific code here. Order of work:

  gate (typing, idle, wave-off) -> which card fits -> is the screen readable ->
  read facts -> check every option (code check + cue rule) -> optional model
  pick -> tier (sure: offer / unsure: offer the safe option phrased as a
  question / otherwise: stay_silent with a reason) -> proposal.

Code owns: the gate, dates (dates.py), verbatim quotes, send confirmation,
pill length and key hints, ghost field ids, schema validity. The model only
names an option id; a clear deterministic contradiction always beats it.
"""
from __future__ import annotations

import os
import re
import string
import time
import uuid
from datetime import date
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall.cards import OptionCheck
from backend.recall.dates import next_workday, short_label
from backend.recall.diary import OUTCOME_KINDS, SessionDiary, shared_diary, short
from backend.recall.learning import LearningOverlay, normalise, shared_overlay
from backend.recall.llm import OptionClassifier, default_classifier

MIN_IDLE_MS = 600  # hard floor; the trace pause (~2.6 s) is reported in metadata only
PILL_MAX = 48
PILL_KEY = " ⌥→"  # route: accept and run
PILL_KEY_OPEN = " ⌥↑"  # follow-up / draft: open pill, ghost fields appear, Tab/Enter accepts
# Coarse agreement levels, not probabilities.
CONFIDENCE = {
    "model_and_rules": 0.9,
    "rules_screen": 0.8,
    "rules_screen+case_record": 0.7,
    "rules_case_record": 0.6,
    "unsure": 0.5,
}
# Short human phrases for `why` on held-back proposals (the UI may show them).
REASON_TEXT = {
    "user_typing": "you are typing",
    "idle_below_threshold": "waiting for a pause",
    "case_waved_off": "you waved this case off",
    "no_readable_text": "cannot read this screen",
    "unknown_workflow": "no routine for this screen",
    "reply_not_visible": "reply not open yet",
    "facts_not_visible": "facts not on screen",
    "missing_facts": "facts not on screen",
    "no_option_fits": "no routine option fits",
    "conflict": "two options fit, so not sure",
    "unsure": "not sure enough",
    "low_confidence": "not sure enough",
    "already_done": "already done for this case",
    "declined_before": "you said no twice",
    "date_in_past": "that date has passed",
    "learned_stop": "you asked me to stop for these",
    "internal_error": "something went wrong, staying quiet",
}
DEFAULT_DRAFT = ("Hi {case_title},\n\nThanks for your reply about {case_id}. Could you let us know the exact date "
                 "the payment will be made, so we can note it on our side?\n\nBest regards")


def is_mock_mode() -> bool:
    return os.environ.get("MOCK_MODE", "true").lower() not in ("0", "false", "no")


def default_today() -> date:
    """PIP_TODAY (ISO, e.g. the Marble desk's 2026-12-07) for scripted demos, else the real date."""
    raw = os.environ.get("PIP_TODAY", "").strip()
    if raw:
        try:
            return date.fromisoformat(raw)
        except ValueError:
            pass
    return date.today()


def _now_ms() -> float:
    return time.perf_counter() * 1000.0


def _one_line(text: Any, limit: int = 200) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= limit else t[: limit - 1].rstrip() + "…"


def make_pill(core: str, key: str = PILL_KEY, suffix: str = "?") -> str:
    """'<core>?' + key hint, clipped so it never exceeds PILL_MAX chars."""
    core = _one_line(core).rstrip("?").strip()
    room = PILL_MAX - len(key) - len(suffix)
    if len(core) > room:
        core = core[: max(0, room - 1)].rstrip() + "…"
    return f"{core}{suffix}{key}"


class _Strict(dict):
    def __missing__(self, key: str) -> str:
        raise KeyError(key)


def render(template: Optional[str], values: Dict[str, Any]) -> Optional[str]:
    """Fill {placeholders}; None when one has no value (caller falls back)."""
    if not template:
        return None
    try:
        return string.Formatter().vformat(template, (), _Strict(values))
    except (KeyError, IndexError, ValueError):
        return None


class RecallEngine:
    """Evaluates NoticeEvent -> Proposal following contracts/schemas.json."""

    def __init__(
        self,
        store: Any,
        telemetry: Any,
        *,
        llm: Optional[OptionClassifier] = None,
        today: Optional[Callable[[], date]] = None,
        routines_dir: Optional[Path] = None,
        diary: Optional[SessionDiary] = None,
        learning: Optional[LearningOverlay] = None,
    ) -> None:
        self.store = store
        self.telemetry = telemetry
        self._llm_override = llm
        self._today = today or default_today
        self.last_trace_id: Optional[str] = None
        self.last_meta: Dict[str, Any] = {}
        self.cards, self.card_errors = cardlib.load_cards(routines_dir)
        self._pause_cache: Dict[str, Optional[int]] = {}
        # Process-wide by default: backend/api/server.py builds a new engine for every /notice.
        self.diary = diary if diary is not None else shared_diary()
        self.learning = learning if learning is not None else shared_overlay()

    # ------------------------------------------------------------------ entry
    def evaluate_notice(self, event: Dict[str, Any], today: Optional[date] = None) -> Dict[str, Any]:
        start = _now_ms()
        start_wall = int(time.time() * 1000)
        event = dict(event or {})
        meta: Dict[str, Any] = {"llm_used": False, "llm_fallback": False, "decided_by": "rules"}
        if self.card_errors:
            meta["card_errors"] = len(self.card_errors)
        try:
            self._note_wave_offs(event)
            proposal = self._decide(event, today or self._today(), meta)
        except Exception as exc:  # the demo must not die: unexpected errors -> silence
            meta["error"] = type(exc).__name__
            proposal = self._silent(event, "internal_error")
        latency_ms = round(_now_ms() - start, 2)
        meta["latency_ms"] = latency_ms
        self.last_meta = meta
        self._write_diary(event, proposal, meta)
        self._emit(event, proposal, meta, start_wall, latency_ms)
        return proposal

    # ------------------------------------------------------------------- flow
    def _decide(self, event: Dict[str, Any], today: date, meta: Dict[str, Any]) -> Dict[str, Any]:
        case_id = str(event.get("case_id") or "").strip()
        waved_off = {str(c).strip() for c in (event.get("waved_off_cases") or [])}
        try:
            idle_ms = int(event.get("idle_ms") or 0)
        except (TypeError, ValueError):
            idle_ms = 0
        meta["idle_floor_ms"] = MIN_IDLE_MS

        if event.get("user_typing"):
            return self._silent(event, "user_typing")
        if idle_ms < MIN_IDLE_MS:
            return self._silent(event, "idle_below_threshold")
        if case_id and case_id in waved_off:
            return self._silent(event, "case_waved_off")

        surface = str(event.get("surface") or "browser")
        text = str(event.get("visible_text") or "")
        if surface == "desktop" and not text.strip() and event.get("screenshot_b64"):
            text = self._read_screen(event) or ""
            if not text.strip():
                return self._silent(event, "no_readable_text")
            event["visible_text"] = text

        card = self._match_card(event, meta)
        if card is None:
            return self._silent(event, "unknown_workflow")
        meta.update(routine_id=card["id"], routine_version=self._effective_version(card))
        pause = self._read_pause_ms(card)
        if pause is not None:
            meta["trace_read_pause_ms"] = pause

        limits = card.get("limits") or {}
        hidden = limits.get("hidden_reason") or "not_visible"
        flag = limits.get("screen_flag")
        if flag:
            seen = event.get(flag)
            # Desktop watchers send no flag: the text they read is what is visible.
            if seen is False or (seen is None and surface != "desktop"):
                return self._silent(event, hidden, card)
        if limits.get("text_required") and not text.strip():
            return self._silent(event, hidden, card)  # never quote a reply we cannot see

        record = cardlib.load_case_record(card, case_id) if card.get("case_records") else None
        facts = cardlib.read_facts(card, text, today, record)
        meta["facts_source"] = facts.source
        missing = [n for n in limits.get("required_facts") or [] if facts.values.get(n) is None]
        if missing:
            meta["missing_facts"] = missing
            return self._silent(event, limits.get("missing_facts_reason") or "missing_facts", card)

        checks = [cardlib.check_option(o, text, facts) for o in card["options"]]
        self._apply_learned(card, checks, text, meta)
        rule, conflict = self._rule_choice(checks)
        meta["rule_matches"] = [c.option["id"] for c in checks if c.rule_ok]
        model = self._ask_model(card, event, text, facts, meta)
        kind, chk, reason, decided_by, others = self._choose(card, checks, rule, conflict, model, meta)
        meta["decided_by"] = decided_by
        meta["tier"] = kind
        meta["option_id"] = chk.option["id"] if chk else cardlib.catch_all(card)["id"]
        if chk is not None:
            meta["similar_key"], meta["similar_display"] = self._similar(chk, text)
        if kind == "silent":
            return self._silent(event, reason, card, chk, text, facts)
        held = self._diary_gate(event, chk) or self._learned_stop(card, chk, text, meta)
        if held:
            meta["tier"] = "silent"
            return self._silent(event, held, card, chk, text, facts)
        return self._build(event, card, chk, facts, text, today, kind, decided_by, others, meta)

    def _read_screen(self, event: Dict[str, Any]) -> Optional[str]:
        """Seam for reading text from a desktop screenshot. Not built yet: always None."""
        return None

    # -------------------------------------------------------------- matching
    def _match_card(self, event: Dict[str, Any], meta: Dict[str, Any]) -> Optional[dict]:
        hint = str(event.get("workflow_hint") or "unknown")
        surface = str(event.get("surface") or "browser")
        active = [c for c in self.cards if c["status"] == "active" and surface in c["where"]["surfaces"]]
        if hint != "unknown":
            meta["matched_by"] = "workflow_hint"
            return next((c for c in active if c["where"]["workflow_hint"] == hint), None)
        if surface != "desktop":
            return None  # the browser always knows its desk
        haystack = " ".join(str(event.get(k) or "") for k in ("case_title", "visible_text"))
        scored = []
        for c in active:
            w = c["where"]
            score = 0
            pat = w.get("case_id_pattern")
            if pat and (re.search(pat, str(event.get("case_id") or "")) or re.search(pat, haystack)):
                score += 2
            sig = w.get("signals") or {}
            phrases = [p for k in ("apps", "windows", "urls", "text") for p in sig.get(k) or []]
            score += sum(1 for p in dict.fromkeys(phrases) if cardlib.find_phrase([p], haystack))
            scored.append((score, c))
        if not scored:
            return None
        scored.sort(key=lambda s: -s[0])
        best, card = scored[0]
        runner_up = scored[1][0] if len(scored) > 1 else -1
        meta["where_scores"] = {c["id"]: s for s, c in scored}
        if best < card["where"].get("min_score", 2) or best == runner_up:
            return None
        meta["matched_by"] = "where_signals"
        return card

    def _read_pause_ms(self, card: dict) -> Optional[int]:
        """Mean pause after the card's 'read' node in the stored rollouts (Marble traces)."""
        cid = card["id"]
        if cid in self._pause_cache:
            return self._pause_cache[cid]
        node = card["workflow"].get("read_pause_after_node")
        gaps = []
        try:
            pb = self.store.get_playbook(cid) if node else None
        except Exception:
            pb = None
        for r in (pb or {}).get("rollouts") or []:
            ev = r.get("events") or []
            for i, e in enumerate(ev):
                if e.get("node_id") != node:
                    continue
                nxt = next((x for x in ev[i + 1:] if x.get("node_id") != node), None)
                if nxt is not None:
                    gaps.append(int(nxt["t_ms"]) - int(e["t_ms"]))
                break
        value = int(round(sum(gaps) / len(gaps))) if gaps else None
        self._pause_cache[cid] = value
        return value

    # --------------------------------------------------------------- choosing
    @staticmethod
    def _rule_choice(checks: List[OptionCheck]) -> Tuple[Optional[OptionCheck], bool]:
        matches = [c for c in checks if c.rule_ok]
        if not matches:
            return None, False
        top = max(c.option["precedence"] for c in matches)
        best = [c for c in matches if c.option["precedence"] == top]
        if len(best) > 1:
            return None, True
        return best[0], False

    def _ask_model(self, card: dict, event: Dict[str, Any], text: str, facts: cardlib.Facts,
                   meta: Dict[str, Any]) -> Optional[Tuple[str, float]]:
        if not card.get("ask_model"):
            return None
        clf = self._llm_override if self._llm_override is not None else default_classifier(is_mock_mode())
        if clf is None:
            return None
        for key in ("model", "base_is_default"):
            value = getattr(clf, key, None)
            if value is not None:
                meta["llm_" + key] = value
        options = [{"id": o["id"], "when": o["when"]} for o in card["options"]]
        context = {
            "routine": card["title"],
            "case_id": str(event.get("case_id") or ""),
            "case_title": str(event.get("case_title") or ""),
            "facts": {k: (v.isoformat() if isinstance(v, date) else v) for k, v in facts.values.items()},
            "text": text,
            "diary": self._diary_context(event),
        }
        meta["diary_lines"] = len(context["diary"])
        try:
            out = clf.classify(card["question"], options, context)
            option_id, prob = str(out[0]), float(out[1])
        except Exception as exc:  # timeout, HTTP error, refusal, bad shape ...
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason=type(exc).__name__)
            return None
        if option_id not in {o["id"] for o in options} or not 0.0 <= prob <= 1.0:
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason="bad_model_output")
            return None
        meta.update(llm_used=True, model_option=option_id, model_probability=round(prob, 3))
        return option_id, prob

    def _diary_context(self, event: Dict[str, Any]) -> List[str]:
        try:
            return self.diary.lines(str(event.get("session_id") or ""), 20)
        except Exception:
            return []

    def _choose(self, card: dict, checks: List[OptionCheck], rule: Optional[OptionCheck], conflict: bool,
                model: Optional[Tuple[str, float]], meta: Dict[str, Any]):
        """-> (tier, check, silent_reason, decided_by, other_candidates)."""
        by_id = {c.option["id"]: c for c in checks}
        th = card["thresholds"]

        def unsure(c: OptionCheck, decided_by: str, others: List[OptionCheck]):
            if c.option.get("safe_when_unsure") and c.code_ok and c.option["action"]["type"] != "none":
                return "unsure", c, None, decided_by, others
            return "silent", c, "unsure", decided_by, others

        # A clear "stop" situation (already paid, asks for a copy) is never overruled.
        if rule is not None and rule.option["action"]["type"] == "none":
            if model and model[0] != rule.option["id"]:
                meta["model_overruled"] = "stop_rule"
            return "silent", rule, cardlib.silent_reason_for(rule.option), "rules", []
        if model is None:
            if conflict:
                return "silent", None, "conflict", "rules", []
            if rule is None:
                return "silent", None, "no_option_fits", "rules", []
            if rule.option.get("always_ask") and not rule.learned_id:
                return unsure(rule, "rules", [])  # card rule: ask as a question, never sure
            return "sure", rule, None, "rules", []

        mc, prob = by_id[model[0]], model[1]
        if mc.option.get("catch_all"):
            return "silent", None, "no_option_fits" if prob >= th["ask"] else "low_confidence", "model", []
        if prob < th["ask"]:
            return "silent", None, "low_confidence", "model", []
        if rule is not None and rule is not mc and rule.option["precedence"] > mc.option["precedence"]:
            meta["model_overruled"] = "higher_precedence_rule"
            return unsure(rule, "rules", [mc])
        if not mc.code_ok:
            meta["model_overruled"] = f"code_check:{mc.blocked_by}"
            if rule is not None:
                return unsure(rule, "rules", [mc])
            return "silent", mc, "conflict", "rules", []
        if mc.option["action"]["type"] == "none":
            return "silent", mc, cardlib.silent_reason_for(mc.option), "model", []
        agree = rule is mc and not conflict
        if agree and prob >= th["offer"] and (not mc.option.get("always_ask") or mc.learned_id):
            return "sure", mc, None, "model", []
        return unsure(mc, "model", [rule] if rule is not None and rule is not mc else [])

    # --------------------------------------------------------------- builders
    def _base(self, event: Dict[str, Any], card: Optional[dict]) -> Dict[str, Any]:
        return {
            "proposal_id": f"prop-{uuid.uuid4().hex[:8]}",
            "decision": "stay_silent",
            "reason_silent": None,
            "workflow_id": str(card["id"] if card else (event.get("workflow_hint") or "unknown")),
            "playbook_version": self._effective_version(card) if card else 1,
            "case_id": str(event.get("case_id") or ""),
            "action_type": "none",
            "pill_text": "",
            "what": "",
            "why": "",
            "evidence_quote": None,
            "source_summary": "",
            "confidence": 0.0,
            "ghost_fields": [],
            "requires_send_confirmation": False,
            "alternatives": [],
        }

    def _silent(self, event: Dict[str, Any], reason: str, card: Optional[dict] = None,
                chk: Optional[OptionCheck] = None, text: str = "",
                facts: Optional[cardlib.Facts] = None) -> Dict[str, Any]:
        p = self._base(event, card)
        p["reason_silent"] = reason
        p["why"] = REASON_TEXT.get(reason, reason.replace("_", " "))
        if chk is not None and facts is not None and card is not None:
            if chk.option["action"]["type"] == "none" and reason == cardlib.silent_reason_for(chk.option):
                values = self._values(event, card, chk.option, facts)
                p["why"] = _one_line(render(chk.option.get("why"), values) or chk.option.get("when"))
            p["evidence_quote"] = cardlib.quote_for(text, chk.quote_span)
        return p

    def _values(self, event: Dict[str, Any], card: dict, option: dict, facts: cardlib.Facts) -> Dict[str, Any]:
        case_id = str(event.get("case_id") or "")
        values: Dict[str, Any] = {
            "case_id": case_id,
            "case_title": _one_line(event.get("case_title")) or case_id,
            "label": option["label"],
        }
        for name, v in facts.values.items():
            values[name] = v.isoformat() if isinstance(v, date) else v
            if isinstance(v, date):
                values[name + "_label"] = short_label(v)
        if option["action"].get("queue"):
            values["queue"] = option["action"]["queue"]
        fb = self._past_feedback(card, option, case_id)
        if fb:
            values["past_feedback"] = fb
        return values

    def _past_feedback(self, card: dict, option: dict, case_id: str) -> Optional[str]:
        runs = option.get("learned_from") or []
        if not runs:
            return None
        try:
            examples = {e.get("rollout_id"): e for e in self.store.get_examples(card["id"]) or []}
        except Exception:
            return None
        for rid in ([case_id] if case_id in runs else []) + list(runs):
            fb = _one_line((examples.get(rid) or {}).get("operator_feedback"))
            if fb:
                return fb
        return None

    def _source_summary(self, card: dict, option: dict) -> str:
        if not option.get("learned_from"):
            return "Added by team · no past run yet"
        n = len(card["learned_from"])
        try:
            pb = self.store.get_playbook(card["id"])
            if pb:
                n = int(pb.get("rollout_count") or len(pb.get("rollouts") or []))
        except Exception:
            pass
        return f"From {n} past run{'s' if n != 1 else ''}"

    def _build(self, event: Dict[str, Any], card: dict, chk: OptionCheck, facts: cardlib.Facts, text: str,
               today: date, kind: str, decided_by: str, others: List[OptionCheck],
               meta: Dict[str, Any]) -> Dict[str, Any]:
        opt, action = chk.option, chk.option["action"]
        atype = action["type"]
        values = self._values(event, card, opt, facts)
        p = self._base(event, card)
        ghost: List[dict] = []
        if atype == "schedule_followup":
            pay_date = facts.values.get(action["date"]["next_workday_after"])
            if not isinstance(pay_date, date):
                return self._silent(event, "missing_facts", card)
            followup = next_workday(pay_date)
            meta.update(payment_date=pay_date.isoformat(), followup_date=followup.isoformat())
            if followup < today:
                return self._silent(event, "date_in_past", card, chk, text, facts)
            values.update(followup_date=followup.isoformat(), followup_date_label=short_label(followup))
            ghost.append({"field_id": "followup-date", "label": "Follow-up date", "value": followup.isoformat()})
        elif atype == "draft_reminder":
            body = render(action.get("template"), values) or ""
            if values["case_id"] and values["case_id"] not in body:
                body = render(DEFAULT_DRAFT, values) or ""
            ghost.append({"field_id": "reminder-draft", "label": "Reminder draft", "value": body.strip()})
        key = PILL_KEY if atype == "route_purchase" else PILL_KEY_OPEN

        why = render(opt.get("why"), values) or f"Fits: {opt['when']}"
        summary = self._source_summary(card, opt)
        alternatives = list(opt.get("alternatives") or [])
        if kind == "unsure":
            core = render(opt.get("ask"), values) or f"{opt['label']} for {values['case_id']}"
            why = "Not sure, please check: " + why
            summary += " · Pip is unsure, check first"
            alternatives = [o.option["label"] for o in others if o is not None] + alternatives
            confidence = CONFIDENCE["unsure"]
            basis = "unsure"
        else:
            core = render(opt.get("pill"), values) or f"{opt['label']} {values['case_id']}"
            basis = "model_and_rules" if decided_by == "model" else "rules_" + facts.source
            confidence = CONFIDENCE.get(basis, CONFIDENCE["rules_screen"])
        if atype == "draft_reminder":
            summary += " · Draft only, not sent"
        meta["confidence_basis"] = basis
        p.update(
            decision="ask_mid_run" if opt.get("operator_must_confirm") else "offer",
            action_type=atype,
            pill_text=make_pill(core, key),
            what=_one_line(render(opt.get("what"), values) or opt["label"]),
            why=_one_line(why),
            evidence_quote=cardlib.quote_for(text, chk.quote_span),
            source_summary=summary,
            confidence=confidence,
            ghost_fields=ghost,
            requires_send_confirmation=atype == "draft_reminder",
            alternatives=[a for a in dict.fromkeys(alternatives) if a != opt["label"]],
        )
        return p

    # ------------------------------------------------------ diary + learning
    def _effective_version(self, card: dict) -> int:
        """Card version plus one per active learned item (v2 + 1 learned item -> v3)."""
        try:
            return int(card["version"]) + self.learning.version_bump(card["id"], self._today())
        except Exception:
            return int(card["version"])

    def _apply_learned(self, card: dict, checks: List[OptionCheck], text: str, meta: Dict[str, Any]) -> None:
        """An active learned item whose reply pattern is on screen counts as a clear cue, but only
        when the option still passes its code check (facts, never_if). Text is compared, never obeyed."""
        by_id = {c.option["id"]: c for c in checks}
        for item in self.learning.active_for(card["id"], self._today(), kind="use"):
            c = by_id.get(item["option_id"])
            if c is None or not c.code_ok or not LearningOverlay.match(item, text):
                continue
            c.rule_ok = True
            c.learned_id = item["id"]
            meta.setdefault("learned_ids", []).append(item["id"])

    def _diary_gate(self, event: Dict[str, Any], chk: OptionCheck) -> Optional[str]:
        """Code checks over this session's diary: never repeat finished work or a twice-declined offer."""
        try:
            entries = self.diary.entries(str(event.get("session_id") or ""), str(event.get("case_id") or ""))
        except Exception:
            return None
        atype, oid = chk.option["action"]["type"], chk.option["id"]
        done = False
        for e in entries:
            if e["kind"] in ("accepted", "finished") and e.get("action_type") == atype:
                done = True
            elif e["kind"] == "undone" and e.get("action_type") in (atype, None):
                done = False
        if done:
            return "already_done"
        declined = sum(1 for e in entries if e.get("option_id") == oid and (
            e["kind"] == "waved_off" or (e["kind"] == "answered" and e["text"].lower().startswith("answered: no"))))
        return "declined_before" if declined >= 2 else None

    def _note_wave_offs(self, event: Dict[str, Any]) -> None:
        session = str(event.get("session_id") or "")
        waved = [str(c).strip() for c in (event.get("waved_off_cases") or []) if str(c).strip()]
        if not waved:
            return
        try:
            for case_id in waved:
                entries = self.diary.entries(session, case_id)
                if any(e["kind"] == "waved_off" for e in entries):
                    continue
                offer = next((e for e in reversed(entries) if e["kind"] == "offered"), None) or {}
                self.diary.add(session, case_id, "waved_off", "waved off", routine_id=offer.get("routine_id"),
                               option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                               proposal_id=offer.get("proposal_id"))
                if offer:
                    self._learn_decline(session, case_id, self.diary.recent_offer(session, case_id) or {})
        except Exception:
            pass

    def _write_diary(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> None:
        session, case_id = str(event.get("session_id") or ""), str(event.get("case_id") or "")
        try:
            self.diary.add(session, case_id, "noticed",
                           f"{event.get('workflow_hint') or 'unknown'} on {event.get('surface') or 'browser'}")
            routine, option = meta.get("routine_id"), meta.get("option_id")
            if proposal.get("decision") == "stay_silent":
                self.diary.add(session, case_id, "held_back", str(proposal.get("reason_silent")),
                               routine_id=routine, option_id=option)
                return
            pid = str(proposal.get("proposal_id") or "")
            self.diary.add(session, case_id, "offered", proposal.get("pill_text") or proposal.get("what"),
                           routine_id=routine, option_id=option, action_type=proposal.get("action_type"),
                           proposal_id=pid)
            self.diary.remember_offer(session, case_id, {
                "proposal_id": pid, "routine_id": routine, "option_id": option,
                "similar_key": meta.get("similar_key", ""), "similar_display": meta.get("similar_display", ""),
                "text": str(event.get("visible_text") or "")[:2000],
            })
        except Exception:
            pass

    @staticmethod
    def _similar(chk: OptionCheck, text: str) -> Tuple[str, str]:
        """What makes two replies 'similar' for one option: its cue phrases found, else its quote."""
        hits = sorted(set(chk.cue_hits))
        if hits:
            return "|".join(normalise(h) for h in hits), max(hits, key=len)
        quote = cardlib.quote_for(text, chk.quote_span) or ""
        return normalise(quote), _one_line(quote, 30)

    def _learned_stop(self, card: dict, chk: OptionCheck, text: str, meta: Dict[str, Any]) -> Optional[str]:
        key = meta.get("similar_key") or ""
        for item in self.learning.active_for(card["id"], self._today(), kind="stop"):
            if item["option_id"] == chk.option["id"] and LearningOverlay.stop_matches(item, key):
                meta.setdefault("learned_ids", []).append(item["id"])
                return "learned_stop"
        return None

    def record_outcome(self, session_id: str, case_id: str, kind: str, detail: Optional[str] = None,
                       proposal_id: Optional[str] = None) -> Dict[str, Any]:
        """Hook for the API/executor: what the person did with the latest offer for this case.

        kind: accepted | edited | answered | finished | undone | waved_off.
        answered: detail = the chosen option id or label, 'yes' (the offered option) or 'no'.
        proposal_id is optional (the executor may use its own ids); session + case find the offer.
        Answers and declines are lessons (see learning.py); the result says what was learned.
        """
        if kind not in OUTCOME_KINDS:
            raise ValueError(f"unknown outcome {kind!r} (allowed: {', '.join(OUTCOME_KINDS)})")
        session_id, case_id = str(session_id or ""), str(case_id or "")
        offer = (self.diary.find_offer(session_id, proposal_id) if proposal_id else None) \
            or self.diary.last_offer(session_id, case_id) or {}
        text = kind + (f": {short(detail, 80)}" if detail else "")
        self.diary.add(session_id, case_id, kind, text, routine_id=offer.get("routine_id"),
                       option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                       proposal_id=offer.get("proposal_id") or proposal_id)
        result: Dict[str, Any] = {"recorded": True, "kind": kind}
        answer = str(detail or "").strip()
        recent = self.diary.recent_offer(session_id, case_id) or {}
        if kind == "waved_off" or (kind == "answered" and answer.lower() == "no"):
            result["learning"] = self._learn_decline(session_id, case_id, recent)
        elif kind == "answered" and answer:
            result["learning"] = self._learn(session_id, case_id, recent,
                                             recent.get("option_id") if answer.lower() == "yes" else answer)
        return result

    def _card(self, card_id: Optional[str]) -> Optional[dict]:
        return next((c for c in self.cards if c["id"] == card_id), None)

    def _learn(self, session_id: str, case_id: str, recent: Dict[str, Any], answer: Optional[str]) -> Dict[str, Any]:
        card = self._card(recent.get("routine_id"))
        text = recent.get("text") or ""
        if card is None or not text.strip() or not answer:
            return {"status": "skipped", "reason": "no_offer_to_learn_from"}
        option = next((o for o in card["options"] if answer in (o["id"], o["label"])), None)
        if option is None or option.get("catch_all"):
            return {"status": "skipped", "reason": "unknown_option"}
        facts = cardlib.read_facts(card, text, self._today(), None)
        if not cardlib.check_option(option, text, facts).code_ok:
            self.diary.add(session_id, case_id, "learned", f"refused: {option['label']} fails its code check",
                           routine_id=card["id"], option_id=option["id"])
            return {"status": "refused", "reason": "code_check_failed"}
        return self._note_learning(session_id, case_id, card, option,
                                   lambda: self.learning.observe(card["id"], option, text, case_id))

    def _learn_decline(self, session_id: str, case_id: str, recent: Dict[str, Any]) -> Dict[str, Any]:
        card = self._card(recent.get("routine_id"))
        option = cardlib.option_by_id(card, recent.get("option_id") or "") if card else None
        if option is None or not recent.get("similar_key"):
            return {"status": "skipped", "reason": "nothing_similar_to_learn"}
        item = self._note_learning(session_id, case_id, card, option, lambda: self.learning.observe_decline(
            card["id"], option, recent["similar_key"], recent.get("similar_display") or "", case_id))
        return item or {"status": "skipped", "reason": "nothing_similar_to_learn"}

    def _note_learning(self, session_id: str, case_id: str, card: dict, option: dict, observe: Callable[[], Any]):
        before = {i["id"]: i["status"] for i in self.learning.list(include_observed=True)}
        item = observe()
        if item and item["status"] != before.get(item["id"]) and item["status"] in ("active", "pending"):
            note = "learned" if item["status"] == "active" else "asks: " + str(item.get("question") or "")
            self.diary.add(session_id, case_id, "learned", f"{note} ({item['name']})", routine_id=card["id"],
                           option_id=option["id"])
        return item

    def pending_learning(self) -> List[Dict[str, Any]]:
        """Items waiting for the person, each with `question` and `choices` ["Yes", "Just today"]."""
        return self.learning.pending()

    def confirm_learning(self, item_id: str, choice: str = "Yes") -> Optional[Dict[str, Any]]:
        """Answer a pending item: "Yes" (until undone) or "Just today" (ends with the scenario day)."""
        return self.learning.confirm(item_id, choice, self._today())

    def undo_learning(self, item_id: str) -> bool:
        return self.learning.undo(item_id)

    def list_learned(self) -> List[Dict[str, Any]]:
        """For a UI note like 'Learned: Already paid -> stay quiet · Undo'."""
        return self.learning.list()

    # -------------------------------------------------------------- telemetry
    def _emit(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any], start_wall: int,
              latency_ms: float) -> None:
        span_input = {k: v for k, v in event.items() if k != "screenshot_b64"}
        metadata = {
            "workflow_id": proposal.get("workflow_id"),
            "case_id": proposal.get("case_id"),
            "decision": proposal.get("decision"),
            "action_type": proposal.get("action_type"),
            "reason_silent": proposal.get("reason_silent"),
            "mock_mode": is_mock_mode(),
            **meta,
        }
        trace_id = None
        try:
            try:
                trace_id = self.telemetry.record_span(
                    "notice_recall",
                    metadata,
                    input=span_input,
                    output=proposal,
                    start_ms=start_wall,
                    end_ms=start_wall + int(round(latency_ms)),
                    session_id=event.get("session_id"),
                )
            except TypeError:  # older telemetry without keyword arguments
                trace_id = self.telemetry.record_span("notice_recall", metadata)
        except Exception:
            trace_id = None
        self.last_trace_id = trace_id
        record_score = getattr(self.telemetry, "record_score", None)
        if not trace_id or not callable(record_score):
            return
        for name, value, comment in self._scores(event, proposal, latency_ms):
            try:
                record_score(trace_id, name, value, comment)
            except Exception:
                pass

    @staticmethod
    def _scores(event: Dict[str, Any], proposal: Dict[str, Any], latency_ms: float) -> list:
        """Independent re-check of the gate on the raw event (a regression guard, not a copy)."""
        try:
            idle = int(event.get("idle_ms") or 0)
        except (TypeError, ValueError):
            idle = 0
        silent = proposal.get("decision") == "stay_silent"
        must_be_silent = bool(event.get("user_typing")) or idle < MIN_IDLE_MS
        timing_ok = silent if must_be_silent else True
        scores = [(
            "timing_precision",
            1.0 if timing_ok else 0.0,
            "silent while typing/idle<600ms" if must_be_silent else "user idle, offer allowed",
        )]
        waved = {str(c).strip() for c in (event.get("waved_off_cases") or [])}
        if waved:
            case_waved = str(event.get("case_id") or "").strip() in waved
            ok = silent if case_waved else True
            scores.append(
                ("waveoff_respected", 1.0 if ok else 0.0, "waved-off case" if case_waved else "case not waved off")
            )
        scores.append(("preview_latency_ms", float(latency_ms), None))
        return scores
