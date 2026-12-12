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
import threading
import time
import uuid
from datetime import date
from pathlib import Path
from collections import Counter
from typing import Any, Callable, Dict, List, Optional, Tuple

from backend.llm import client as llm_client
from backend.llm.policy import TASKS
from backend.recall import backtest as backtestlib
from backend.recall import budget as budgetlib
from backend.recall import cards as cardlib
from backend.recall import checks as checklib
from backend.recall import edits as editlib
from backend.recall import handover as handoverlib
from backend.recall import notes as notelib
from backend.recall import plain as plainlib
from backend.recall import repeat as repeatlib
from backend.recall import share as sharelib
from backend.recall import stats as statslib
from backend.recall import suggest as suggestlib
from backend.recall import trust as trustlib
from backend.recall.cards import OptionCheck
from backend.recall.dates import is_workday, next_workday, short_label
from backend.recall.diary import OUTCOME_KINDS, STEP_KINDS, SessionDiary, shared_diary, short
from backend.recall.learning import LearningOverlay, normalise, public_item, shared_overlay
from backend.recall.privacy import SECRET_TARGET, SECRET_VALUE  # noqa: F401  (moved unchanged from here)
from backend.recall.llm import (LLM_MODES, LOCAL_BASE_URL, LOCAL_DEFAULT_MODEL, OptionClassifier, default_classifier,
                                default_edit_interpreter, default_mistake_pointer, default_namer,
                                default_note_interpreter, default_screen_reader, is_loopback_url, llm_configured,
                                probe_local_llm, _chat_client)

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
    "wrong_case": "the reply names a different invoice",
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
GATE_REASONS = ("user_typing", "idle_below_threshold", "case_waved_off", "internal_error")
STEP_FIELDS = {"session_id", "surface", "app", "window_title", "case_id", "kind", "target", "value", "ts_ms"}

