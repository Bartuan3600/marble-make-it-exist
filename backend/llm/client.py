"""One way out to OpenAI for typed answers (Responses API, strict JSON schema), and one log of every call.

The log keeps the job, model, time, tokens and outcome. It never keeps a prompt, an answer or a key.
"""
from __future__ import annotations

import json
import socket
import threading
import time
import urllib.error
import urllib.request
from collections import deque
from typing import Any, Callable, Deque, Dict, List, Optional

from backend.recall.privacy import SECRET_VALUE

OPENAI_URL = "https://api.openai.com/v1"
_lock = threading.Lock()
_calls: Deque[Dict[str, Any]] = deque(maxlen=100)
_last = threading.local()


def mask(text: str) -> str:
    """Card, account and key-like strings never leave the Mac, whatever the job."""
    return SECRET_VALUE.sub("[hidden]", str(text or ""))


def outcome_of(exc: BaseException) -> str:
    """A short fixed code; an exception's own text could quote a prompt."""
    if isinstance(exc, urllib.error.HTTPError):
        return f"http_{exc.code}"
    reason = getattr(exc, "reason", exc)
    if isinstance(reason, (TimeoutError, socket.timeout)):
        return "timeout"
    return "offline" if isinstance(exc, urllib.error.URLError) else "bad_answer"


def record(task: str, model: str, started: float, outcome: str, usage: Optional[dict] = None) -> Dict[str, Any]:
    usage = usage if isinstance(usage, dict) else {}
    call = {"task": task, "model": model, "ms": round((time.monotonic() - started) * 1000), "outcome": outcome,
            "tokens_in": int(usage.get("input_tokens") or usage.get("prompt_tokens") or 0),
            "tokens_out": int(usage.get("output_tokens") or usage.get("completion_tokens") or 0)}
    with _lock:
        _calls.append(call)
    _last.call = call
    return call


def take_last() -> Optional[Dict[str, Any]]:
    """This thread's newest call, once: the engine attaches it to the trace of the decision it served."""
    call, _last.call = getattr(_last, "call", None), None
    return call


def recent() -> List[Dict[str, Any]]:
    with _lock:
        return [dict(c) for c in _calls]


def summary() -> Dict[str, Any]:
    """Per job: how often, how fast (median) and how often the fallback had to answer."""
    out: Dict[str, Any] = {}
    for c in recent():
        s = out.setdefault(c["task"], {"calls": 0, "failed": 0, "ms": [], "model": c["model"]})
        s["calls"] += 1
        s["failed"] += c["outcome"] != "ok"
        s["ms"].append(c["ms"])
        s["model"] = c["model"]
    for s in out.values():
        s["median_ms"] = sorted(s.pop("ms"))[(s["calls"] - 1) // 2]
    return out


def _parts(user: Any) -> Any:
    """Chat-style text and image parts -> Responses input parts."""
    if isinstance(user, str):
        return mask(user)
    return [{"type": "input_image", "image_url": p["image_url"]["url"]} if p["type"] == "image_url"
            else {"type": "input_text", "text": mask(p["text"])} for p in user]


def responses_body(model: str, system: str, user: Any, name: str, schema: dict, effort: str) -> dict:
    return {
        "model": model, "store": False, "reasoning": {"effort": effort},
        "input": [{"role": "system", "content": system}, {"role": "user", "content": _parts(user)}],
        "text": {"format": {"type": "json_schema", "name": name, "strict": True, "schema": schema}},
    }


def output_text(payload: dict) -> str:
    """The answer, or an error for a refusal or a cut-off answer."""
    if payload.get("status") not in (None, "completed"):
        raise ValueError("incomplete answer")
    for item in payload.get("output") or []:
        for part in (item.get("content") or []) if item.get("type") == "message" else []:
            if part.get("type") == "output_text":
                return str(part["text"])
    raise ValueError("no answer text")


def post_json(url: str, body: dict, headers: dict, timeout_s: float) -> dict:
    req = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), headers=headers, method="POST")
    with urllib.request.urlopen(req, timeout=timeout_s) as resp:  # noqa: S310 (configured endpoint)
        return json.loads(resp.read().decode("utf-8"))


def ask(task: str, model: str, body: dict, url: str, headers: dict, timeout_s: float,
        read: Callable[[dict], str]) -> dict:
    """One call, one JSON object back, one log line. Raises on every problem: the caller has a fallback."""
    started = time.monotonic()
    payload: dict = {}
    try:
        payload = post_json(url, body, headers, timeout_s)
        data = json.loads(read(payload))
        if not isinstance(data, dict):
            raise ValueError("model answer is not an object")
    except Exception as exc:
        record(task, model, started, outcome_of(exc), payload.get("usage") if isinstance(payload, dict) else None)
        raise
    record(task, model, started, "ok", payload.get("usage"))
    return data
