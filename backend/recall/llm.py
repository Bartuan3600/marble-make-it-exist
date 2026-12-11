"""Optional OpenAI-compatible reply classifier (stdlib urllib only, structured output).

The model may ONLY classify the reply (concrete date yes/no + quoted sentence)
and write the one-line `why` and the reminder draft text. Everything else
(gate, dates, routing, action_type, send confirmation) stays in code.
Callers must treat any exception as "fall back to the deterministic path".

Environment:
  MOCK_MODE        default "true"; while true this module never touches the network.
  OPENAI_API_KEY   API key; may be empty when OPENAI_BASE_URL points to a local server.
  OPENAI_MODEL     model name (default gpt-4.1-mini).
  OPENAI_BASE_URL  OpenAI-compatible endpoint, default https://api.openai.com/v1
                   (e.g. http://localhost:11434/v1 for Ollama, http://localhost:1234/v1 for LM Studio).
The LLM path is active when MOCK_MODE is false and (a key is set OR a custom base URL is set).
"""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from typing import Any, Optional, Protocol

DEFAULT_MODEL = "gpt-4.1-mini"
DEFAULT_BASE_URL = "https://api.openai.com/v1"
DEFAULT_TIMEOUT_S = 8.0

REPLY_SCHEMA: dict = {
    "type": "object",
    "additionalProperties": False,
    "required": ["names_concrete_date", "evidence_sentence", "why", "reminder_draft"],
    "properties": {
        "names_concrete_date": {
            "type": "boolean",
            "description": "True only if the reply commits to a specific payment day.",
        },
        "evidence_sentence": {
            "type": "string",
            "description": "The single sentence of the reply that decides this, copied exactly.",
        },
        "why": {"type": "string", "description": "One short line, max 12 words."},
        "reminder_draft": {
            "type": "string",
            "description": "Polite 2-3 sentence reminder naming the invoice and asking for a date.",
        },
    },
}

SYSTEM_PROMPT = (
    "You help an accounts-receivable clerk. Past runs show the rule: a reply that names a "
    "concrete payment date -> schedule a follow-up after that date; a vague reply -> prepare "
    "a reminder draft. Classify the customer reply. Copy the deciding sentence exactly as "
    "written. Do not invent facts, dates or amounts."
)
JSON_MODE_HINT = (
    " Answer with one JSON object with exactly these keys: names_concrete_date (boolean), "
    "evidence_sentence (string), why (string), reminder_draft (string)."
)


class ReplyClassifier(Protocol):
    def __call__(self, *, reply: str, case_id: str, case_title: str) -> dict: ...


def _base_url() -> str:
    return (os.environ.get("OPENAI_BASE_URL", "").strip() or DEFAULT_BASE_URL).rstrip("/")


class OpenAIReplyClassifier:
    """Chat Completions with a strict JSON schema; one retry in plain JSON mode on HTTP 400.

    Raises on any problem (timeout, HTTP error, bad JSON); the engine then falls back.
    """

    def __init__(self, api_key: Optional[str] = None, model: Optional[str] = None,
                 base_url: Optional[str] = None, timeout_s: float = DEFAULT_TIMEOUT_S) -> None:
        self._api_key = (api_key if api_key is not None else os.environ.get("OPENAI_API_KEY", "")).strip()
        self.model = model or os.environ.get("OPENAI_MODEL", "").strip() or DEFAULT_MODEL
        self._base_url = (base_url or _base_url()).rstrip("/")
        self.base_is_default = self._base_url == DEFAULT_BASE_URL
        self.timeout_s = timeout_s

    def __repr__(self) -> str:  # never expose the key or URL credentials
        return f"OpenAIReplyClassifier(model={self.model!r}, base_is_default={self.base_is_default})"

    def _post(self, url: str, body: dict, headers: dict) -> dict:
        req = urllib.request.Request(url, data=json.dumps(body).encode("utf-8"), headers=headers, method="POST")
        with urllib.request.urlopen(req, timeout=self.timeout_s) as resp:  # noqa: S310 (configured endpoint)
            return json.loads(resp.read().decode("utf-8"))

    def __call__(self, *, reply: str, case_id: str, case_title: str) -> dict:
        if not self._api_key and self.base_is_default:
            raise RuntimeError("OPENAI_API_KEY missing")
        headers = {"Content-Type": "application/json"}
        if self._api_key:
            headers["Authorization"] = f"Bearer {self._api_key}"
        user = f"Invoice: {case_id} ({case_title})\nCustomer reply:\n{reply}"
        body = {
            "model": self.model,
            "messages": [{"role": "system", "content": SYSTEM_PROMPT}, {"role": "user", "content": user}],
            "response_format": {
                "type": "json_schema",
                "json_schema": {"name": "reply_classification", "strict": True, "schema": REPLY_SCHEMA},
            },
        }
        url = f"{self._base_url}/chat/completions"
        try:
            payload = self._post(url, body, headers)
        except urllib.error.HTTPError as exc:
            if exc.code != 400:
                raise
            # Local servers often lack strict json_schema: retry once in plain JSON mode.
            body["messages"][0]["content"] = SYSTEM_PROMPT + JSON_MODE_HINT
            body["response_format"] = {"type": "json_object"}
            payload = self._post(url, body, headers)
        data = json.loads(payload["choices"][0]["message"]["content"])
        if not isinstance(data, dict):
            raise ValueError("model output is not an object")
        return data


def llm_configured() -> bool:
    """A key, or a custom (e.g. local) base URL that may not need one."""
    return bool(os.environ.get("OPENAI_API_KEY", "").strip()) or _base_url() != DEFAULT_BASE_URL


def default_classifier(mock_mode: bool) -> Optional[OpenAIReplyClassifier]:
    """Real classifier only when MOCK_MODE is off and the endpoint is configured; never in mock mode."""
    if mock_mode or not llm_configured():
        return None
    return OpenAIReplyClassifier()
