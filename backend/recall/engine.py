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

import hashlib
import json
import os
import re
import string
import time
import uuid
from datetime import date
from pathlib import Path
from typing import Any, Callable, Dict, List, Optional, Tuple

from backend.recall import cards as cardlib
from backend.recall import notes as notelib
from backend.recall import repeat as repeatlib
from backend.recall import suggest as suggestlib
from backend.recall.cards import OptionCheck
from backend.recall.dates import is_workday, next_workday, short_label
from backend.recall.diary import OUTCOME_KINDS, STEP_KINDS, SessionDiary, shared_diary, short
from backend.recall.learning import LearningOverlay, normalise, shared_overlay
from backend.recall.llm import (OptionClassifier, default_classifier, default_namer, default_note_interpreter,
                                default_screen_reader)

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
    "user_cancelled": "cancelled, as you asked",
    "no_offer_for_note": "no offer to change",
    "quiet_budget": "keeping quiet, enough pop-ups this hour",
}
VISION_TTL_MS = 120_000  # reuse only an identical capture of the same window and case
CONFIDENCE_REPEAT = 0.6
POPUP_BUDGET = 3  # proactive pop-ups per rolling hour per session (PIP_POPUP_BUDGET, card limits.popups_per_hour)
POPUP_WINDOW_MS = 3_600_000
SECRET_TARGET = re.compile(
    r"pass(?:word|code)?|\bpin\b|token|secret|api.?key|card.?number|\bcv[cv]2?\b|\biban\b|security.?code|\botp\b", re.I)
SECRET_VALUE = re.compile(r"(?:\d[ -]?){13,19}|\b(?:sk-|gh[pousr]_|github_pat_|Bearer\s+)\S+", re.I)
STEP_FIELDS = {"session_id", "surface", "app", "window_title", "case_id", "kind", "target", "value", "ts_ms"}

# Keep decision diagnostics, not the event/response bodies or model-generated prose.
TRACE_FIELDS = {
    "routine_id", "routine_version", "option_id", "kind", "tier", "decided_by", "facts_source",
    "matched_by", "rule_matches", "idle_floor_ms", "trace_read_pause_ms", "latency_ms", "diary_lines",
    "llm_used", "llm_fallback", "llm_fallback_reason", "llm_model", "llm_base_is_default", "model_option",
    "model_probability", "model_probability_raw", "model_overruled", "agreement", "threshold_ask",
    "threshold_offer", "sure_via", "note_result", "repeat_trigger", "screen_read", "vision_ms",
    "suggested_routine", "auto_run_allowed", "held_kind", "card_errors", "error",
}


def contract_v2_on() -> bool:
    """The optional Proposal fields of contract PR #48 (kind, routine_name, learned_id, repeat_targets,
    held_back_reason) are on by default since #48 merged. PIP_CONTRACT_V2=0 turns them off (rollback)."""
    return os.environ.get("PIP_CONTRACT_V2", "").strip().lower() not in ("0", "false", "no", "off")


def _env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, "").strip() or default)
    except ValueError:
        return default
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


def _clean_screen_text(text: Any, limit: int = 4000) -> str:
    t = re.sub(r"[\x00-\x08\x0b-\x1f\x7f]+", " ", str(text or ""))
    return t.strip()[:limit]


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


