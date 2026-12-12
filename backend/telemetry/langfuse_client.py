"""Langfuse tracing (OTLP/HTTP JSON) + scores (/api/public/scores), stdlib only.

Mock mode and missing keys keep events local. Public methods never raise
and never block on the network (events go out from a daemon thread).
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import queue
import threading
import time
import urllib.request
import uuid
from typing import Any, Optional

_TIMEOUT_S = 3.0
_BATCH_MAX = 50


def _otel_trace_id(tid: str) -> str:
    """Deterministic 32-hex OTLP trace id from our 'trace-xxxx' id (also used for scores)."""
    return hashlib.sha256(tid.encode("utf-8")).hexdigest()[:32]


class TelemetryClient:
    """Keep local observations in every mode. Export only live events with keys."""

    def __init__(self) -> None:
        self.public_key = os.environ.get("LANGFUSE_PUBLIC_KEY", "").strip()
        self.secret_key = os.environ.get("LANGFUSE_SECRET_KEY", "").strip()
        self.host = (os.environ.get("LANGFUSE_HOST", "").strip() or "https://cloud.langfuse.com").rstrip("/")
        live = os.environ.get("MOCK_MODE", "true").lower() in ("0", "false", "no")
        self.enabled = bool(
            live and os.getenv("PIP_EXECUTOR", "").strip().lower() != "mock" and self.public_key and self.secret_key
        )
        self.local_spans: list[dict[str, Any]] = []
        self.local_scores: list[dict[str, Any]] = []
        self.send_errors = 0
        self._queue: "queue.Queue[dict[str, Any]]" = queue.Queue()
        self._thread: Optional[threading.Thread] = None
        self._lock = threading.Lock()
        self._trace_ctx: dict[str, tuple] = {}
        self._local_only_traces: set[str] = set()

    # ---- public API -------------------------------------------------

    def record_span(
        self,
        name: str,
        metadata: dict[str, Any],
        *,
        trace_id: Optional[str] = None,
        input: Any = None,
        output: Any = None,
        start_ms: Optional[int] = None,
        end_ms: Optional[int] = None,
        session_id: Optional[str] = None,
    ) -> str:
        now = int(time.time() * 1000)
        new_trace = not trace_id
        tid = trace_id or f"trace-{uuid.uuid4().hex[:10]}"
        start = start_ms if start_ms is not None else now
        end = end_ms if end_ms is not None else max(now, start)
        # A live Notice can fall back to replay. Later scores have no mode of their own.
        if self.enabled and metadata and (
            metadata.get("mock_mode") or metadata.get("executor_mode") == "mock"
        ):
            self._local_only_traces.add(tid)
        export = self.enabled and tid not in self._local_only_traces
        self.local_spans.append({
            "trace_id": tid,
            "name": name,
            "ts_ms": now,
            "langfuse_enabled": export,
            "metadata": metadata,
            "input": input,
            "output": output,
            "duration_ms": max(0, end - start),
        })
        if export:
            try:
                self._queue_span(tid, name, metadata, input, output, start, end, session_id, new_trace)
            except Exception:
                self.send_errors += 1
        return tid

    def record_score(self, trace_id: str, name: str, value: float, comment: Optional[str] = None) -> None:
        now = int(time.time() * 1000)
        self.local_scores.append({
            "trace_id": trace_id, "name": name, "value": value,
            "comment": comment, "ts_ms": now,
        })
        if self.enabled and trace_id not in self._local_only_traces:
            try:
                body = {"id": uuid.uuid4().hex, "traceId": _otel_trace_id(trace_id), "name": name,
                        "value": value, "dataType": "NUMERIC"}
                if comment is not None:
                    body["comment"] = comment
                self._put(("score", body))
            except Exception:
                self.send_errors += 1

    def flush(self, timeout: float = 3.0) -> None:
        if not self.enabled:
            return
        try:
            deadline = time.time() + timeout
            while time.time() < deadline:
                if self._queue.unfinished_tasks == 0:
                    return
                time.sleep(0.02)
        except Exception:
            pass

    # ---- internals --------------------------------------------------

    def _queue_span(self, tid, name, metadata, inp, out, start, end, session_id, new_trace) -> None:
        otid = _otel_trace_id(tid)
        root_id = hashlib.sha256(f"{tid}:root".encode()).hexdigest()[:16]
        if new_trace:
            self._trace_ctx[tid] = (name, session_id)
        tname, sess = self._trace_ctx.get(tid, (None, None))
        sess = session_id or sess
        generation = (metadata or {}).get("observation_type") == "generation"
        attrs = [("langfuse.observation.type", "generation" if generation else "span")]
        if generation:
            attrs += [("langfuse.observation.model.name", str(metadata.get("model") or "")),
                      ("langfuse.observation.usage_details", json.dumps(
                          {"input": metadata.get("tokens_in", 0), "output": metadata.get("tokens_out", 0)}))]
        if tname:
            attrs.append(("langfuse.trace.name", tname))
        if sess:
            attrs.append(("langfuse.session.id", sess))
        if inp is not None:
            attrs.append(("langfuse.observation.input", json.dumps(inp, default=str)))
        if out is not None:
            attrs.append(("langfuse.observation.output", json.dumps(out, default=str)))
        for k, v in (metadata or {}).items():
            attrs.append((f"langfuse.observation.metadata.{k}", v if isinstance(v, str) else json.dumps(v, default=str)))
        span = {
            "traceId": otid,
            "spanId": root_id if new_trace else uuid.uuid4().hex[:16],
            "name": name, "kind": 1,
            "startTimeUnixNano": str(start * 1_000_000),
            "endTimeUnixNano": str(end * 1_000_000),
            "attributes": [{"key": k, "value": {"stringValue": v}} for k, v in attrs],
        }
        if not new_trace:
            span["parentSpanId"] = root_id
        self._put(("span", span))

    def _put(self, item: tuple) -> None:
        self._queue.put(item)
        with self._lock:
            if self._thread is None or not self._thread.is_alive():
                self._thread = threading.Thread(target=self._worker, name="langfuse-sender", daemon=True)
                self._thread.start()

    def _worker(self) -> None:
        while True:
            try:
                batch = [self._queue.get(timeout=30)]
            except queue.Empty:
                return
            while len(batch) < _BATCH_MAX:
                try:
                    batch.append(self._queue.get_nowait())
                except queue.Empty:
                    break
            try:
                spans = [b for k, b in batch if k == "span"]
                scores = [b for k, b in batch if k == "score"]
                if spans:
                    self._post("/api/public/otel/v1/traces", {"resourceSpans": [{
                        "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "marble"}}]},
                        "scopeSpans": [{"scope": {"name": "marble.telemetry"}, "spans": spans}]}]})
                if scores:
                    self._post("/api/public/scores", scores)
            except Exception:
                self.send_errors += 1
            finally:
                for _ in batch:
                    self._queue.task_done()

    def _post(self, path: str, payload: Any) -> None:
        auth = base64.b64encode(f"{self.public_key}:{self.secret_key}".encode("utf-8")).decode("ascii")
        req = urllib.request.Request(
            self.host + path,
            data=json.dumps(payload, default=str).encode("utf-8"),
            method="POST",
            headers={"Content-Type": "application/json", "Authorization": f"Basic {auth}",
                     "x-langfuse-ingestion-version": "4"},
        )
        with urllib.request.urlopen(req, timeout=_TIMEOUT_S) as resp:
            raw = resp.read().decode("utf-8") or "{}"
        try:
            body = json.loads(raw)
        except ValueError:
            return
        if isinstance(body, dict) and (body.get("errors") or body.get("partialSuccess", {}).get("rejectedSpans")):
            self.send_errors += 1
