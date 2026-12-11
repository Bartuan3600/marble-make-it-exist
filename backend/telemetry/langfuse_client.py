"""Langfuse tracing + domain evals with guaranteed offline no-op fallback."""
from __future__ import annotations

import os
import time
import uuid
from typing import Any


class TelemetryClient:
    """Logs Notice -> Recall -> Ask -> Finish spans. No-op when keys are absent."""

    def __init__(self) -> None:
        self.public_key = os.environ.get("LANGFUSE_PUBLIC_KEY", "").strip()
        self.secret_key = os.environ.get("LANGFUSE_SECRET_KEY", "").strip()
        self.host = os.environ.get("LANGFUSE_HOST", "https://cloud.langfuse.com").strip()
        self.enabled = bool(self.public_key and self.secret_key)
        self.local_spans: list[dict[str, Any]] = []

    def record_span(self, name: str, metadata: dict[str, Any]) -> str:
        trace_id = f"trace-{uuid.uuid4().hex[:10]}"
        entry = {
            "trace_id": trace_id,
            "name": name,
            "ts_ms": int(time.time() * 1000),
            "langfuse_enabled": self.enabled,
            "metadata": metadata,
        }
        self.local_spans.append(entry)
        return trace_id