def choose_tier(checks: List[OptionCheck], rule: Optional[OptionCheck], conflict: bool,
                model: Optional[Tuple[str, float]], thresholds: Dict[str, float]):
    """Pure tier decision -> (tier, check, silent_reason, decided_by, others, meta_notes).

    tier: "sure" (offer) | "unsure" (offer the safe option as a question) | "silent".
    Agreement = the model picks the same option as the one clear cue rule, that option passes
    its code check and no other rule ties. Agreement is "sure" from the `ask` threshold up: the
    live Decisions API returns moderate probabilities (about 0.55-0.8) even for clear replies,
    and the cue + code check already carry the certainty. Below `ask` the model is not trusted.
    Real disagreement (other option, failed code check, conflict, always_ask) stays "unsure".
    """
    by_id = {c.option["id"]: c for c in checks}
    notes: Dict[str, Any] = {"threshold_offer": thresholds.get("offer"), "threshold_ask": thresholds.get("ask")}

    def unsure(c: OptionCheck, decided_by: str, others: List[OptionCheck]):
        if c.option.get("safe_when_unsure") and c.code_ok and c.option["action"]["type"] != "none":
            return "unsure", c, None, decided_by, others, notes
        return "silent", c, "unsure", decided_by, others, notes

    # A clear "stop" situation (already paid, asks for a copy) is never overruled.
    if rule is not None and rule.option["action"]["type"] == "none":
        if model and model[0] != rule.option["id"]:
            notes["model_overruled"] = "stop_rule"
        return "silent", rule, cardlib.silent_reason_for(rule.option), "rules", [], notes
    if model is None:
        notes["agreement"] = "no_model"
        if conflict:
            return "silent", None, "conflict", "rules", [], notes
        if rule is None:
            return "silent", None, "no_option_fits", "rules", [], notes
        if rule.option.get("always_ask") and not rule.learned_id:
            return unsure(rule, "rules", [])  # card rule: ask as a question, never sure
        return "sure", rule, None, "rules", [], notes

    mc, prob = by_id.get(model[0]), float(model[1])
    notes["model_probability_raw"] = prob
    if mc is None:
        notes["agreement"] = "unknown_option"
        return "silent", None, "no_option_fits", "model", [], notes
    if mc.option.get("catch_all"):
        notes["agreement"] = "model_none"
        return "silent", None, "no_option_fits" if prob >= thresholds["ask"] else "low_confidence", "model", [], notes
    if prob < thresholds["ask"]:
        notes["agreement"] = "below_ask"
        return "silent", None, "low_confidence", "model", [], notes
    if rule is not None and rule is not mc and rule.option["precedence"] > mc.option["precedence"]:
        notes.update(model_overruled="higher_precedence_rule", agreement="disagree")
        return unsure(rule, "rules", [mc])
    if not mc.code_ok:
        notes.update(model_overruled=f"code_check:{mc.blocked_by}", agreement="code_check_failed")
        if rule is not None:
            return unsure(rule, "rules", [mc])
        return "silent", mc, "conflict", "rules", [], notes
    if mc.option["action"]["type"] == "none":
        return "silent", mc, cardlib.silent_reason_for(mc.option), "model", [], notes
    agree = rule is mc and not conflict
    notes["agreement"] = "agree" if agree else ("conflict" if conflict else "model_only" if rule is None else "disagree")
    if agree and (not mc.option.get("always_ask") or mc.learned_id):
        notes["sure_via"] = "offer_threshold" if prob >= thresholds["offer"] else "cue_and_code_agree"
        return "sure", mc, None, "model", [], notes
    return unsure(mc, "model", [rule] if rule is not None and rule is not mc else [])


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
        vision: Any = None,
        note_interpreter: Any = None,
        namer: Optional[Callable[[Dict[str, Any]], str]] = None,
        contract_v2: Optional[bool] = None,
        activate_after: Optional[int] = None,
        expire_days: Optional[int] = None,
        clock: Optional[Callable[[], float]] = None,
        popup_budget: Optional[int] = None,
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
        # Live seams (#41), all injectable for tests; None in mock mode.
        self._vision_override = vision
        self._note_override = note_interpreter
        self._namer_override = namer
        self.contract_v2 = contract_v2_on() if contract_v2 is None else bool(contract_v2)
        self.activate_after = activate_after or _env_int("PIP_SUGGEST_ACTIVATE_AFTER", suggestlib.ACTIVATE_AFTER)
        self.expire_days = expire_days or _env_int("PIP_SUGGEST_EXPIRE_DAYS", suggestlib.EXPIRE_DAYS)
        self._clock = clock or (lambda: time.time() * 1000.0)  # scenario clock in ms (tests inject one)
        self.popup_budget = popup_budget if popup_budget is not None else _env_int("PIP_POPUP_BUDGET", POPUP_BUDGET)

    # ------------------------------------------------------------------ entry
    def _classifier(self) -> Optional[OptionClassifier]:
        return self._llm_override if self._llm_override is not None else default_classifier(is_mock_mode())

    def warm(self) -> Dict[str, Any]:
        """Hook for the API owner: call once at startup (or in a background thread) so the first
        real offer does not pay the model's cold start (~2.6 s live). One tiny classifier call;
        never raises; does nothing in mock mode or without a configured model."""
        clf = self._classifier()
        if clf is None:
            return {"warmed": False, "reason": "no_model"}
        start = _now_ms()
        try:
            clf.classify("Warm-up: does the text say hello?",
                         [{"id": "hello", "when": "The text says hello."},
                          {"id": "none_of_these", "when": "Anything else."}],
                         {"routine": "warm-up", "text": "hello"})
            ok, reason = True, None
        except Exception as exc:  # warm-up is best effort
            ok, reason = False, type(exc).__name__
        out: Dict[str, Any] = {"warmed": ok, "ms": round(_now_ms() - start, 1)}
        if reason:
            out["reason"] = reason
        return out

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
        proposal = self._finish(proposal, meta)
        proposal = self._apply_budget(event, proposal, meta)
        self.last_meta = meta
        self._write_diary(event, proposal, meta)
        self._emit(event, proposal, meta, start_wall, latency_ms)
        return proposal

    # ------------------------------------------------------------ pop-up budget
    def _budget_for(self, routine_id: Optional[str]) -> int:
        card = self._card(routine_id) if routine_id else None
        pph = ((card or {}).get("limits") or {}).get("popups_per_hour")
        return int(pph) if isinstance(pph, int) else int(self.popup_budget)

    def popups_last_hour(self, session_id: str) -> int:
        """Proactive pop-ups shown in the last rolling hour (scenario clock). Note replies never count."""
        now = int(self._clock())
        try:
            entries = self.diary.entries(str(session_id or ""))
        except Exception:
            return 0
        return sum(1 for e in entries if e["kind"] == "offered" and (e.get("detail") or {}).get("popup")
                   and now - int(e["ts_ms"]) < POPUP_WINDOW_MS)

    def budget_left(self, session_id: str, routine_id: Optional[str] = None) -> int:
        return max(0, self._budget_for(routine_id) - self.popups_last_hour(session_id))

    @staticmethod
    def _low_value(meta: Dict[str, Any]) -> bool:
        """Kinds that wait when the budget is used up. A plain offer on the case in view still shows."""
        return meta.get("kind") == "repeat_offer" or meta.get("suggested_routine") == "draft"

    def _apply_budget(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> Dict[str, Any]:
        if proposal.get("decision") == "stay_silent" or meta.get("note_result"):
            return proposal
        session = str(event.get("session_id") or "")
        left = self.budget_left(session, meta.get("routine_id"))
        meta["popup_budget_left"] = left
        if left > 0 or not self._low_value(meta):
            return proposal
        meta.update(held_kind=meta.get("kind"), tier="silent")
        card = self._card(meta.get("routine_id"))
        p = self._silent(event, "quiet_budget", card)
        p["workflow_id"] = proposal.get("workflow_id", p["workflow_id"])
        return self._finish(p, meta)

    def _finish(self, proposal: Dict[str, Any], meta: Dict[str, Any]) -> Dict[str, Any]:
        """Kind for telemetry; the optional contract-v2 fields (PR #48) only behind the switch."""
        if proposal.get("decision") == "stay_silent":
            kind = "held_back"
        elif meta.get("kind") in ("repeat_offer", "question"):
            kind = meta["kind"]
        elif meta.get("tier") == "unsure":
            kind = "question"
        else:
            kind = "offer"
        meta["kind"] = kind
        if not self.contract_v2:
            return proposal
        p = dict(proposal, kind=kind)
        if meta.get("routine_title"):
            p["routine_name"] = str(meta["routine_title"])
        if meta.get("learned_ids"):
            p["learned_id"] = str(meta["learned_ids"][0])
        if kind == "repeat_offer" and meta.get("repeat_targets"):
            p["repeat_targets"] = [{"case_id": t["case_id"], "label": t["label"]} for t in meta["repeat_targets"]]
        if kind in ("held_back", "question") and p.get("why"):
            p["held_back_reason"] = _one_line(p["why"], 120)
        return p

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
        if notelib.clean_note(event.get("user_note")):
            return self._note_flow(event, today, meta)

        surface = str(event.get("surface") or "browser")
        text = str(event.get("visible_text") or "")
        if surface == "desktop" and not text.strip() and event.get("screenshot_b64"):
            text = self._read_screen(event, meta) or ""
            if not text.strip():
                return self._silent(event, "no_readable_text")
            event["visible_text"] = text
        if text.strip() and case_id:
            try:  # for suggested routines: what was on screen when the person acted (memory only)
                self.diary.remember_screen(str(event.get("session_id") or ""), case_id, {
                    "text": text, "app": str(event.get("app") or ""), "window": str(event.get("window_title") or "")})
            except Exception:
                pass

        card = self._match_card(event, meta, today)
        if card is None:
            return self._silent(event, "unknown_workflow")
        meta.update(routine_id=card["id"], routine_version=self._effective_version(card), routine_title=card["title"])
        if card.get("suggested"):
            meta["suggested_routine"] = card["status"]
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
        if kind == "sure" and card["status"] == "draft":
            kind = "unsure"  # a suggested routine always asks first
            meta["ask_first"] = "suggested_routine"
        meta["auto_run_allowed"] = bool(
            kind == "sure" and card.get("trust") == "auto_when_sure" and decided_by == "model"
            and meta.get("agreement") == "agree" and chk is not None and chk.option.get("safe_when_unsure")
            and repeatlib.allowed(card, chk.option))
        meta["decided_by"] = decided_by
        meta["tier"] = kind
        meta["option_id"] = chk.option["id"] if chk else cardlib.catch_all(card)["id"]
        if chk is not None:
            meta["similar_key"], meta["similar_display"] = self._similar(chk, text)
        if kind == "silent":
            return self._silent(event, reason, card, chk, text, facts)
        held = self._diary_gate(event, chk) or self._learned_stop(card, chk, text, meta)
        if held:
            if held == "already_done":
                rep = self._repeat_proposal(event, meta)
                if rep is not None:
                    return rep
            meta["tier"] = "silent"
            return self._silent(event, held, card, chk, text, facts)
        return self._build(event, card, chk, facts, text, today, kind, decided_by, others, meta)

    # ------------------------------------------------------------ screenshots
    def _screen_reader(self) -> Any:
        return self._vision_override if self._vision_override is not None else default_screen_reader(is_mock_mode())

    def _read_screen(self, event: Dict[str, Any], meta: Optional[Dict[str, Any]] = None) -> Optional[str]:
        """One vision call: screenshot -> visible text (+ app/task guess). The text is data: it goes
        through the same card cues and code checks as any screen text. Offline or on error: None.
        A changed capture in the same window needs fresh evidence."""
        meta = meta if meta is not None else {}
        reader = self._screen_reader()
        if reader is None:
            meta["screen_read"] = "no_model"
            return None
        session = str(event.get("session_id") or "")
        key = "vision|" + json.dumps([event.get(k) for k in ("app", "window_title", "case_id")])
        capture = str(event.get("screenshot_b64") or "")
        digest = hashlib.sha256(capture.encode()).hexdigest()
        cached = self.diary.screen(session, key)
        now = int(time.time() * 1000)
        if cached and cached.get("digest") == digest and now - int(cached.get("ts_ms") or 0) <= VISION_TTL_MS:
            meta["screen_read"] = "cache"
            if cached.get("app") and not event.get("app"):
                event["app"] = cached["app"]
            return cached.get("text") or None
        start = _now_ms()
        try:
            out = reader.read(capture, {"app": event.get("app"), "window_title": event.get("window_title")})
            text = _clean_screen_text(out.get("text") if isinstance(out, dict) else None)
            guess_app = _one_line((out or {}).get("app"), 60) if isinstance(out, dict) else ""
            task = _one_line((out or {}).get("task"), 80) if isinstance(out, dict) else ""
        except Exception as exc:
            meta.update(screen_read="error", screen_read_error=type(exc).__name__)
            return None
        meta.update(screen_read="model", vision_ms=round(_now_ms() - start, 1), screen_task=task)
        if guess_app and not event.get("app"):
            event["app"] = guess_app
        self.diary.remember_screen(session, key, {"text": text, "app": guess_app, "ts_ms": now, "digest": digest})
        return text or None

    # -------------------------------------------------------------- matching
    def _live_cards(self, today: Optional[date] = None) -> List[dict]:
        """Repo cards + suggested/learned cards from the overlay (validated; expired drafts turn off)."""
        out = list(self.cards)
        repo_ids = {c["id"] for c in self.cards}
        today = today or self._today()
        for card in self.learning.routines():
            if card.get("id") in repo_ids:
                continue
            if suggestlib.expired(card, today, self.expire_days):
                card["status"] = "off"
                card.setdefault("suggested", {})["expired_on"] = today.isoformat()
                try:
                    self.learning.put_routine(cardlib.validate_card(card, card["id"]))
                except Exception:
                    pass
            try:
                out.append(cardlib.validate_card(card, card["id"]))
            except cardlib.CardError:
                continue
        return out

    def _match_card(self, event: Dict[str, Any], meta: Dict[str, Any], today: Optional[date] = None) -> Optional[dict]:
        hint = str(event.get("workflow_hint") or "unknown")
        surface = str(event.get("surface") or "browser")
        # Repo cards run when active; overlay cards (suggested routines) also as drafts, always asking first.
        live = [c for c in self._live_cards(today) if surface in c["where"]["surfaces"] and (
            c["status"] == "active" or (c["status"] == "draft" and c.get("suggested")))]
        active = [c for c in live if c["status"] == "active"]
        routine_hint = str(event.get("routine_hint") or "").strip()
        if routine_hint and hint == "unknown":
            card = next((c for c in live if c["id"] == routine_hint), None)
            if card is not None:
                meta["matched_by"] = "routine_hint"
                return card
        if hint != "unknown":
            meta["matched_by"] = "workflow_hint"
            return next((c for c in active if c["where"]["workflow_hint"] == hint), None)
        if surface != "desktop":
            return None  # the browser always knows its desk
        haystack = " ".join(str(event.get(k) or "") for k in ("app", "window_title", "case_title", "visible_text"))
        scored = []
        for c in live:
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
        # Ties: a person-confirmed (active) card beats a suggested draft; two equals stay quiet.
        scored.sort(key=lambda s: (-s[0], s[1]["status"] != "active"))
        best, card = scored[0]
        runner = scored[1] if len(scored) > 1 else None
        meta["where_scores"] = {c["id"]: s for s, c in scored}
        if best < card["where"].get("min_score", 2):
            return None
        if runner is not None and runner[0] == best and runner[1]["status"] == card["status"]:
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
        clf = self._classifier()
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
        if len(out) > 2 and isinstance(out[2], dict) and out[2]:
            top = sorted(out[2].items(), key=lambda kv: -float(kv[1]))[:4]
            meta["model_probabilities"] = {str(k): round(float(v), 3) for k, v in top}
        return option_id, prob

    def _diary_context(self, event: Dict[str, Any]) -> List[str]:
        try:
            return self.diary.lines(str(event.get("session_id") or ""), 20)
        except Exception:
            return []

    def _choose(self, card: dict, checks: List[OptionCheck], rule: Optional[OptionCheck], conflict: bool,
                model: Optional[Tuple[str, float]], meta: Dict[str, Any]):
        """-> (tier, check, silent_reason, decided_by, other_candidates). See choose_tier."""
        tier, chk, reason, decided_by, others, notes = choose_tier(checks, rule, conflict, model, card["thresholds"])
        meta.update(notes)
        return tier, chk, reason, decided_by, others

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
        if card.get("suggested"):
            n = len(option.get("learned_from") or card.get("learned_from") or [])
            state = "suggested routine, asks first" if card["status"] == "draft" else "your routine"
            return f"Watched you do this {n} time{'s' if n != 1 else ''} · {state}"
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

    def _learned_notes(self, card: dict, option: dict, meta: Dict[str, Any]) -> List[dict]:
        """Confirmed 'note' items for this option (e.g. 'follow up 2 days later'); code still checks them."""
        out = [i for i in self.learning.active_for(card["id"], self._today(), kind="note")
               if i["option_id"] == option["id"]]
        for i in out:
            meta.setdefault("learned_ids", []).append(i["id"])
        return out

    def _build(self, event: Dict[str, Any], card: dict, chk: OptionCheck, facts: cardlib.Facts, text: str,
               today: date, kind: str, decided_by: str, others: List[OptionCheck],
               meta: Dict[str, Any], note: Optional[notelib.NoteResult] = None) -> Dict[str, Any]:
        opt, action = chk.option, chk.option["action"]
        atype = action["type"]
        values = self._values(event, card, opt, facts)
        p = self._base(event, card)
        ghost: List[dict] = []
        learned = self._learned_notes(card, opt, meta) if note is None else []
        if atype == "schedule_followup":
            pay_date = facts.values.get(action["date"]["next_workday_after"])
            if note is not None and note.followup is not None:
                followup = note.followup  # the person's day (already moved to a workday by notes.py)
            elif not isinstance(pay_date, date):
                return self._silent(event, "missing_facts", card)
            else:
                followup = next_workday(pay_date)
                for item in learned:
                    ch = item.get("change") or {}
                    if ch.get("field") == "date_shift_days":
                        followup = notelib.apply([dict(ch)], notelib.NoteContext(
                            card, opt, text, facts, today, followup)).followup or followup
            if isinstance(pay_date, date):
                meta["payment_date"] = pay_date.isoformat()
            meta["followup_date"] = followup.isoformat()
            if followup < today or not is_workday(followup):
                return self._silent(event, "date_in_past", card, chk, text, facts)
            values.update(followup_date=followup.isoformat(), followup_date_label=short_label(followup))
            ghost.append({"field_id": "followup-date", "label": "Follow-up date", "value": followup.isoformat()})
        elif atype == "draft_reminder":
            body = render(action.get("template"), values) or ""
            if values["case_id"] and values["case_id"] not in body:
                body = render(DEFAULT_DRAFT, values) or ""
            extra = list(note.draft_add) if note is not None else [
                notelib._sentence((i.get("change") or {}).get("value")) for i in learned
                if (i.get("change") or {}).get("field") == "draft_add"]
            extra = [x for x in extra if x]
            if extra:
                body = body.rstrip()
                parts = body.rsplit("\n\n", 1)  # before the sign-off when there is one
                body = (parts[0] + "\n\n" + "\n".join(extra) + "\n\n" + parts[1]) if len(parts) == 2 \
                    else body + "\n\n" + "\n".join(extra)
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
        what = _one_line(render(opt.get("what"), values) or opt["label"])
        if note is not None:
            why = f'Your note: "{_one_line(meta.get("note_text"), 60)}" → ' + ", ".join(note.understood or ["no change"])
            summary += " · Changed by your note"
            what = _one_line(what + " (your note)")
            confidence = CONFIDENCE["rules_screen"]
            basis = "user_note"
        elif learned:
            summary += " · Learned: " + "; ".join(i["name"] for i in learned)
        if meta.get("auto_run_allowed"):
            summary += " · Auto when sure, undo any time"
        meta["confidence_basis"] = basis
        p.update(
            decision="ask_mid_run" if opt.get("operator_must_confirm") else "offer",
            action_type=atype,
            pill_text=make_pill(core, key),
            what=what,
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
        entries = [e for e in entries if not repeatlib.is_repeat_entry(e)]  # a repeat offer is not the work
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
                self.diary.update_offer(session, case_id, inactive=True)
                entries = self.diary.entries(session, case_id)
                if any(e["kind"] == "waved_off" for e in entries):
                    continue
                offer = next((e for e in reversed(entries) if e["kind"] == "offered"), None) or {}
                self.diary.add(session, case_id, "waved_off", "waved off", routine_id=offer.get("routine_id"),
                               option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                               proposal_id=offer.get("proposal_id"))
                if offer and not repeatlib.is_repeat_entry(offer):
                    self._learn_decline(session, case_id, self.diary.recent_offer(session, case_id) or {})
        except Exception:
            pass

    def _write_diary(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> None:
        session, case_id = str(event.get("session_id") or ""), str(event.get("case_id") or "")
        try:
            routine, option = meta.get("routine_id"), meta.get("option_id")
            if meta.get("note_result"):
                self.diary.add(session, case_id, "note", meta["note_result"],
                               routine_id=routine, option_id=option)
            else:
                screen = f" (screen: {meta['screen_read']})" if meta.get("screen_read") else ""
                self.diary.add(session, case_id, "noticed",
                               f"{event.get('workflow_hint') or 'unknown'} on {event.get('surface') or 'browser'}"
                               + screen)
            if proposal.get("decision") == "stay_silent":
                # A new screen supersedes its previous offer. A rejected reply cannot cancel a newer one.
                if not event.get("user_note"):
                    self.diary.update_offer(session, case_id, inactive=True)
                held = str(proposal.get("reason_silent"))
                if held == "quiet_budget" and meta.get("held_kind"):
                    held += f" ({meta['held_kind']})"
                self.diary.add(session, case_id, "held_back", held, routine_id=routine, option_id=option)
                return
            pid = str(proposal.get("proposal_id") or "")
            if meta.get("kind") == "repeat_offer":
                self.diary.add(session, case_id, "offered", proposal.get("pill_text"), routine_id=routine,
                               option_id=repeatlib.REPEAT_PREFIX + str(option), action_type=proposal.get("action_type"),
                               proposal_id=pid, detail={"popup": True, "kind": "repeat_offer"},
                               ts_ms=int(self._clock()))
                self.diary.remember_offer(session, repeatlib.REPEAT_PREFIX + pid, {
                    "proposal_id": pid, "case_id": case_id, "targets": meta.get("repeat_targets") or []})
                return
            self.diary.add(session, case_id, "offered", proposal.get("pill_text") or proposal.get("what"),
                           routine_id=routine, option_id=option, action_type=proposal.get("action_type"),
                           proposal_id=pid, ts_ms=int(self._clock()),
                           detail={"popup": not meta.get("note_result"), "kind": meta.get("kind")})
            ghosts = {g["field_id"]: g["value"] for g in proposal.get("ghost_fields") or []}
            previous = (self.diary.recent_offer(session, case_id) or {}) if meta.get("note_result") else {}
            self.diary.remember_offer(session, case_id, {
                "proposal_id": pid, "routine_id": routine, "option_id": option,
                "similar_key": meta.get("similar_key", previous.get("similar_key", "")),
                "similar_display": meta.get("similar_display", previous.get("similar_display", "")),
                "text": str(previous.get("text") or event.get("visible_text") or "")[:2000],
                "case_title": str(event.get("case_title") or previous.get("case_title") or ""),
                "surface": str(event.get("surface") or "browser"),
                "workflow_hint": str(event.get("workflow_hint") or "unknown"),
                "followup": ghosts.get("followup-date"),
                "note_state": meta.get("note_state") or previous.get("note_state") or {},
                "proposal": {k: v for k, v in proposal.items()},
            })
            card = self._card(routine)
            if card is not None and card.get("suggested"):
                self._touch_routine(card["id"], accepted=False)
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
        offer = self.diary.outcome_offer(session_id, case_id, proposal_id)
        if not offer:
            return {"recorded": False, "kind": kind}
        recent = self.diary.recent_offer(session_id, case_id) or {}
        if (not repeatlib.is_repeat_entry(offer) and recent and kind not in ("finished", "undone")
                and offer.get("proposal_id") != recent.get("proposal_id")):
            return {"recorded": False, "kind": kind}
        text = kind + (f": {short(detail, 80)}" if detail else "")
        added = self.diary.add(session_id, case_id, kind, text, routine_id=offer.get("routine_id"),
                               option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                               proposal_id=offer.get("proposal_id"))
        result: Dict[str, Any] = {"recorded": True, "kind": kind}
        if not added:
            return result
        answer = str(detail or "").strip()
        if repeatlib.is_repeat_entry(offer):
            # A repeat offer: declined -> never again this session (diary); accepted -> the caller must
            # send ONE NoticeEvent per target; each gets its own evidence run and code check.
            info = self.diary.recent_offer(session_id, repeatlib.REPEAT_PREFIX + str(offer.get("proposal_id"))) or {}
            if kind in ("accepted", "finished") or (kind == "answered" and answer.lower() == "yes"):
                result["repeat_targets"] = info.get("targets") or []
                result["next_step"] = "send one notice per target; nothing runs as a batch"
            return result
        if (offer.get("proposal_id") == recent.get("proposal_id")
                and (kind in ("accepted", "finished", "waved_off") or (kind == "answered" and answer.lower() == "no"))):
            self.diary.update_offer(session_id, case_id, inactive=True)
            if kind == "finished" and recent.get("inactive"):
                return result  # An earlier acceptance already considered a repeat for this offer.
        if kind == "waved_off" or (kind == "answered" and answer.lower() == "no"):
            result["learning"] = self._learn_decline(session_id, case_id, recent)
        elif kind == "answered" and answer:
            result["learning"] = self._learn(session_id, case_id, recent,
                                             recent.get("option_id") if answer.lower() == "yes" else answer)
        if kind in ("accepted", "finished"):
            card = self._card(offer.get("routine_id"))
            if card is not None and card.get("suggested") and kind == "accepted":
                result["routine"] = self._touch_routine(card["id"], accepted=True)
            nxt = self._repeat_proposal({"session_id": session_id, "case_id": case_id,
                                         "visible_text": recent.get("text") or "",
                                         "surface": recent.get("surface") or "browser",
                                         "workflow_hint": recent.get("workflow_hint") or "unknown"}, {}, emit=True)
            if nxt is not None:
                result["next_proposal"] = nxt
        return result

    def _card(self, card_id: Optional[str]) -> Optional[dict]:
        return next((c for c in self._live_cards() if c["id"] == card_id), None)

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

    def pending_learning(self, session_id: Optional[str] = None) -> List[Dict[str, Any]]:
        """Items waiting for the person, each with `question` and `choices` ["Yes", "Just today"].
        With `session_id` (a proactive question in the UI): [] while the pop-up budget is used up;
        the hold is written to the diary (History). Without it: all items (e.g. a settings page)."""
        items = self.learning.pending()
        if session_id is None or not items:
            return items
        if self.budget_left(str(session_id)) > 0:
            return items
        try:
            self.diary.add(str(session_id), "", "held_back", f"quiet_budget (learning question x{len(items)})")
        except Exception:
            pass
        return []

    def confirm_learning(self, item_id: str, choice: str = "Yes") -> Optional[Dict[str, Any]]:
        """Answer a pending item: "Yes" (until undone) or "Just today" (ends with the scenario day)."""
        return self.learning.confirm(item_id, choice, self._today())

    def undo_learning(self, item_id: str) -> bool:
        return self.learning.undo(item_id)

    def list_learned(self) -> List[Dict[str, Any]]:
        """For a UI note like 'Learned: Already paid -> stay quiet · Undo'."""
        return self.learning.list()

    # ------------------------------------------------------------ user notes
    def apply_note(self, session_id: str, case_id: str, note: str, proposal_id: Optional[str] = None) -> Dict[str, Any]:
        """Hook for the API owner: the person answered an offer with a note ("set it for Wednesday").
        Same as sending a NoticeEvent with `user_note` (+ `in_reply_to`). Returns the updated Proposal."""
        recent = self.diary.recent_offer(str(session_id or ""), str(case_id or "")) or {}
        event = {"session_id": str(session_id or ""), "case_id": str(case_id or ""),
                 "surface": recent.get("surface") or "browser", "workflow_hint": recent.get("workflow_hint") or "unknown",
                 "case_title": recent.get("case_title") or "", "idle_ms": MIN_IDLE_MS, "user_typing": False,
                 "user_note": str(note or "")}
        if proposal_id:
            event["in_reply_to"] = str(proposal_id)
        return self.evaluate_notice(event)

    def _note_interpreter(self) -> Any:
        return self._note_override if self._note_override is not None else default_note_interpreter(is_mock_mode())

    def _note_flow(self, event: Dict[str, Any], today: date, meta: Dict[str, Any]) -> Dict[str, Any]:
        """The note is the only instruction Pip takes; it may only change what the card allows."""
        session, case_id = str(event.get("session_id") or ""), str(event.get("case_id") or "")
        note = notelib.clean_note(event.get("user_note"))
        meta.update(note_text=note, decided_by="rules")
        recent = self.diary.recent_offer(session, case_id) or {}
        card = self._card(recent.get("routine_id"))
        state = dict(recent.get("note_state") or {})
        option = cardlib.option_by_id(card, state.get("option_id") or recent.get("option_id") or "") if card else None
        if (card is None or option is None or option.get("catch_all") or recent.get("inactive")
                or ("in_reply_to" in event and event["in_reply_to"] != recent.get("proposal_id"))
                or (event.get("visible_text") and event["visible_text"][:2000] != recent.get("text"))):
            meta["note_result"] = "no_offer"
            return self._silent(event, "no_offer_for_note")
        meta.update(routine_id=card["id"], routine_version=self._effective_version(card), routine_title=card["title"],
                    option_id=option["id"])
        text = str(recent.get("text") or "")
        record = cardlib.load_case_record(card, case_id) if card.get("case_records") else None
        facts = cardlib.read_facts(card, text, today, record)
        followup = state.get("followup") or recent.get("followup")
        ctx = notelib.NoteContext(card, option, text, facts, today,
                                  date.fromisoformat(followup) if followup else None, list(state.get("draft_add") or []))
        changes, refusal = notelib.parse_offline(note, ctx)
        if not changes and not refusal:
            interp = self._note_interpreter()
            if interp is not None:
                try:
                    raw = interp.interpret(note, notelib.allowed_fields(ctx), {
                        "offer": (recent.get("proposal") or {}).get("what") or option["label"],
                        "today": today.isoformat()})
                    changes = notelib.from_model(raw, ctx)
                    meta.update(llm_used=True, note_model_field=str((raw or {}).get("field")) if isinstance(raw, dict)
                                else "bad")
                    if changes:
                        meta["decided_by"] = "model"
                except Exception as exc:
                    meta.update(llm_fallback=True, llm_fallback_reason=type(exc).__name__)
        if refusal:
            res = notelib.NoteResult("question", option, question=refusal)
        else:
            res = notelib.apply(changes, ctx)
        meta.update(note_result=res.status, note_fields=[c["field"] for c in changes])
        pid = event.get("in_reply_to") or recent.get("proposal_id")
        if res.status == "cancel":
            self.record_outcome(session, case_id, "answered", "no", pid)
            return self._silent(event, "user_cancelled", card)
        if res.status == "question":
            meta["kind"] = "question"
            old = dict(recent.get("proposal") or {})
            if not old:
                return self._silent(event, "no_offer_for_note", card)
            old.update(proposal_id=f"prop-{uuid.uuid4().hex[:8]}", why=_one_line(res.question))
            others = [o["label"] for o in card["options"] if not o.get("catch_all") and o is not option][:3]
            old["alternatives"] = list(dict.fromkeys(others + ["Cancel"]))
            meta["option_id"] = option["id"]
            return old
        chk = cardlib.check_option(res.option, text, facts)
        meta.update(option_id=res.option["id"], tier="sure",
                    note_state={"option_id": res.option["id"], "draft_add": res.draft_add,
                                "followup": res.followup.isoformat() if res.followup else None})
        meta["similar_key"], meta["similar_display"] = self._similar(chk, text)
        p = self._build(event, card, chk, facts, text, today, "sure", meta["decided_by"], [], meta, note=res)
        if p.get("decision") == "stay_silent":
            return p
        p["evidence_quote"] = p["evidence_quote"] or (recent.get("proposal") or {}).get("evidence_quote")
        self._learn_from_note(session, case_id, card, res, recent)
        return p

    def _learn_from_note(self, session: str, case_id: str, card: dict, res: notelib.NoteResult,
                         recent: Dict[str, Any]) -> None:
        """The same kind of note twice -> a pending learned item (asks once); option switches reuse 'use'."""
        try:
            if res.switched:
                self._learn(session, case_id, recent, res.option["id"])
            for key, display, change in res.learn:
                self._note_learning(session, case_id, card, res.option, lambda k=key, d=display, c=change:
                                    self.learning.observe_note(card["id"], res.option, k, d, c, case_id))
        except Exception:
            pass

    # --------------------------------------------------------------- repeats
    def _repeat_proposal(self, event: Dict[str, Any], meta: Dict[str, Any], emit: bool = False) -> Optional[Dict[str, Any]]:
        """List checked targets only. Each needs its own fresh notice and approval before execution."""
        if not self.contract_v2:
            return None
        session = str(event.get("session_id") or "")
        try:
            entries = self.diary.entries(session)
        except Exception:
            return None
        plan = repeatlib.plan(entries, str(event.get("case_id") or ""), str(event.get("visible_text") or ""))
        if plan is None:
            return None
        routine_id, option_id, atype = plan.shape
        card = self._card(routine_id)
        option = cardlib.option_by_id(card, option_id) if card else None
        if not repeatlib.allowed(card, option) or option["action"]["type"] != atype:
            return None
        today = self._today()
        targets, dropped = [], []
        for t in plan.targets:
            recent = self.diary.recent_offer(session, t["case_id"]) or {}
            text = recent.get("text") or ""
            if (not text or recent.get("inactive") or recent.get("routine_id") != routine_id
                    or recent.get("option_id") != option_id):
                dropped.append(t["case_id"])
                continue
            facts = cardlib.read_facts(card, text, today, None)
            checks = [cardlib.check_option(o, text, facts) for o in card["options"]]
            self._apply_learned(card, checks, text, {})
            rule, conflict = self._rule_choice(checks)
            if (conflict or not rule or rule.option["id"] != option_id
                    or self._learned_stop(card, rule, text, recent)):
                dropped.append(t["case_id"])
                continue
            targets.append(dict(t, checked="code_check_passed"))
        if not targets:
            return None
        n = len(targets)
        case_id = str(event.get("case_id") or "") or targets[0]["case_id"]
        local = {"kind": "repeat_offer", "routine_id": routine_id, "routine_title": card["title"], "option_id": option_id,
                 "decided_by": "rules", "repeat_trigger": plan.trigger, "repeat_done": plan.done,
                 "repeat_targets": targets, "repeat_dropped": dropped, "tier": "sure", "auto_run_allowed": False}
        meta.update(local)
        ids = ", ".join(t["case_id"] for t in targets)
        done = ", ".join(plan.done)
        why = f"You did this for {done}" + (f"; {n} similar open" if plan.trigger == "visible_cases" else "")
        p = self._base({**event, "case_id": case_id}, card)
        p.update(
            # Older executors dispatch on action_type alone, even for an empty set of fields.
            decision="offer", action_type="none",
            pill_text=make_pill("Same for the other one" if n == 1 else f"Same for the other {n}", PILL_KEY),
            what=_one_line(f"{option['label']} for {ids} · each checked first"),
            why=_one_line(why),
            source_summary=_one_line(f"Same steps as {done} this session · one at a time, you confirm each"),
            confidence=CONFIDENCE_REPEAT,
            requires_send_confirmation=atype == "draft_reminder",
            alternatives=[f"{t['case_id']} · {t['label']}" if t["label"] != t["case_id"] else t["case_id"]
                          for t in targets],
        )
        if emit:  # produced outside evaluate_notice (after an outcome): own diary line + span
            local["latency_ms"] = 0.0
            p = self._finish(p, local)
            p = self._apply_budget({**event, "case_id": case_id}, p, local)
            self._write_diary({**event, "case_id": case_id}, p, local)
            self._emit({**event, "case_id": case_id, "idle_ms": MIN_IDLE_MS}, p, local, int(time.time() * 1000), 0.0)
            if p.get("decision") == "stay_silent":
                return None
        return p

    # ------------------------------------------------------- steps + routines
    def record_step(self, session_id: str, step: Dict[str, Any]) -> Dict[str, Any]:
        """Hook for the API owner (POST /observe): one StepEvent (contract PR #48). Metadata only:
        values for password/secret-like fields are dropped. May create a suggested routine quietly."""
        step = dict(step or {})
        if step.keys() - STEP_FIELDS or (session_id and step.get("session_id", session_id) != session_id):
            raise ValueError("unexpected step fields or session")
        kind = str(step.get("kind") or "")
        if kind not in STEP_KINDS:
            raise ValueError(f"unknown step kind {kind!r} (allowed: {', '.join(STEP_KINDS)})")
        session = str(session_id or step.get("session_id") or "")
        case_id = str(step.get("case_id") or "")
        target = _one_line(step.get("target"), 80)
        value = _one_line(step.get("value"), 120)
        if (SECRET_TARGET.search(target) or SECRET_TARGET.search(str(step.get("window_title") or ""))
                or SECRET_VALUE.search(value)):
            value = ""
        detail = {"app": _one_line(step.get("app"), 60), "window": _one_line(step.get("window_title"), 80),
                  "kind": kind, "target": target, "surface": str(step.get("surface") or "desktop")}
        if value:
            detail["value"] = value
        self.diary.add(session, case_id, "step", f"{kind} {target}".strip(), detail=detail)
        out: Dict[str, Any] = {"recorded": True}
        found = self._maybe_suggest(session)
        if found:
            out["suggested"] = found
        return out

    def steps(self, session_id: str) -> List[Dict[str, Any]]:
        """Observed steps plus coarse steps derived from notices and outcomes (oldest first)."""
        out = []
        for e in self.diary.entries(str(session_id or "")):
            if e["kind"] == "step":
                out.append(dict(e["detail"] or {}, case_id=e["case_id"], ts_ms=e["ts_ms"], derived=False))
            elif e["kind"] == "noticed":
                out.append({"case_id": e["case_id"], "kind": "read", "target": e["text"], "ts_ms": e["ts_ms"],
                            "derived": True})
            elif e["kind"] in ("accepted", "finished") and not repeatlib.is_repeat_entry(e):
                out.append({"case_id": e["case_id"], "kind": "save", "target": f"{e.get('routine_id')}:"
                            f"{e.get('option_id')}", "ts_ms": e["ts_ms"], "derived": True})
        return out

    def _namer(self) -> Any:
        return self._namer_override if self._namer_override is not None else default_namer(is_mock_mode())

    def _maybe_suggest(self, session: str) -> List[Dict[str, Any]]:
        try:
            entries = self.diary.entries(session)
        except Exception:
            return []
        steps = [e for e in entries if e["kind"] == "step"]
        if not steps:
            return []
        covered = {e["case_id"] for e in entries if e["kind"] in ("accepted", "finished")}
        screens = {}
        for cid in {e["case_id"] for e in steps if e["case_id"]}:
            info = self.diary.screen(session, cid)
            if info:
                screens[cid] = info
        today = self._today()
        found = []
        known = {(r.get("suggested") or {}).get("signature") for r in self.learning.routines()}
        merged = getattr(self.learning, "_merged_cases", None)
        if merged is None:
            merged = self.learning._merged_cases = set()  # process memory: (signature, case) already merged
        for p in suggestlib.find_patterns(steps, screens, covered, today):
            if p.signature in known:
                continue
            start, start_wall = _now_ms(), int(time.time() * 1000)
            live = [c for c in self._live_cards(today) if c["status"] == "active"]
            card = suggestlib.covering_card(live, p)
            option = suggestlib.same_shape_option(card, p) if card else None
            if card is not None and option is not None:
                new = [c for c in p.cases if (p.signature, c) not in merged and p.texts.get(c)]
                item = None
                for cid in new:
                    merged.add((p.signature, cid))
                    item = self._note_learning(session, cid, card, option, lambda c=cid: self.learning.observe(
                        card["id"], option, p.texts[c], c, watched=True))
                if not new:
                    continue
                res = {"status": "merged", "routine_id": card["id"], "option_id": option["id"],
                       "learned_id": (item or {}).get("id"), "cases": p.cases}
                decided_by = "rules"
            else:
                name, decided_by = suggestlib.name_for(p, self._namer())
                try:
                    draft = suggestlib.draft_card(p, name, today, self.activate_after)
                except cardlib.CardError:
                    self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": decided_by,
                                                         "status": "invalid"},
                                     {"shape": p.shape}, None, start_wall, _now_ms() - start,
                                     [("suggested_card_valid", 0.0, "card failed validation")], session)
                    continue
                self.learning.put_routine(draft)
                self.diary.add(session, p.cases[-1], "learned", f"suggested routine: {name}", routine_id=draft["id"],
                               option_id=suggestlib.OPTION_ID)
                res = {"status": "created", "routine_id": draft["id"], "name": name, "cases": p.cases}
            found.append(res)
            self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": decided_by,
                                                  "status": res["status"], "cases": len(p.cases)},
                             {"shape": p.shape}, {"status": res["status"]}, start_wall, _now_ms() - start,
                             [("suggested_card_valid", 1.0, res["status"])], session)
        return found

    def _touch_routine(self, routine_id: str, accepted: bool) -> Optional[Dict[str, Any]]:
        """Suggested routine used: refresh last_used; count accepts; active after `activate_after` accepts
        (each accept is the person's OK, so the card counts as confirmed by the user)."""
        card = self.learning.get_routine(routine_id)
        if card is None:
            return None
        meta = card.setdefault("suggested", {})
        meta["last_used"] = self._today().isoformat()
        if accepted:
            meta["accepts"] = int(meta.get("accepts") or 0) + 1
            if card["status"] == "draft" and meta["accepts"] >= int(meta.get("activate_after") or self.activate_after):
                card.update(status="active", confirmed_by_user=True)
                meta["activated_on"] = self._today().isoformat()
        try:
            self.learning.put_routine(cardlib.validate_card(card, routine_id))
        except cardlib.CardError:
            return None
        return {"id": routine_id, "status": card["status"], "accepts": meta.get("accepts", 0)}

    def list_routines(self) -> List[Dict[str, Any]]:
        """Hook for the UI owner: every routine (RoutineCard shape of PR #48 + editable/suggested info)."""
        out = []
        for c in self._live_cards():
            meta = c.get("suggested") or {}
            item = {"id": c["id"], "title": c["title"], "version": int(c["version"]), "status": c["status"],
                    "trust": c["trust"], "options_count": len([o for o in c["options"] if not o.get("catch_all")]),
                    "editable": bool(meta), "learned_from": list(c.get("learned_from") or [])}
            if meta:
                item["suggested"] = {k: meta.get(k) for k in ("accepts", "activate_after", "last_used", "created_on",
                                                              "expired_on", "app") if meta.get(k) is not None}
            out.append(item)
        return out

    def get_routine(self, routine_id: str) -> Optional[Dict[str, Any]]:
        return next((json.loads(json.dumps(c)) for c in self._live_cards() if c["id"] == routine_id), None)

    def update_routine(self, routine_id: str, patch: Dict[str, Any]) -> Dict[str, Any]:
        """Rename / edit a suggested routine. Full card validation; raises CardError (or KeyError for
        an unknown or repo card: repo cards change only through a PR). Setting status 'active' is the
        person's confirmation. The id cannot change; the version goes up by one."""
        card = self.learning.get_routine(routine_id)
        if card is None:
            raise KeyError(f"{routine_id!r} is not an editable routine (repo cards change through a PR)")
        patch = dict(patch or {})
        for key in ("id", "schema_version", "suggested"):
            patch.pop(key, None)
        card.update(patch)
        if card.get("status") == "active":
            card["confirmed_by_user"] = True
        card["version"] = int(card.get("version") or 1) + 1
        card = cardlib.validate_card(card, routine_id)
        return self.learning.put_routine(card)

    def delete_routine(self, routine_id: str) -> bool:
        return self.learning.remove_routine(routine_id)

    # -------------------------------------------------------------- telemetry
    def _emit_event(self, name: str, metadata: Dict[str, Any], span_input: Any, output: Any, start_wall: int,
                    latency_ms: float, scores: list, session_id: Optional[str]) -> None:
        """Span + scores for decisions made outside evaluate_notice (suggested routines)."""
        metadata = {"mock_mode": is_mock_mode(), "latency_ms": round(latency_ms, 2), **metadata}
        try:
            try:
                trace_id = self.telemetry.record_span(name, metadata, input=span_input, output=output,
                                                      start_ms=start_wall, end_ms=start_wall + int(round(latency_ms)),
                                                      session_id=session_id)
            except TypeError:
                trace_id = self.telemetry.record_span(name, metadata)
        except Exception:
            return
        record_score = getattr(self.telemetry, "record_score", None)
        if trace_id and callable(record_score):
            for sname, value, comment in scores:
                try:
                    record_score(trace_id, sname, value, comment)
                except Exception:
                    pass

    def _emit(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any], start_wall: int,
              latency_ms: float) -> None:
        span_input = {k: event[k] for k in ("session_id", "surface", "idle_ms", "user_typing",
                                           "reply_visible", "facts_visible") if k in event}
        span_output = {k: proposal.get(k) for k in ("proposal_id", "decision", "action_type", "confidence",
                                                   "requires_send_confirmation", "kind")}
        metadata = {
            "workflow_id": proposal.get("workflow_id"),
            "case_id": proposal.get("case_id"),
            "decision": proposal.get("decision"),
            "action_type": proposal.get("action_type"),
            "reason_silent": proposal.get("reason_silent"),
            "mock_mode": is_mock_mode(),
            **{k: v for k, v in meta.items() if k in TRACE_FIELDS},
        }
        trace_id = None
        try:
            try:
                trace_id = self.telemetry.record_span(
                    "notice_recall",
                    metadata,
                    input=span_input,
                    output=span_output,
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
        for name, value, comment in self._scores(event, proposal, latency_ms) + self._kind_scores(event, proposal, meta):
            try:
                record_score(trace_id, name, value, comment)
            except Exception:
                pass

    @staticmethod
    def _kind_scores(event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> list:
        """Regression guards for the #41 decision types, re-checked on the output."""
        out = []
        gate_ok = not (proposal.get("action_type") == "draft_reminder" and proposal.get("decision") != "stay_silent"
                       and not proposal.get("requires_send_confirmation"))
        if meta.get("note_result"):
            out.append(("note_send_gate_kept", 1.0 if gate_ok else 0.0, str(meta.get("note_result"))))
        if meta.get("kind") == "repeat_offer":
            batch_free = (proposal.get("action_type") == "none" and not proposal.get("ghost_fields")
                          and len(meta.get("repeat_targets") or []) >= 1)
            out.append(("repeat_one_at_a_time", 1.0 if batch_free and gate_ok else 0.0, meta.get("repeat_trigger")))
        if meta.get("screen_read"):
            silent_ok = meta["screen_read"] == "model" or proposal.get("decision") == "stay_silent" \
                or meta["screen_read"] == "cache"
            out.append(("screen_read_safe", 1.0 if silent_ok else 0.0, meta["screen_read"]))
        if meta.get("suggested_routine") == "draft":
            out.append(("suggested_asks_first", 1.0 if meta.get("tier") != "sure" else 0.0, None))
        return out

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