# Keep decision diagnostics, not the event/response bodies or model-generated prose.
TRACE_FIELDS = {
    "routine_id", "routine_version", "option_id", "kind", "tier", "decided_by", "facts_source",
    "matched_by", "rule_matches", "idle_floor_ms", "trace_read_pause_ms", "latency_ms", "diary_lines",
    "llm_used", "llm_fallback", "llm_fallback_reason", "llm_model", "llm_base_is_default", "model_option",
    "model_probability", "model_probability_raw", "model_overruled", "agreement", "threshold_ask",
    "threshold_offer", "sure_via", "note_result", "repeat_trigger", "screen_read", "vision_ms",
    "suggested_routine", "auto_run_allowed", "held_kind", "card_errors", "error",
    # #55: enums, ids and counts only (no screen, note or reply text)
    "trust_auto", "trust_id", "trust_state", "trust_blocked", "trust_never", "ask_first", "decision_cache",
    "model_skipped", "popup_budget_left", "popup_limit", "popup_base", "prepare",
    # #101: enums, ids and counts only
    "model_rescue", "check_kind", "check_result", "severity", "handover_reason", "share",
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


MODEL_ALONE_MIN = 0.6  # no cue supports the pick, so the model has to be surer than when it agrees with a rule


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
        if rule is None and not conflict and mc.model_only_ok:
            if prob < MODEL_ALONE_MIN:
                notes["agreement"] = "below_alone"
                return "silent", None, "low_confidence", "model", [], notes
            # #101: the model understood new wording; code confirmed facts, no other cue, no never_if.
            notes.update(agreement="model_only_no_cue", model_rescue=str(mc.blocked_by))
            return "unsure", mc, None, "model", [], notes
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
        edit_interpreter: Any = None,
        rules_fast: Optional[bool] = None,
        mistake_pointer: Any = None,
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
        self._inflight: Dict[str, threading.Event] = {}  # decisions being asked right now (prepare + notice)
        self._inflight_lock = threading.Lock()
        self.contract_v2 = contract_v2_on() if contract_v2 is None else bool(contract_v2)
        self.activate_after = activate_after or _env_int("PIP_SUGGEST_ACTIVATE_AFTER", suggestlib.ACTIVATE_AFTER)
        self.expire_days = expire_days or _env_int("PIP_SUGGEST_EXPIRE_DAYS", suggestlib.EXPIRE_DAYS)
        self._clock = clock or (lambda: time.time() * 1000.0)  # scenario clock in ms (tests inject one)
        self.popup_budget = popup_budget if popup_budget is not None else _env_int("PIP_POPUP_BUDGET", POPUP_BUDGET)
        self._edit_override = edit_interpreter
        self._pointer_override = mistake_pointer  # #101 live seam: points at a mismatch, code confirms
        self.rules_fast = rules_fast if rules_fast is not None else os.environ.get(
            "PIP_RULES_FAST", "").strip().lower() not in ("0", "false", "no", "off")
        # Runtime LLM choice (opt-in): None keeps the classic env behaviour (offline rules while MOCK_MODE is on).
        self._llm_config: Optional[Dict[str, Any]] = None
        self._local_url = LOCAL_BASE_URL  # the last loopback URL chosen; kept while the mode or model changes
        if os.environ.get("PIP_LLM_MODE", "").strip().lower() == "local":
            env_url = os.environ.get("OPENAI_BASE_URL", "").strip()
            self.set_llm_mode("local", model=os.environ.get("OLLAMA_MODEL", "").strip() or None,
                              base_url=env_url if env_url and is_loopback_url(env_url) else None)
        elif os.environ.get("PIP_LLM_MODE", "").strip().lower() in ("mock", "cloud"):
            self.set_llm_mode(os.environ["PIP_LLM_MODE"].strip().lower())

    # ------------------------------------------------------------------ entry
    def _classifier(self) -> Optional[OptionClassifier]:
        return self._llm_override if self._llm_override is not None else default_classifier(
            is_mock_mode(), self._llm_config)

    # ------------------------------------------------------- brain mode (mock | local | cloud)
    @property
    def llm_mode(self) -> str:
        """The mode in force: "mock" (offline rules), "local" (Ollama on this machine) or "cloud" (OpenAI)."""
        cfg = self._llm_config
        if cfg is not None:
            return cfg["mode"]
        return "cloud" if not is_mock_mode() and llm_configured() else "mock"

    def set_llm_mode(self, mode: str, model: Optional[str] = None, base_url: Optional[str] = None) -> Dict[str, Any]:
        """Switch the brain at runtime. "mock" is the deterministic rules, "local" an Ollama-style server on
        127.0.0.1/localhost/[::1] (no key, temperature 0), "cloud" OpenAI. Raises ValueError on bad input.
        Any model error later falls back to the offline rules, so a switch can never break a run."""
        mode = str(mode or "").strip().lower()
        if mode not in LLM_MODES:
            raise ValueError("mode must be one of: " + ", ".join(LLM_MODES))
        if base_url is not None and not is_loopback_url(base_url):
            raise ValueError("base_url must point to this machine (127.0.0.1, localhost or [::1])")
        if model is not None and (not isinstance(model, str) or not model.strip() or len(model) > 120):
            raise ValueError("model must be a short non-empty string")
        if base_url is not None:
            self._local_url = base_url.strip().rstrip("/")
        cfg: Dict[str, Any] = {"mode": mode}
        if mode == "local":
            cfg["base_url"] = self._local_url
            if model:
                cfg["model"] = model.strip()
            else:  # the default model, else the best installed one
                found = probe_local_llm(cfg["base_url"])
                cfg["model"] = LOCAL_DEFAULT_MODEL if not found["available"] else found["recommended_model"]
        self._llm_config = cfg
        return self.llm_status(probe=False)

    def llm_status(self, probe: bool = True) -> Dict[str, Any]:
        """Never contains a key. `local` is probed with a 1 s timeout (offline = available false)."""
        cfg = self._llm_config or {}
        mode = self.llm_mode
        base_url = str(cfg.get("base_url") or self._local_url)
        local = probe_local_llm(base_url) if probe else {"available": None, "base_url": base_url, "models": []}
        local = {"available": local["available"], "base_url": local["base_url"], "models": list(local["models"]),
                 "default_model": LOCAL_DEFAULT_MODEL}
        clf = self._classifier()
        active = getattr(clf, "chat_model" if mode == "local" else "model", "") if clf is not None else ""
        return {"mode": mode, "active_model": active or ("rules" if mode == "mock" else ""), "local": local,
                "cloud_configured": bool(os.environ.get("OPENAI_API_KEY", "").strip()),
                "calls": llm_client.summary(),
                "last_outcome": (llm_client.recent() or [{"outcome": ""}])[-1]["outcome"]}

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

    def _log(self, session_id: str, case_id: str, kind: str, text: str = "", **kw: Any) -> Optional[dict]:
        """Diary line stamped with the scenario day (stats and day lines count by it)."""
        kw.setdefault("day", self._today().isoformat())
        return self.diary.add(session_id, case_id, kind, text, **kw)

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
        return sum(1 for e in entries if e["kind"] in ("offered", "warned") and (e.get("detail") or {}).get("popup")
                   and now - int(e["ts_ms"]) < POPUP_WINDOW_MS)

    def budget_now(self, session_id: str, routine_id: Optional[str] = None) -> Dict[str, Any]:
        """The adaptive hourly limit (#55): base +1 after a streak of accepts, -1 after wave-offs (budget.py)."""
        base = self._budget_for(routine_id)
        try:
            entries = self.diary.entries(str(session_id or ""))
        except Exception:
            entries = []
        out = budgetlib.adapt(base, entries, int(self._clock()))
        out["shown_last_hour"] = self.popups_last_hour(session_id)
        out["left"] = max(0, out["limit"] - out["shown_last_hour"])
        return out

    def budget_left(self, session_id: str, routine_id: Optional[str] = None) -> int:
        return self.budget_now(session_id, routine_id)["left"]

    @staticmethod
    def _low_value(meta: Dict[str, Any]) -> bool:
        """Kinds that wait when the budget is used up. A plain offer on the case in view still shows."""
        return meta.get("kind") == "repeat_offer" or meta.get("suggested_routine") == "draft"

    def _apply_budget(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> Dict[str, Any]:
        if proposal.get("decision") == "stay_silent" or meta.get("note_result"):
            return proposal
        session = str(event.get("session_id") or "")
        now = self.budget_now(session, meta.get("routine_id"))
        left = now["left"]
        meta.update(popup_budget_left=left, popup_limit=now["limit"], popup_base=now["base"])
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
        if kind == "question" and meta.get("agreement") == "model_only_no_cue":
            # Marks "Maybe ...?" offers: a person may say yes to one, after the code repeats its checks.
            proposal = dict(proposal, model_read=True)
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
        card = self._match_card(event, meta, today)
        if card and (card.get("limits") or {}).get("screen_flag") == "reply_visible":
            # A quoted thread must neither supply a promise nor veto the customer's latest reply.
            text = cardlib.latest_reply(text)
            event["visible_text"] = text
            # The Mail window title and its visible reply can belong to different invoices.
            # Do not let the title win a conflict or use a quoted message to disambiguate.
            pattern = card["where"].get("case_id_pattern")
            if surface == "desktop" and pattern and any(
                m[0].casefold() != case_id.casefold() for m in re.finditer(pattern, text, re.I)
            ):
                return self._silent(event, "wrong_case", card)
        if text.strip() and case_id:
            try:  # for suggested routines: what was on screen when the person acted (memory only)
                self.diary.remember_screen(str(event.get("session_id") or ""), case_id, {
                    "text": text, "app": str(event.get("app") or ""), "window": str(event.get("window_title") or "")})
            except Exception:
                pass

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
        fast = self._fast_rule(card, checks, rule, conflict, text, meta)
        model = None if fast else self._ask_model(card, event, text, facts, meta)
        if model is not None:
            picked = next((c for c in checks if c.option["id"] == model[0]), None)
            if picked is not None:
                picked.model_only_ok = cardlib.model_only_ok(card, picked, checks, text, facts, today)
        kind, chk, reason, decided_by, others = self._choose(card, checks, rule, conflict, model, meta)
        if fast and decided_by == "rules":
            decided_by = "rules_fast"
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
        if kind == "sure":
            self._trust_check(card, chk.option, meta)
        return self._build(event, card, chk, facts, text, today, kind, decided_by, others, meta)

    # ------------------------------------------------------------ trust ladder
    def _fingerprint(self, card: dict) -> str:
        try:
            bump = self.learning.version_bump(card["id"], self._today())
        except Exception:
            bump = 0
        return trustlib.fingerprint(card, bump)

    def _trust_entry(self, card: dict, option: dict) -> Dict[str, Any]:
        return trustlib.entry_for(self.learning.trust(card["id"], option["id"]), card, option)

    def _trust_check(self, card: dict, option: dict, meta: Dict[str, Any]) -> None:
        """Track eligibility separately from execution. A notice has no save receipt."""
        entry = self._trust_entry(card, option)
        fp = self._fingerprint(card)
        never = trustlib.never_auto_reason(card, option)
        meta["trust_state"] = trustlib.AUTO if trustlib.is_auto(entry, card, option, fp) else trustlib.ASK_FIRST
        if never:
            meta["trust_never"] = never
        elif entry["state"] == trustlib.AUTO and entry.get("fingerprint") != fp:
            meta["trust_blocked"] = "card_changed"
        if meta["trust_state"] == trustlib.AUTO and self.contract_v2:
            meta.update(trust_auto=True, trust_id=entry["id"], auto_run_allowed=True)

    def set_trust(self, routine_id: str, option_id: str, choice: Optional[str]) -> Dict[str, Any]:
        """The person's own setting per option: "always_ask", "do_it_yourself" or None (back to the ladder).
        "do_it_yourself" is refused (ok False + plain reason) for anything on the never-auto list."""
        card = self._card(routine_id)
        option = cardlib.option_by_id(card, option_id) if card else None
        if option is None or option.get("catch_all"):
            raise KeyError(f"unknown routine option {routine_id!r}/{option_id!r}")
        if choice not in (None,) + trustlib.CHOICES:
            raise ValueError(f"choice must be one of {', '.join(trustlib.CHOICES)} or None")
        entry = self._trust_entry(card, option)
        never = trustlib.never_auto_reason(card, option)
        if choice == "do_it_yourself" and never:
            return {"ok": False, "reason": trustlib.NEVER_TEXT[never],
                    "trust": trustlib.public(entry, card, option, self._fingerprint(card))}
        fp = self._fingerprint(card)
        if choice == "do_it_yourself":
            entry.update(state=trustlib.AUTO, choice=choice, fingerprint=fp, blocked_by=None)
        else:
            entry.update(state=trustlib.ASK_FIRST, choice=choice, streak=0, counted=[], blocked_by=None)
        self.learning.put_trust(card["id"], option["id"], entry)
        self._emit_event("trust_ladder", {"kind": "trust_setting", "decided_by": "user", "routine_id": card["id"],
                                          "option_id": option["id"], "state": entry["state"], "choice": choice},
                         {"choice": choice}, None, int(time.time() * 1000), 0.0,
                         [("never_auto_respected", 1.0 if (entry["state"] != trustlib.AUTO or never is None) else 0.0,
                           choice)], None)
        return {"ok": True, "trust": trustlib.public(entry, card, option, fp)}

    def _trust_outcome(self, kind: str, offer: Dict[str, Any], recent: Dict[str, Any], case_id: str,
                       answer: str) -> Optional[Dict[str, Any]]:
        """Accepts without edits climb the ladder; an undo, edit or decline drops it back."""
        card = self._card(offer.get("routine_id"))
        option = cardlib.option_by_id(card, offer.get("option_id") or "") if card else None
        if option is None or option.get("catch_all") or repeatlib.is_repeat_entry(offer):
            return None
        entry = self._trust_entry(card, option)
        before = dict(entry)
        fp = self._fingerprint(card)
        pid = str(offer.get("proposal_id") or "")
        auto_offer = bool((offer.get("detail") or {}).get("auto"))
        changed_by_note = bool(recent.get("note_state")) and recent.get("proposal_id") == pid
        accept = kind in ("accepted", "finished") or (kind == "answered" and answer.lower() in ("yes", option["id"],
                                                                                              option["label"].lower()))
        if accept and (offer.get("detail") or {}).get("model_only"):
            return None  # #101: a question from the model alone is the person's call, not a clean accept
        if accept and not changed_by_note:
            if auto_offer or pid in entry["counted"] or case_id in entry["learned_from"]:
                return None  # Pip's own run, or a retry of an offer / case already counted (distinct cases only)
            if entry.get("fingerprint") != fp:
                entry.update(streak=0, learned_from=[])  # the card changed since the last accept: fresh streak
            entry["streak"] = int(entry["streak"]) + 1
            entry["counted"] = (entry["counted"] + [pid])[-trustlib.MAX_COUNTED:]
            entry["learned_from"] = (entry["learned_from"] + [case_id])[-10:]
            entry["fingerprint"] = fp
            if entry["state"] != trustlib.AUTO and entry.get("choice") != "always_ask" \
                    and entry["streak"] >= cardlib.trust_after(card, option):
                never = trustlib.never_auto_reason(card, option)
                if never:
                    entry["blocked_by"] = never
                else:
                    bt = self.backtest({"routine_id": card["id"], "option_id": option["id"]})
                    entry["backtest"] = {k: bt[k] for k in ("cases", "agree", "disagree", "summary")}
                    if bt["passed"]:
                        entry.update(state=trustlib.AUTO, blocked_by=None, promoted_on=self._today().isoformat())
                    else:
                        entry["blocked_by"] = "past_cases"
        elif kind in ("edited", "undone", "waved_off", "answered", "stopped") or changed_by_note:
            if entry["streak"] == 0 and entry["state"] == trustlib.ASK_FIRST and not entry.get("choice"):
                return None
            entry.update(state=trustlib.ASK_FIRST, streak=0, learned_from=[], blocked_by=None,
                         dropped_by=kind if not changed_by_note else "edited")
            if entry.get("choice") == "do_it_yourself":
                entry["choice"] = None
        else:
            return None
        self.learning.put_trust(card["id"], option["id"], entry)
        pub = trustlib.public(entry, card, option, fp)
        if entry["state"] != before["state"]:
            self._log(str(recent.get("session_id") or offer.get("session_id") or ""), case_id, "learned",
                      f"{option['label']}: " + ("trusted for future runs" if entry["state"] == trustlib.AUTO
                                                else "asks first again"), routine_id=card["id"],
                      option_id=option["id"])
            self._emit_event("trust_ladder", {"kind": "trust_change", "decided_by": "rules", "routine_id": card["id"],
                                              "option_id": option["id"], "state": entry["state"],
                                              "streak": entry["streak"], "cause": kind},
                             {"outcome": kind}, pub, int(time.time() * 1000), 0.0,
                             [("never_auto_respected", 1.0 if (entry["state"] != trustlib.AUTO or
                                                               trustlib.never_auto_reason(card, option) is None)
                               else 0.0, kind)], str(offer.get("session_id") or ""))
        return pub

    # -------------------------------------------------------- past-case test
    def backtest(self, target: Any) -> Dict[str, Any]:
        """Replay a routine, one option, a learned rule or a card edit on the diary's past cases.

        target: a routine id | {"routine_id", "option_id"?} | {"learned_id"} | a card dict (an edit of a
        live card; compared with the live one) | {"card": after, "base": before}.
        -> {cases, agree, disagree, examples, passed, summary, needed_cases}."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        today = self._today()
        base = None
        focus = None
        extra_use: List[dict] = []
        extra_stop: List[dict] = []
        if isinstance(target, str) and self._card(target) is None and self.learning.get(target):
            target = {"learned_id": target}  # a bare learned item id, as list_learned() gives it
        if isinstance(target, str):
            card = self._card(target)
        elif isinstance(target, dict) and target.get("learned_id"):
            item = self.learning.get(str(target["learned_id"]))
            card = self._card(item["card_id"]) if item else None
            if item and card is not None:
                base = card
                if item["kind"] == "use":
                    extra_use.append(item)
                elif item["kind"] == "stop":
                    extra_stop.append(item)
                else:
                    focus = item["option_id"]  # note items change details only: check the option's cases
        elif isinstance(target, dict) and isinstance(target.get("card"), dict):
            card, base = target["card"], target.get("base")
        elif isinstance(target, dict) and "options" in target:
            card, base = target, self._card(target.get("id"))
        elif isinstance(target, dict):
            card = self._card(target.get("routine_id"))
            focus = target.get("option_id")
        else:
            card = None
        if card is None:
            raise KeyError(f"nothing to test: {target!r}")
        skip = {i["id"] for i in extra_use + extra_stop}  # the rule under test is not part of "before"
        use = [i for i in self.learning.active_for(card["id"], today, kind="use") if i["id"] not in skip]
        stop = [i for i in self.learning.active_for(card["id"], today, kind="stop") if i["id"] not in skip]
        rids: List[Optional[str]] = [card["id"]]
        typed_target = None
        if card.get("suggested") and card["suggested"].get("origin") != "shared":  # #101: shared = a normal card
            rids.append(None)
            sig = str(card["suggested"].get("signature") or "").split("|")
            typed_target = sig[1] if len(sig) > 1 else None
            if focus is None:
                focus = suggestlib.OPTION_ID
        cases = self.diary.cases(rids)
        res = backtestlib.replay(card, cases, focus_option=focus, base_card=base,
                                 use_items=use + [dict(i, status="active") for i in extra_use],
                                 stop_items=stop + [dict(i, status="active") for i in extra_stop],
                                 base_use=use, base_stop=stop, typed_target=typed_target)
        scores = [("past_cases_agree", res["agree"] / res["cases"], res["summary"])] if res["cases"] else []
        self._emit_event("past_case_test", {"kind": "backtest", "decided_by": "rules", "routine_id": card["id"],
                                            "focus_option": focus, "cases": res["cases"], "agree": res["agree"],
                                            "passed": res["passed"]},
                         {"target": target if isinstance(target, str) else {k: v for k, v in target.items()
                                                                           if k in ("routine_id", "option_id",
                                                                                    "learned_id", "id")}},
                         {k: res[k] for k in ("cases", "agree", "disagree", "passed")}, start_wall,
                         _now_ms() - start, scores, None)
        return res

    # ------------------------------------------------------------ screenshots
    def _screen_reader(self) -> Any:
        return self._vision_override if self._vision_override is not None else default_screen_reader(
            is_mock_mode(), self._llm_config)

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
        out = []
        for card in self.cards:  # a person's sentence edits of a repo card live in the overlay (#55)
            edited = self.learning.card_edit(card["id"])
            if edited is not None:
                try:
                    card = cardlib.validate_card(edited, card["id"])
                except cardlib.CardError:
                    pass
            out.append(card)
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
        key = self._decision_key(card, event, text)
        with self._inflight_lock:
            asked = self._inflight.get(key)
            if asked is None:
                self._inflight[key] = threading.Event()
        if asked is not None:  # read ahead and not answered yet: wait for that one call, never pay for two
            asked.wait(TASKS["option_choice"].timeout_s + 1)
        try:
            return self._ask_model_once(clf, card, event, options, context, key, meta)
        finally:
            if asked is None:
                with self._inflight_lock:
                    self._inflight.pop(key).set()

    def _ask_model_once(self, clf: OptionClassifier, card: dict, event: Dict[str, Any], options: List[dict],
                        context: dict, key: str, meta: Dict[str, Any]) -> Optional[Tuple[str, float]]:
        cached = self.diary.decision(key)
        if cached is not None:  # prepared earlier for this exact text, card and learned state
            meta.update(llm_used=True, decision_cache="hit", model_option=cached["option"],
                        model_probability=round(cached["prob"], 3))
            if cached.get("ahead") and not meta.get("prepare"):  # this notice is what that call was paid for
                meta["model_call"] = cached.pop("ahead")
                self.diary.remember_decision(key, {k: cached[k] for k in ("option", "prob")})  # traced once
            return cached["option"], cached["prob"]
        llm_client.take_last()
        asked_ms = int(time.time() * 1000)
        try:
            try:
                out = clf.classify(card["question"], options, context)
            finally:
                call = llm_client.take_last()
                if call:
                    meta["model_call"] = call
            option_id, prob = str(out[0]), float(out[1])
        except Exception as exc:  # timeout, HTTP error, refusal, bad shape ...
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason=type(exc).__name__)
            return None
        if option_id not in {o["id"] for o in options} or not 0.0 <= prob <= 1.0:
            meta.update(llm_used=False, llm_fallback=True, llm_fallback_reason="bad_model_output")
            return None
        meta.update(llm_used=True, model_option=option_id, model_probability=round(prob, 3), decision_cache="stored")
        ahead = {"ahead": {**call, "read_ahead": True, "started_ms": asked_ms}} if call and meta.get("prepare") else {}
        self.diary.remember_decision(key, {"option": option_id, "prob": prob, **ahead})
        if len(out) > 2 and isinstance(out[2], dict) and out[2]:
            top = sorted(out[2].items(), key=lambda kv: -float(kv[1]))[:4]
            meta["model_probabilities"] = {str(k): round(float(v), 3) for k, v in top}
        return option_id, prob

    def _fast_rule(self, card: dict, checks: List[OptionCheck], rule: Optional[OptionCheck], conflict: bool,
                   text: str, meta: Dict[str, Any]) -> bool:
        """Skip the model (#55, decided_by rules_fast) only when the rules are unambiguous: exactly one option's
        cue is on screen and it is the clear rule (code check passed), no never_if / unclear_if phrase of any option
        is on screen, nothing learned is involved, and the card does not ask for model agreement (auto_when_sure)."""
        if not (self.rules_fast and card.get("ask_model") and card.get("trust") != "auto_when_sure"):
            return False
        if rule is None or conflict or rule.learned_id or meta.get("learned_ids") or rule.option.get("always_ask"):
            return False
        cued = []
        for c in checks:
            cues = c.option.get("cues") or {}
            if cardlib.find_phrase((cues.get("never_if") or []) + (cues.get("unclear_if") or []), text):
                return False
            if (cues.get("any") and cardlib.find_phrase(cues["any"], text)) or (not cues.get("any") and c.rule_ok):
                cued.append(c)
        if len(cued) != 1 or cued[0] is not rule:
            return False
        if self._classifier() is None:
            return False  # offline there is no model to skip: plain "rules"
        meta["model_skipped"] = "rules_unambiguous"
        return True

    def _decision_key(self, card: dict, event: Dict[str, Any], text: str) -> str:
        """Prepared-decision cache key: session, case, text fingerprint, card version + content, overlay revision."""
        raw = "|".join([str(event.get("session_id") or ""), str(event.get("case_id") or ""),
                        hashlib.sha1(text.encode("utf-8")).hexdigest(), card["id"], str(self._effective_version(card)),
                        self._fingerprint(card), str(getattr(self.learning, "revision", 0)),
                        self._today().isoformat(), self._model_id()])
        return hashlib.sha1(raw.encode("utf-8")).hexdigest()

    def _model_id(self) -> str:
        """Which model answered: the configured model name (an injected one also by identity)."""
        clf = self._classifier()
        name = f"{type(clf).__name__}:{getattr(clf, 'model', '')}"
        if self._llm_override is None:
            return name
        token = getattr(self._llm_override, "_pip_cache_token", None)
        if token is None:  # an injected model: its answers are cached for it alone
            token = uuid.uuid4().hex
            try:
                setattr(self._llm_override, "_pip_cache_token", token)
            except Exception:
                token = str(id(self))
        return f"{name}:{token}"

    def prepare(self, event: Dict[str, Any]) -> Dict[str, Any]:
        """Hook for the API owner (#55): call as soon as the window changes, before the pause. Decides with the
        gate relaxed (no diary lines, no offer) and keeps the model's answer for this exact text; the next
        evaluate_notice for the same session + case + text + card + learned state reuses it instantly.
        Anything that changed (text, card edit, learned item, note) misses the cache and is decided again."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        ev = dict(event or {})
        if notelib.clean_note(ev.get("user_note")):
            return {"prepared": False, "reason": "notes are never prepared"}
        ev.update(user_typing=False, idle_ms=max(MIN_IDLE_MS, int(ev.get("idle_ms") or 0)), waved_off_cases=[])
        meta: Dict[str, Any] = {"llm_used": False, "decided_by": "rules", "prepare": True}
        try:
            p = self._decide(ev, self._today(), meta)
            out = {"prepared": True, "decision": p.get("decision"), "tier": meta.get("tier"),
                   "option_id": meta.get("option_id"), "decided_by": meta.get("decided_by"),
                   "decision_cache": meta.get("decision_cache")}
        except Exception as exc:
            out = {"prepared": False, "reason": type(exc).__name__}
        out["ms"] = round(_now_ms() - start, 2)
        self._emit_event("notice_prepare", {"kind": "prepare", **{k: v for k, v in out.items() if k != "prepared"},
                                            "prepared": out["prepared"], "routine_id": meta.get("routine_id")},
                         {"case_id": ev.get("case_id")}, out, start_wall, out["ms"], [], ev.get("session_id"))
        return out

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
            "proposal_id": f"prop-{uuid.uuid4().hex}",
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
        if (card.get("suggested") or {}).get("origin") == "shared":
            return "Shared routine · " + ("asks first" if card["status"] == "draft" else "your routine")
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
                followup = cardlib.followup_for(action, pay_date)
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
            # A desktop case title comes from the window. It is not a recipient name.
            if event.get("surface") == "desktop" or values["case_title"] == values["case_id"]:
                body = body.replace("Hi " + values["case_title"] + ",", "Hello,", 1)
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
        pill = make_pill(core, key)
        if meta.get("trust_auto") and note is None:
            # Only an executor receipt can report a save or provide an Undo token.
            summary = "Trusted routine · Review before saving · " + summary
            meta["learned_ids"] = [meta["trust_id"]] + [i for i in meta.get("learned_ids") or []
                                                         if i != meta["trust_id"]]
        elif meta.get("auto_run_allowed"):
            summary += " · Auto when sure, undo any time"
        meta["confidence_basis"] = basis
        p.update(
            decision="ask_mid_run" if opt.get("operator_must_confirm") else "offer",
            action_type=atype,
            pill_text=pill,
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
            elif e["kind"] in ("undone", "stopped") and e.get("action_type") in (atype, None):
                done = False  # #101: a stopped or failed run is not done; Pip may offer it again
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
                self._log(session, case_id, "waved_off", "waved off", routine_id=offer.get("routine_id"),
                               option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                               proposal_id=offer.get("proposal_id"), ts_ms=int(self._clock()))
                if offer and not repeatlib.is_repeat_entry(offer):
                    self._case_outcome(session, case_id, "waved_off", "", offer)
                    recent = self.diary.recent_offer(session, case_id) or {}
                    self._trust_outcome("waved_off", offer, dict(recent, session_id=session), case_id, "")
                    self._learn_decline(session, case_id, recent)
        except Exception:
            pass

    def _write_diary(self, event: Dict[str, Any], proposal: Dict[str, Any], meta: Dict[str, Any]) -> None:
        session, case_id = str(event.get("session_id") or ""), str(event.get("case_id") or "")
        try:
            routine, option = meta.get("routine_id"), meta.get("option_id")
            if meta.get("note_result"):
                self._log(session, case_id, "note", meta["note_result"],
                               routine_id=routine, option_id=option)
            else:
                screen = f" (screen: {meta['screen_read']})" if meta.get("screen_read") else ""
                self._log(session, case_id, "noticed",
                               f"{event.get('workflow_hint') or 'unknown'} on {event.get('surface') or 'browser'}"
                               + screen)
                if proposal.get("reason_silent") not in GATE_REASONS:  # past cases for the past-case test (#55)
                    offered = None if (proposal.get("decision") == "stay_silent"
                                       or meta.get("kind") == "repeat_offer") else option
                    self.diary.record_case(session, case_id, text=str(event.get("visible_text") or ""),
                                           day=self._today().isoformat(), ts_ms=int(self._clock()),
                                           routine_id=routine, app=str(event.get("app") or ""),
                                           offered_option=offered)
            if proposal.get("decision") == "stay_silent":
                # A new screen supersedes its previous offer. A rejected reply cannot cancel a newer one.
                if not event.get("user_note"):
                    self.diary.update_offer(session, case_id, inactive=True)
                held = str(proposal.get("reason_silent"))
                if held == "quiet_budget" and meta.get("held_kind"):
                    held += f" ({meta['held_kind']})"
                self._log(session, case_id, "held_back", held, routine_id=routine, option_id=option)
                return
            pid = str(proposal.get("proposal_id") or "")
            if meta.get("kind") == "repeat_offer":
                self._log(session, case_id, "offered", proposal.get("pill_text"), routine_id=routine,
                               option_id=repeatlib.REPEAT_PREFIX + str(option), action_type=proposal.get("action_type"),
                               proposal_id=pid, detail={"popup": True, "kind": "repeat_offer"},
                               ts_ms=int(self._clock()))
                self.diary.remember_offer(session, repeatlib.REPEAT_PREFIX + pid, {
                    "proposal_id": pid, "case_id": case_id, "targets": meta.get("repeat_targets") or []})
                return
            self._log(session, case_id, "offered", proposal.get("pill_text") or proposal.get("what"),
                      routine_id=routine, option_id=option, action_type=proposal.get("action_type"),
                      proposal_id=pid, ts_ms=int(self._clock()),
                      detail={"popup": not meta.get("note_result"), "kind": meta.get("kind"),
                              **({"model_only": True} if meta.get("model_rescue") else {})})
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
                       proposal_id: Optional[str] = None, run_ms: Optional[int] = None) -> Dict[str, Any]:
        """Hook for the API/executor: what the person did with the latest offer for this case.

        kind: accepted | edited | answered | finished | undone | waved_off.
        answered: detail = the chosen option id or label, 'yes' (the offered option) or 'no'.
        proposal_id is optional (the executor may use its own ids); session + case find the offer.
        Answers and declines are lessons (see learning.py); the result says what was learned.
        run_ms (optional, with finished): the executor's measured run time (ExecutionReceipt.elapsed_ms),
        used by stats() for minutes saved. Accepts and undos move the option's trust ladder (`trust`).
        """
        if kind in ("failed", "stopped"):  # #101: not in the contract's OutcomeEvent enum; handled here
            return self.record_stop(session_id, case_id, proposal_id, detail or kind)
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
        extra = {"run_ms": int(run_ms)} if isinstance(run_ms, (int, float)) and run_ms >= 0 else None
        added = self._log(session_id, case_id, kind, text, routine_id=offer.get("routine_id"),
                          option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                          proposal_id=offer.get("proposal_id"), ts_ms=int(self._clock()), detail=extra)
        result: Dict[str, Any] = {"recorded": True, "kind": kind}
        if not added:
            return result
        answer = str(detail or "").strip()
        if not repeatlib.is_repeat_entry(offer):
            self._case_outcome(session_id, case_id, kind, answer, offer)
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
        try:
            moved = self._trust_outcome(kind, offer, dict(recent, session_id=session_id), case_id, answer)
        except Exception:
            moved = None
        if moved is not None:
            result["trust"] = moved
        if kind == "waved_off" or (kind == "answered" and answer.lower() == "no"):
            result["learning"] = self._learn_decline(session_id, case_id, recent)
        elif kind == "answered" and answer:
            result["learning"] = self._learn(session_id, case_id, recent,
                                             recent.get("option_id") if answer.lower() == "yes" else answer)
        if isinstance(result.get("learning"), dict):
            result["learning"] = public_item(result["learning"])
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

    def _case_outcome(self, session_id: str, case_id: str, kind: str, answer: str, offer: Dict[str, Any]) -> None:
        """What the person actually did, kept with the past case (for the past-case test)."""
        try:
            chosen = None
            if kind == "answered":
                card = self._card(offer.get("routine_id"))
                low = answer.lower()
                if low in ("no", "nope"):
                    chosen = "no"
                elif low == "yes":
                    chosen = offer.get("option_id")
                elif card is not None:
                    o = next((o for o in card["options"] if answer in (o["id"], o["label"])), None)
                    chosen = o["id"] if o else None
                if chosen is None:
                    return
            elif kind == "finished":
                cur = self.diary.case_row(session_id, case_id)
                if cur and cur.get("outcome") == "edited":
                    return  # finished after an edit stays an edit
            self.diary.case_outcome(session_id, case_id, kind, chosen)
        except Exception:
            pass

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
            self._log(session_id, case_id, "learned", f"refused: {option['label']} fails its code check",
                           routine_id=card["id"], option_id=option["id"])
            return {"status": "refused", "reason": "code_check_failed"}
        before = (self.learning._find(card["id"], option["id"], "use") or {}).get("status")
        item = self._note_learning(session_id, case_id, card, option,
                                   lambda: self.learning.observe(card["id"], option, text, case_id))
        if item and item["status"] == "active" and before != "active":
            # A rule that turned on by itself (it makes Pip quieter): replay it on past cases first (#55).
            bt = self.backtest({"learned_id": item["id"]})
            if backtestlib.blocks(bt):
                item = self.learning.hold(item["id"], f'{option["label"]} for replies like these? '
                                          f'It would be wrong on {bt["disagree"]} of {bt["cases"]} past cases.',
                                          {k: bt[k] for k in ("cases", "agree", "disagree", "summary")}) or item
                self._log(session_id, case_id, "learned", f"held: {item['name']} ({bt['summary']})",
                          routine_id=card["id"], option_id=option["id"])
        return item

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
            self._log(session_id, case_id, "learned", f"{note} ({item['name']})", routine_id=card["id"],
                           option_id=option["id"])
        return item

    def pending_learning(self, session_id: Optional[str] = None) -> List[Dict[str, Any]]:
        """Items waiting for the person, each with `question` and `choices` ["Yes", "Just today"].
        With `session_id` (a proactive question in the UI): [] while the pop-up budget is used up;
        the hold is written to the diary (History). Without it: all items (e.g. a settings page)."""
        items = [public_item(i) for i in self.learning.pending()]
        if session_id is None or not items:
            return items
        if self.budget_left(str(session_id)) > 0:
            return items
        try:
            self._log(str(session_id), "", "held_back", f"quiet_budget (learning question x{len(items)})")
        except Exception:
            pass
        return []

    def confirm_learning(self, item_id: str, choice: str = "Yes") -> Optional[Dict[str, Any]]:
        """Answer a pending item: "Yes" (until undone) or "Just today" (ends with the scenario day)."""
        item = self.learning.confirm(item_id, choice, self._today())
        return public_item(item) if isinstance(item, dict) else item

    def undo_learning(self, item_id: str) -> bool:
        """Undo a learned item; a trust id ("trust:<routine>:<option>") drops the option back to asking first."""
        ids = trustlib.parse_id(item_id)
        if ids:
            card = self._card(ids[0])
            option = cardlib.option_by_id(card, ids[1]) if card else None
            if option is None:
                return False
            entry = self._trust_entry(card, option)
            if entry["state"] == trustlib.ASK_FIRST and not entry.get("choice") and not entry["streak"]:
                return False
            entry.update(state=trustlib.ASK_FIRST, streak=0, choice=None, learned_from=[], blocked_by=None,
                         dropped_by="undo_learning")
            self.learning.put_trust(card["id"], option["id"], entry)
            return True
        return self.learning.undo(item_id)

    def trust_states(self, routine_id: Optional[str] = None) -> List[Dict[str, Any]]:
        """Trust ladder per option of every live routine (or one): state, streak, needed, choice, never_auto."""
        out = []
        for card in self._live_cards():
            if routine_id is not None and card["id"] != routine_id:
                continue
            fp = self._fingerprint(card)
            for o in card["options"]:
                if not o.get("catch_all") and o["action"]["type"] != "none":
                    out.append(trustlib.public(self._trust_entry(card, o), card, o, fp))
        return out

    def list_learned(self) -> List[Dict[str, Any]]:
        """For a UI note like 'Learned: Already paid -> stay quiet · Undo'. Also lists options the person
        trusts (trust ladder: does it on its own, or their own 'always ask' choice); undo with the same id."""
        trusted = [t for t in self.trust_states() if t["status"] == "active"]
        return [public_item(i) for i in self.learning.list()] + trusted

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

    def chat_client(self, cls: Any) -> Any:
        """A typed model client for the chosen mode, or None: rules only (see backend/llm/assist.py)."""
        return _chat_client(cls, is_mock_mode(), self._llm_config)

    def _note_interpreter(self) -> Any:
        return self._note_override if self._note_override is not None else default_note_interpreter(
            is_mock_mode(), self._llm_config)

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
            old.update(proposal_id=f"prop-{uuid.uuid4().hex}", why=_one_line(res.question))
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
        self._log(session, case_id, "step", f"{kind} {target}".strip(), detail=detail)
        if kind in ("type", "save"):
            self.diary.case_step(session, case_id, kind, target, value, detail["app"])
        out: Dict[str, Any] = {"recorded": True}
        if self._teaching(session) is not None:
            return out  # while teaching, the shown steps become one routine at stop_teaching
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
        return self._namer_override if self._namer_override is not None else default_namer(is_mock_mode(), self._llm_config)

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
                self._log(session, p.cases[-1], "learned", f"suggested routine: {name}", routine_id=draft["id"],
                               option_id=suggestlib.OPTION_ID)
                res = {"status": "created", "routine_id": draft["id"], "name": name, "cases": p.cases}
            found.append(res)
            self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": decided_by,
                                                  "status": res["status"], "cases": len(p.cases)},
                             {"shape": p.shape}, {"status": res["status"]}, start_wall, _now_ms() - start,
                             [("suggested_card_valid", 1.0, res["status"])], session)
        return found

    # ----------------------------------------------------- teach by showing
    def _teaching(self, session: str) -> Optional[Dict[str, Any]]:
        marks = [e for e in self.diary.entries(str(session or "")) if e["kind"] == "teach"]
        return marks[-1] if marks and marks[-1]["text"].startswith("start") else None

    def start_teaching(self, session_id: str, name: Optional[str] = None) -> Dict[str, Any]:
        """Hook for the UI: "watch me do this once". Steps and notices until stop_teaching become one draft
        routine right away (no second run needed). While teaching, watched steps make no suggestions."""
        session = str(session_id or "")
        if self._teaching(session) is None:
            self._log(session, "", "teach", "start", detail={"name": _one_line(name, 60)} if name else None)
        return {"teaching": True}

    def stop_teaching(self, session_id: str) -> Dict[str, Any]:
        """-> {"status": "created" | "merged" | "exists" | "question" | "not_teaching", ...}. Same merge-first
        rule, plain name, validation and ask-first state as a watched habit. Unclear -> a question, never a guess."""
        session = str(session_id or "")
        start_mark = self._teaching(session)
        if start_mark is None:
            return {"status": "not_teaching"}
        start, start_wall = _now_ms(), int(time.time() * 1000)
        self._log(session, "", "teach", "stop")
        name = ((start_mark.get("detail") or {}).get("name") or "").strip() or None
        after = [e for e in self.diary.entries(session) if e["id"] > start_mark["id"]]
        last_case = ""
        steps = []
        for e in after:
            if e["kind"] == "noticed" and e["case_id"]:
                last_case = e["case_id"]
            if e["kind"] == "step":
                steps.append(dict(e, case_id=e["case_id"] or last_case or "taught-1"))
        screens = {}
        for cid in {s["case_id"] for s in steps}:
            info = self.diary.screen(session, cid)
            if info:
                screens[cid] = info
        today = self._today()
        p = suggestlib.taught_pattern(steps, screens, today)
        if p is None:
            saved = suggestlib.saved_runs(steps)
            q = ("I did not see a saved change. Show me once more and save at the end?" if not saved else
                 "I saw the change but cannot tell from the screen where the value comes from. "
                 "Show me once more with the reply open?")
            res: Dict[str, Any] = {"status": "question", "question": q, "steps": len(steps)}
            self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": "rules", "status": "question",
                                                 "origin": "taught", "steps": len(steps)}, {"session": session},
                             res, start_wall, _now_ms() - start, [("taught_routine_valid", 1.0, "question")], session)
            return res
        return self._make_routine(session, p, name=name, origin="taught", start=start, start_wall=start_wall)

    def _make_routine(self, session: str, p: suggestlib.Pattern, *, name: Optional[str], origin: str, start: float,
                      start_wall: int) -> Dict[str, Any]:
        today = self._today()
        if any((r.get("suggested") or {}).get("signature") == p.signature for r in self.learning.routines()):
            rid = next(r["id"] for r in self.learning.routines() if r["suggested"].get("signature") == p.signature)
            return {"status": "exists", "routine_id": rid}
        live = [c for c in self._live_cards(today) if c["status"] == "active"]
        card = suggestlib.covering_card(live, p)
        option = suggestlib.same_shape_option(card, p) if card else None
        if card is not None and option is not None:
            cid = p.cases[-1]
            item = self._note_learning(session, cid, card, option, lambda: self.learning.observe(
                card["id"], option, p.texts[cid], cid))
            res = {"status": "merged", "routine_id": card["id"], "option_id": option["id"],
                   "learned_id": (item or {}).get("id"), "cases": p.cases}
            decided_by = "rules"
        else:
            if name:
                name, decided_by = suggestlib.sanitise_name(name, suggestlib.template_name(p, [])), "user"
            else:
                name, decided_by = suggestlib.name_for(p, self._namer())
            try:
                draft = suggestlib.draft_card(p, name, today, self.activate_after)
                draft["suggested"]["origin"] = origin
                draft = cardlib.validate_card(draft, draft["id"])
            except cardlib.CardError as exc:
                res = {"status": "question", "question": "I could not turn that into a routine. Show me once more?",
                       "error": str(exc)[:200]}
                self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": decided_by,
                                                     "status": "invalid", "origin": origin}, {"signature": p.signature},
                                 res, start_wall, _now_ms() - start, [("suggested_card_valid", 0.0, "invalid")], session)
                return res
            self.learning.put_routine(draft)
            self._log(session, p.cases[-1], "learned", f"{origin} routine: {name}", routine_id=draft["id"],
                      option_id=suggestlib.OPTION_ID)
            res = {"status": "created", "routine_id": draft["id"], "name": name, "cases": p.cases}
        self._emit_event("routine_suggest", {"kind": "save_routine", "decided_by": decided_by, "origin": origin, **{
            k: v for k, v in res.items() if k != "cases"}, "cases": len(p.cases)}, {"signature": p.signature},
            res, start_wall, _now_ms() - start, [("suggested_card_valid", 1.0, res["status"])], session)
        return res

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
                bt = self.backtest(card)  # #55: only when it agrees with what the person did on past cases
                meta["backtest"] = {k: bt[k] for k in ("cases", "agree", "disagree", "summary")}
                if bt["passed"]:
                    card.update(status="active", confirmed_by_user=True)
                    meta["activated_on"] = self._today().isoformat()
                    meta.pop("blocked_by", None)
                else:
                    meta["blocked_by"] = "past_cases"
        try:
            self.learning.put_routine(cardlib.validate_card(card, routine_id))
        except cardlib.CardError:
            return None
        out = {"id": routine_id, "status": card["status"], "accepts": meta.get("accepts", 0)}
        if meta.get("blocked_by") and card["status"] == "draft":
            out.update(blocked_by=meta["blocked_by"], backtest=meta.get("backtest"))
        return out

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
                                                              "expired_on", "app", "origin")
                                     if meta.get(k) is not None}
            out.append(item)
        return out

    def get_routine(self, routine_id: str) -> Optional[Dict[str, Any]]:
        """The live card (with a person's edits) plus `trust_state` per option (read-only, not part of the card)."""
        card = next((json.loads(json.dumps(c)) for c in self._live_cards() if c["id"] == routine_id), None)
        if card is not None:
            card["trust_state"] = {t["option_id"]: t for t in self.trust_states(routine_id)}
        return card

    def update_routine(self, routine_id: str, patch: Dict[str, Any]) -> Dict[str, Any]:
        """Rename / edit a suggested routine. Full card validation; raises CardError (or KeyError for
        an unknown or repo card: repo cards change only through a PR). Setting status 'active' is the
        person's confirmation. The id cannot change; the version goes up by one."""
        card = self.learning.get_routine(routine_id)
        if card is None:
            raise KeyError(f"{routine_id!r} is not an editable routine (repo cards change through a PR)")
        patch = dict(patch or {})
        for key in ("id", "schema_version", "suggested", "trust_state"):
            patch.pop(key, None)
        card.update(patch)
        if card.get("status") == "active":
            card["confirmed_by_user"] = True
        card["version"] = int(card.get("version") or 1) + 1
        card = cardlib.validate_card(card, routine_id)
        return self.learning.put_routine(card)

    def delete_routine(self, routine_id: str) -> bool:
        return self.learning.remove_routine(routine_id)

    # ------------------------------------------------ plain sentences + edits
    def _repo_card(self, routine_id: str) -> Optional[dict]:
        return next((c for c in self.cards if c["id"] == routine_id), None)

    def describe_routine(self, routine_id: str) -> Dict[str, Any]:
        """Hook for the UI owner: the routine in plain sentences, built by code from the card (no model).
        -> {title, status, options: [{option, sentence, trust, trust_undo_id, progress, also?}], limits,
        learned: [{sentence, status, undo_id}], sentences}. Text has no ids and no percent."""
        card = self._card(routine_id)
        if card is None:
            raise KeyError(f"unknown routine {routine_id!r}")
        learned = [i for i in self.learning.list() if i.get("card_id") == card["id"]]
        return plainlib.describe(card, self.trust_states(card["id"]), learned, base=self._repo_card(card["id"]))

    def _edit_interpreter(self) -> Any:
        return self._edit_override if self._edit_override is not None else default_edit_interpreter(
            is_mock_mode(), self._llm_config)

    def _previews(self) -> Dict[str, Any]:
        store = getattr(self.learning, "_edit_previews", None)
        if store is None:
            store = self.learning._edit_previews = {}  # process memory, shared like the overlay
        return store

    def preview_edit(self, routine_id: str, text: str) -> Dict[str, Any]:
        """Hook for the UI owner: the person's sentence -> {patch, before_sentences, after_sentences, backtest,
        needs_confirmation, preview_token} or, when unclear, {question, needs_confirmation: False}.
        Nothing is saved until apply_edit(routine_id, preview_token)."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        card = self._card(routine_id)
        if card is None:
            raise KeyError(f"unknown routine {routine_id!r}")
        sentence = notelib.clean_note(text)
        learned = [i for i in self.learning.list() if i.get("card_id") == card["id"]]
        before = self.describe_routine(card["id"])
        ops, question = editlib.parse(card, sentence, learned)
        decided_by = "rules"
        if not ops and question is None:
            interp = self._edit_interpreter()
            if interp is not None:
                try:
                    allowed = {"ops": list(editlib.OPS) + ["add_never_phrase"],
                               "options": {o["id"]: o["label"] for o in card["options"] if not o.get("catch_all")}}
                    ops = editlib.from_model(interp.interpret(sentence, allowed, {"title": card["title"],
                                                                                   "options": allowed["options"]}),
                                             card, learned)
                    decided_by = "model" if ops else "rules"
                except Exception:
                    ops = []
        after_card, side, problem = editlib.apply(card, ops, learned) if ops else (None, [], question or editlib.QUESTION)
        out: Dict[str, Any] = {"routine_id": card["id"], "patch": [], "before_sentences": before["sentences"],
                               "after_sentences": before["sentences"], "backtest": None, "needs_confirmation": False,
                               "decided_by": decided_by}
        if problem:
            out["question"] = problem
        else:
            trust_after = self.trust_states(card["id"])
            for op in side:
                if op["op"] == "set_trust":
                    for t in trust_after:
                        if t["option_id"] == op["option"]:
                            t.update(state="auto" if op["choice"] == "do_it_yourself" else "ask_first",
                                     choice=op["choice"])
            gone = {i for op in side if op["op"] == "forget_learned" for i in op["items"]}
            desc = plainlib.describe(after_card, trust_after, [i for i in learned if i["id"] not in gone],
                                     base=card if after_card != card else self._repo_card(card["id"]))
            bt = self.backtest({"card": after_card, "base": card}) if after_card != card else None
            token = f"edit-{uuid.uuid4().hex[:10]}"
            self._previews()[token] = {"routine_id": card["id"], "card": after_card, "side": side,
                                       "base": json.dumps(card, sort_keys=True), "ts": time.time()}
            out.update(patch=ops, after_sentences=desc["sentences"], backtest=bt, needs_confirmation=True,
                       preview_token=token)
            if bt and bt["disagree"]:
                out["warning"] = (f"This would have been wrong on {bt['disagree']} of {bt['cases']} past "
                                  f"case{'s' if bt['cases'] != 1 else ''}.")
        gate_ok = not problem and (not (card.get("limits") or {}).get("confirm_before_sending")
                                   or (after_card.get("limits") or {}).get("confirm_before_sending"))
        self._emit_event("routine_edit", {"kind": "preview_edit", "decided_by": decided_by, "routine_id": card["id"],
                                          "ops": [o.get("op") for o in ops], "question": bool(problem)},
                         {"routine_id": card["id"]}, {"ops": [o.get("op") for o in ops], "question": bool(problem)},
                         start_wall, _now_ms() - start,
                         [("edit_send_gate_kept", 1.0 if (problem or gate_ok) else 0.0, None)], None)
        return out

    def apply_edit(self, routine_id: str, preview_token: str) -> Dict[str, Any]:
        """Save a previewed edit after the person said yes. Repo cards get an overlay copy (the repo file never
        changes; revert_edits(id) goes back); suggested routines change in place. Version + 1."""
        pv = self._previews().pop(str(preview_token or ""), None)
        card = self._card(routine_id)
        if pv is None or card is None or pv["routine_id"] != routine_id:
            return {"applied": False, "reason": "That preview is gone. Please say the change again."}
        if json.dumps(card, sort_keys=True) != pv["base"]:
            return {"applied": False, "reason": "The routine changed since the preview. Please say the change again."}
        after = dict(pv["card"])
        if after != card:
            after["version"] = int(card["version"]) + 1
            after = cardlib.validate_card(after, routine_id)
            if self._repo_card(routine_id) is not None:
                self.learning.put_card_edit(after)
            else:
                self.learning.put_routine(after)
        for op in pv["side"]:
            if op["op"] == "set_trust":
                self.set_trust(routine_id, op["option"], op["choice"])
            elif op["op"] == "forget_learned":
                for i in op["items"]:
                    self.undo_learning(i)
        self._emit_event("routine_edit", {"kind": "apply_edit", "decided_by": "user", "routine_id": routine_id,
                                          "version": int(after.get("version") or card["version"])},
                         {"routine_id": routine_id}, {"applied": True}, int(time.time() * 1000), 0.0,
                         [("edit_send_gate_kept", 1.0 if (not (card.get("limits") or {}).get("confirm_before_sending")
                                                          or (after.get("limits") or {}).get("confirm_before_sending"))
                           else 0.0, None)], None)
        return {"applied": True, "routine": self.describe_routine(routine_id)}

    # ------------------------------------------------------ stats + day lines
    def _manual_seconds(self, routine_id: Optional[str], option_id: Optional[str]) -> Tuple[Optional[float], str]:
        card = self._card(routine_id)
        option = cardlib.option_by_id(card, option_id or "") if card else None
        if option is not None and isinstance(option.get("manual_seconds"), (int, float)):
            return float(option["manual_seconds"]), "card_option"
        if card is not None and isinstance(card.get("manual_seconds"), (int, float)):
            return float(card["manual_seconds"]), "card"
        runs = (option or {}).get("learned_from") or []
        try:
            rollouts = {r.get("rollout_id"): r for r in (self.store.get_playbook(routine_id) or {}).get("rollouts") or []}
        except Exception:
            rollouts = {}
        spans = []
        for rid in runs:
            ev = (rollouts.get(rid) or {}).get("events") or []
            if len(ev) >= 2:
                spans.append((int(ev[-1]["t_ms"]) - int(ev[0]["t_ms"])) / 1000.0)
        if spans:
            return sum(spans) / len(spans), "recorded_run"
        return None, "none"

    def stats(self, session_id: Optional[str] = None, period: str = "today") -> Dict[str, Any]:
        """Hook for the UI owner: counts from the diary only (zero is a valid answer); `period` uses the
        scenario day (PIP_TODAY). -> tasks_done, done_without_asking, asked, held_back {reason: n}, undone,
        undo_rate (ratio), minutes_saved + minutes_saved_method, top_routines, day_streak, ..."""
        today = self._today()
        since, until = statslib.period_days(period, today)
        sid = str(session_id) if session_id is not None else None
        entries = self.diary.all_entries(sid, since, until)
        all_entries = self.diary.all_entries(sid) if period != "all" else entries
        out = statslib.compute(entries, all_entries, today, self._manual_seconds,
                               lambda r: (self._card(r) or {}).get("title") or str(r or ""))
        out.update(period=period, session_id=sid, today=today.isoformat())
        return out

    def _dry_decide(self, event: Dict[str, Any]) -> Tuple[Dict[str, Any], Dict[str, Any]]:
        ev = dict(event or {})
        ev.update(user_typing=False, idle_ms=max(MIN_IDLE_MS, int(ev.get("idle_ms") or 0)), waved_off_cases=[])
        ev.pop("user_note", None)
        ev.setdefault("surface", "browser" if ev.get("workflow_hint") in ("invoice-follow-up", "purchase-routing")
                      else "desktop")
        ev.setdefault("workflow_hint", "unknown")
        meta: Dict[str, Any] = {"llm_used": False, "decided_by": "rules"}
        try:
            return self._decide(ev, self._today(), meta), meta
        except Exception:
            return self._silent(ev, "internal_error"), meta

    def morning_line(self, open_cases: List[Dict[str, Any]], session_id: Optional[str] = None) -> Optional[str]:
        """Hook for the UI owner: one plain line about what is waiting, from real decisions on each open case
        (NoticeEvent-like dicts with case_id + visible_text). None when nothing is waiting.
        e.g. "4 customer replies are waiting. I can set the follow-up for 3 of them. 1 is unclear, so that one is yours.
        """
        plan = self.morning_plan(open_cases, session_id)
        return plan["line"] if plan["waiting"] else None

    def morning_plan(self, open_cases: List[Dict[str, Any]], session_id: Optional[str] = None) -> Dict[str, Any]:
        start, start_wall = _now_ms(), int(time.time() * 1000)
        groups: Dict[Optional[str], Dict[str, Any]] = {}
        unseen = 0
        for c in open_cases or []:
            if not isinstance(c, dict) or not str(c.get("case_id") or "").strip():
                continue
            if not str(c.get("visible_text") or "").strip():
                unseen += 1  # never seen: say nothing about it beyond "waiting"
                continue
            ev = dict(c, session_id=str(session_id or c.get("session_id") or "morning"))
            p, meta = self._dry_decide(ev)
            rid = meta.get("routine_id")
            card = self._card(rid) if rid else None
            g = groups.setdefault(rid, {"card": card, "n": 0, "can": Counter(), "ask": 0, "unclear": 0, "nothing": 0})
            g["n"] += 1
            reason = p.get("reason_silent")
            opt = cardlib.option_by_id(card, meta.get("option_id") or "") if card else None
            if p.get("decision") != "stay_silent" and meta.get("tier") == "sure" and opt is not None:
                g["can"][plainlib.does_phrase(opt)] += 1
            elif p.get("decision") != "stay_silent":
                g["ask"] += 1
            elif reason in ("already_done", "learned_stop", "declined_before") or (
                    opt is not None and not opt.get("catch_all") and opt["action"]["type"] == "none"
                    and reason == cardlib.silent_reason_for(opt)):
                g["nothing"] += 1
            else:
                g["unclear"] += 1
        lines = [self._morning_group(g, other=len(groups) > 1) for g in groups.values()]
        if unseen:
            more = "more " if lines else ""
            lines.append(f"1 {more}item is waiting. Open it and I will look." if unseen == 1 else
                         f"{unseen} {more}items are waiting. Open one and I will look.")
        counts = [{"routine_id": rid, "name": (g["card"] or {}).get("title"), "waiting": g["n"],
                   "can": sum(g["can"].values()), "ask": g["ask"], "unclear": g["unclear"], "nothing": g["nothing"]}
                  for rid, g in groups.items()]
        waiting = sum(g["n"] for g in groups.values()) + unseen
        out = {"line": " ".join(lines) if lines else None, "waiting": waiting, "unseen": unseen, "groups": counts}
        self._emit_event("day_line", {"kind": "morning_line", "decided_by": "rules", "waiting": waiting,
                                      "groups": len(counts)}, {"open_cases": waiting}, {"groups": counts}, start_wall,
                         _now_ms() - start, [("day_line_from_counts", 1.0, None)], session_id)
        return out

    @staticmethod
    def _morning_group(g: Dict[str, Any], other: bool = False) -> str:
        n, card = g["n"], g["card"]
        if card is None:  # seen, but no routine fits
            o = "other " if other else ""
            return (f"1 {o}item is waiting. I have no routine for it, so it is yours." if n == 1 else
                    f"{n} {o}items are waiting. I have no routine for them, so they are yours.")
        w = plainlib.words(card)
        parts = [f"{n} {w['item'] if n == 1 else w['items']} {'is' if n == 1 else 'are'} waiting."]
        can = sum(g["can"].values())
        if can:
            if len(g["can"]) == 1:
                does = next(iter(g["can"]))
                whom = "it" if n == 1 else (f"all {n}" if can == n else f"{can} of them")
                parts.append(f"I can {does} for {whom}.")
            else:
                parts.append("I can " + plainlib.join_and([f"{d} for {k}" for d, k in g["can"].items()]) + ".")
        if g["ask"]:
            parts.append("I will ask you about it first." if n == 1 else f"For {g['ask']} I will ask you first.")
        if g["unclear"]:
            u = g["unclear"]
            parts.append("It is unclear, so it is yours." if n == 1 else
                         ("1 is unclear, so that one is yours." if u == 1 else f"{u} are unclear, so those are yours."))
        if g["nothing"]:
            m = g["nothing"]
            parts.append("It needs nothing from you." if n == 1 else
                         f"{m} need{'s' if m == 1 else ''} nothing from you.")
        return " ".join(parts)

    def day_summary(self, session_id: Optional[str] = None) -> Optional[str]:
        """Hook for the UI owner: e.g. "Today I set 12 follow-ups for you, 9 of them without asking. You undid 1.";
        from today's diary counts only; None when nothing was done today."""
        s = self.stats(session_id, "today")
        if not s["tasks_done"]:
            return None
        per_type: Dict[str, int] = {}
        routes = []
        for row in s["done_by_routine_action"]:
            if row["action_type"] in ("schedule_followup", "draft_reminder"):
                per_type[row["action_type"]] = per_type.get(row["action_type"], 0) + row["done"]
            elif row["done"]:
                routes.append(plainlib.done_phrase(row["action_type"], row["done"], self._card(row["routine_id"])))
        parts = [plainlib.done_phrase(t, n, None) for t, n in per_type.items() if n] + routes
        line = "Today I " + plainlib.join_and(parts) + " for you"
        auto = s["done_without_asking"]
        if auto:
            line += ", all without asking" if auto == s["tasks_done"] and auto > 1 else (
                f", {auto} of {'it' if s['tasks_done'] == 1 else 'them'} without asking" if s["tasks_done"] > 1
                else " without asking")
        line += "."
        if s["undone"]:
            line += f" You undid {s['undone']}."
        return line

    def revert_edits(self, routine_id: str) -> bool:
        """Drop the person's sentence edits of a repo card (back to the file in the repo)."""
        return self.learning.remove_card_edit(routine_id)

    # ------------------------------------------------- mistake-catcher (#101)
    def _mistake_pointer(self) -> Any:
        return self._pointer_override if self._pointer_override is not None else default_mistake_pointer(
            is_mock_mode(), self._llm_config)

    def _card_for_case(self, event: Dict[str, Any], today: date) -> Optional[dict]:
        """The routine of this case: an explicit routine id, the case's last offer, else the screen (where)."""
        rid = str(event.get("routine_id") or event.get("routine_hint") or "").strip()
        if rid and self._card(rid) is not None:
            return self._card(rid)
        recent = self.diary.recent_offer(str(event.get("session_id") or ""), str(event.get("case_id") or "")) or {}
        if recent.get("routine_id") and self._card(recent["routine_id"]) is not None:
            return self._card(recent["routine_id"])
        try:  # the routine Pip judged this case with last (also when it stayed quiet)
            last = next((e["routine_id"] for e in reversed(self.diary.entries(str(event.get("session_id") or ""),
                                                                              str(event.get("case_id") or "")))
                         if e.get("routine_id")), None)
        except Exception:
            last = None
        if last and self._card(last) is not None:
            return self._card(last)
        ev = dict(event, surface=str(event.get("surface") or "browser"),
                  workflow_hint=str(event.get("workflow_hint") or "unknown"))
        card = self._match_card(ev, {}, today)
        if card is None and ev["workflow_hint"] == "unknown" and ev["surface"] != "desktop":
            card = self._match_card(dict(ev, surface="desktop"), {}, today)
        return card

    def _warned_kinds(self, session: str, case_id: str) -> set:
        try:
            entries = self.diary.entries(session, case_id)
        except Exception:
            return set()
        return {(e.get("detail") or {}).get("check_kind") for e in entries if e["kind"] in ("warned", "dismissed")}

    def check_before(self, event: Dict[str, Any]) -> Optional[Dict[str, Any]]:
        """Hook for the API owner (#101): call right before the person saves or sends something for a case.

        event: session_id, case_id, case_title?, app?, window_title?, surface?, workflow_hint? / routine_id?,
        action ("save" | "send"), action_type? (schedule_followup | draft_reminder | route_purchase | ...),
        values? ({field_id: value}, e.g. {"followup-date": "2026-12-15", "amount": "€310"}), draft_text?,
        recipient?, target_case_id?, open_cases? ([{case_id, case_title}]), visible_text (the case on screen).

        -> None (nothing wrong: the normal case) or ONE warning {kind, message, evidence_quote, suggestion,
        severity}. Never blocks. At most once per case and kind per session; a dismissed kind is not repeated.
        Before a send it always shows (that is the moment it matters) and costs no pop-up; before a save it
        respects the quiet budget (held -> None, written to the diary)."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        event = dict(event or {})
        session, case_id = str(event.get("session_id") or ""), str(event.get("case_id") or "")
        action = str(event.get("action") or "save").lower()
        action = action if action in checklib.ACTIONS else "save"
        meta: Dict[str, Any] = {"kind": "check_before", "decided_by": "rules", "action": action}
        warning: Optional[Dict[str, Any]] = None
        result = "clean"
        try:
            today = self._today()
            recent = self.diary.recent_offer(session, case_id) or {}
            if not str(event.get("visible_text") or "").strip():  # the case text Pip saw last (memory only)
                seen = (self.diary.screen(session, case_id) or {}).get("text") or recent.get("text")
                if seen:
                    event["visible_text"] = seen
            if not event.get("case_title") and recent.get("case_title"):
                event["case_title"] = recent["case_title"]
            card = self._card_for_case(event, today)
            meta["routine_id"] = card["id"] if card else None
            others = [t for cid, t in self.diary.session_titles(session).items() if cid != case_id]
            others += [str(c.get("case_title") or "") for c in event.get("open_cases") or []
                       if isinstance(c, dict) and str(c.get("case_id") or "") != case_id]
            ctx = checklib.Ctx(event, card, today, others)
            found = checklib.run_all(ctx)
            if not found:
                pointer = self._mistake_pointer()
                if pointer is not None:
                    try:
                        raw = pointer.point({"kinds": list(checklib.KINDS), "case_id": case_id,
                                             "case_title": ctx.customer, "action_type": ctx.action_type,
                                             "case_text": ctx.text[:4000], "what_goes_out": ctx.outgoing[:4000]})
                        meta["llm_used"] = True
                        confirmed = checklib.confirm_pointer(ctx, raw)
                        meta["pointer"] = "confirmed" if confirmed else "not_confirmed"
                        if confirmed:
                            found, meta["decided_by"] = [confirmed], "model+code"
                    except Exception as exc:
                        meta.update(llm_fallback=True, llm_fallback_reason=type(exc).__name__)
            seen = self._warned_kinds(session, case_id)
            fresh = [w for w in found if w["kind"] not in seen]
            meta["found"] = len(found)
            if fresh:
                w = fresh[0]
                meta.update(check_kind=w["kind"], severity=w["severity"])
                if action != "send" and self.budget_left(session, meta["routine_id"]) <= 0:
                    result = "quiet_budget"
                    self._log(session, case_id, "held_back", f"quiet_budget (warning {w['kind']})",
                              routine_id=meta["routine_id"], ts_ms=int(self._clock()))
                else:
                    warning, result = w, "warned"
                    self._log(session, case_id, "warned", w["kind"], routine_id=meta["routine_id"],
                              ts_ms=int(self._clock()), detail={"check_kind": w["kind"], "popup": action != "send",
                                                                "severity": w["severity"], "action": action})
            elif found:
                result = "already_shown"
        except Exception as exc:  # the save/send must never depend on Pip
            meta["error"], result, warning = type(exc).__name__, "error", None
        meta["check_result"] = result
        self._emit_event("mistake_check", meta, {"case_id": case_id, "action": action},
                         {"check_result": result, "check_kind": meta.get("check_kind")}, start_wall,
                         _now_ms() - start, [("mistake_caught", 1.0 if warning else 0.0,
                                              meta.get("check_kind") or result)], session)
        return warning

    def dismiss_warning(self, session_id: str, case_id: str, kind: str) -> Dict[str, Any]:
        """Hook for the UI owner: the person closed a warning. That kind is never shown again for this case
        in this session (it already was not); the dismissal is counted (false-warning rate)."""
        kind = str(kind or "")
        if kind not in checklib.KINDS:
            return {"recorded": False}
        self._log(str(session_id or ""), str(case_id or ""), "dismissed", kind, ts_ms=int(self._clock()),
                  detail={"check_kind": kind})
        self._emit_event("mistake_check", {"kind": "dismiss_warning", "decided_by": "user", "check_kind": kind},
                         {"case_id": case_id}, None, int(time.time() * 1000), 0.0,
                         [("warning_dismissed", 1.0, kind)], session_id)
        return {"recorded": True}

    # ----------------------------------------------------------- hand-over
    def record_stop(self, session_id: str, case_id: str, proposal_id: Optional[str], reason: Any,
                    step_index: Optional[int] = None) -> Dict[str, Any]:
        """Hook for the API/executor owner (#101): a run stopped or failed before the end (the contract's
        OutcomeEvent has no such kind, so it comes here; record_outcome(kind="failed"|"stopped") forwards).
        reason: user_stopped | run_failed | unsure | screen_changed | needs_input | send_waiting | timeout
        (anything else counts as run_failed; free text is never stored). step_index: the executor step
        (1-based) it stopped at. -> {recorded, reason, handover}. A stopped run is not done: Pip may offer it
        again, stats do not count it, and "user_stopped" drops the option's trust back to asking first."""
        session, case_id = str(session_id or ""), str(case_id or "")
        why = handoverlib.reason_enum(reason)
        offer = self.diary.outcome_offer(session, case_id, proposal_id)
        if not offer or repeatlib.is_repeat_entry(offer):
            return {"recorded": False, "reason": why, "handover": self.handover(session, case_id)}
        detail: Dict[str, Any] = {"reason": why}
        if isinstance(step_index, int) and not isinstance(step_index, bool) and step_index >= 1:
            detail["step_index"] = step_index
        last = next((e for e in reversed(self.diary.entries(session, case_id))
                     if e["kind"] in ("stopped", "finished", "undone")), None)
        if not (last and last["kind"] == "stopped" and last.get("proposal_id") == offer.get("proposal_id")):
            self._log(session, case_id, "stopped", f"stopped: {why}", routine_id=offer.get("routine_id"),
                      option_id=offer.get("option_id"), action_type=offer.get("action_type"),
                      proposal_id=offer.get("proposal_id"), ts_ms=int(self._clock()), detail=detail)
            if why == "user_stopped":
                try:
                    recent = self.diary.recent_offer(session, case_id) or {}
                    self._trust_outcome("stopped", offer, dict(recent, session_id=session), case_id, "")
                except Exception:
                    pass
        out = {"recorded": True, "reason": why, "handover": self.handover(session, case_id)}
        self._emit_event("handover", {"kind": "record_stop", "decided_by": "executor", "handover_reason": why,
                                      "routine_id": offer.get("routine_id"), "option_id": offer.get("option_id"),
                                      "step_index": detail.get("step_index")},
                         {"case_id": case_id}, {"reason": why}, int(time.time() * 1000), 0.0,
                         [("handover_plain", 1.0 if self._plain_ok(out["handover"]) else 0.0, why)], session)
        return out

    @staticmethod
    def _plain_ok(h: Dict[str, Any]) -> bool:
        """Guard: hand-over sentences carry no ids beyond the case id (proposal / learned / trust ids)."""
        text = " ".join(h.get("sentences") or [])
        return not re.search(r"\b(?:prop|learn|trust|edit|suggested)-[0-9a-f]{4,}|trust:", text)

    def handover(self, session_id: str, case_id: str) -> Dict[str, Any]:
        """Hook for the UI owner (#101): where this case stands, in plain sentences, so the person can go on.
        -> {case_id, routine_name, reason, reason_text, steps [{label, done}], done ["✓ ..."], left [...],
        value_text, evidence_quote (the quote already shown on the offer), next [...], sentences [...], finished}."""
        session, case_id = str(session_id or ""), str(case_id or "")
        offer = self.diary.recent_offer(session, case_id)
        if not offer:
            return handoverlib.nothing(case_id)
        entries = self.diary.entries(session, case_id)
        pid = offer.get("proposal_id")
        after = []
        started = False
        for e in entries:
            if e["kind"] == "offered" and e.get("proposal_id") == pid:
                started = True
                continue
            if started and e["kind"] in OUTCOME_KINDS + ("stopped",):
                after.append(e)
        stop = next((e for e in reversed(after) if e["kind"] == "stopped"), None)
        return handoverlib.build(case_id, self._card(offer.get("routine_id")), offer, after, stop)

    # ------------------------------------------------------ share a routine
    def export_routine(self, routine_id: str) -> Dict[str, Any]:
        """Hook for the UI owner (#101): a portable routine to send to a colleague (JSON-safe dict). Nothing
        personal: no learned items, trust, examples, case or rollout ids, notes, case records or timings.
        Raises KeyError (unknown id) or share.ShareError (plain reason, e.g. it holds a secret)."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        card = self._card(routine_id)
        if card is None:
            raise KeyError(f"unknown routine {routine_id!r}")
        status = "exported"
        try:
            data = sharelib.export(card)
        except sharelib.ShareError:
            status = "refused"
            raise
        finally:
            self._emit_event("share_routine", {"kind": "export_routine", "decided_by": "rules",
                                               "routine_id": card["id"], "share": status},
                             {"routine_id": card["id"]}, {"share": status}, start_wall, _now_ms() - start,
                             [("share_private", 1.0, status)], None)
        return data

    def import_routine(self, data: Any, note: Optional[str] = None) -> Dict[str, Any]:
        """Hook for the UI owner (#101): add a colleague's routine. Full card validation; it arrives as a draft
        that asks first (origin "shared", trust reset, send confirmation kept) under a free id, then the
        past-case test on YOUR cases ("Fits 7 of your last 10 cases." / "No past cases yet.").
        note: one optional sentence to adapt it ("like this, but always ask") -> `adaptation` is a preview_edit
        result; nothing changes until apply_edit(routine_id, preview_token).
        -> {ok, routine_id, name, status, fit, summary, sentences, adaptation?}; raises share.ShareError."""
        start, start_wall = _now_ms(), int(time.time() * 1000)
        today = self._today()
        live = self._live_cards(today)
        taken = {c["id"] for c in live} | {r["id"] for r in self.learning.routines()} | {c["id"] for c in self.cards}
        titles = {str(c["title"]).lower() for c in live}
        try:
            card = sharelib.to_card(data, taken, titles, today, self.activate_after)
        except sharelib.ShareError:
            self._emit_event("share_routine", {"kind": "import_routine", "decided_by": "rules", "share": "refused"},
                             None, {"share": "refused"}, start_wall, _now_ms() - start,
                             [("shared_arrives_as_draft", 1.0, "refused")], None)
            raise
        self._reset_routine_state(card)
        self.learning.put_routine(card)
        fit = sharelib.fit(card, self.diary.cases(), {card["id"], card["suggested"].get("shared_from")})
        out: Dict[str, Any] = {"ok": True, "routine_id": card["id"], "name": card["title"], "status": card["status"],
                               "asks_first": True, "fit": fit, "summary": fit["summary"],
                               "sentences": self.describe_routine(card["id"])["sentences"]}
        if note and notelib.clean_note(note):
            out["adaptation"] = self.preview_edit(card["id"], note)
        stored = self._card(card["id"]) or {}
        safe = stored.get("status") == "draft" and stored.get("trust") == "ask_first" and not any(
            t["state"] == trustlib.AUTO for t in self.trust_states(card["id"]))
        self._emit_event("share_routine", {"kind": "import_routine", "decided_by": "rules", "routine_id": card["id"],
                                           "share": "imported", "cases": fit["cases"], "fits": fit["fits"],
                                           "adapt": bool(out.get("adaptation"))},
                         {"routine_id": card["id"]}, {"share": "imported"}, start_wall, _now_ms() - start,
                         [("shared_arrives_as_draft", 1.0 if safe else 0.0, "imported")], None)
        return out

    def _reset_routine_state(self, card: dict) -> None:
        """Trust reset: nothing a routine with this id learned or earned before carries over to the import."""
        for o in card["options"]:
            if self.learning.trust(card["id"], o["id"]):
                self.learning.put_trust(card["id"], o["id"], trustlib.default_entry(card, o))
        for item in self.learning.list(include_observed=True):
            if item.get("card_id") == card["id"]:
                self.learning.undo(item["id"])
        self.learning.remove_card_edit(card["id"])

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
        call = meta.get("model_call")
        if trace_id and call:  # numbers only; the decision above says what came of it
            call = dict(call)
            asked_ms = call.pop("started_ms", start_wall)  # a read-ahead call ran before this notice
            try:
                self.telemetry.record_span("model_call", {"observation_type": "generation", **call,
                                                          "mock_mode": is_mock_mode()}, trace_id=trace_id,
                                           start_ms=asked_ms, end_ms=asked_ms + call["ms"])
            except Exception:
                pass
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
