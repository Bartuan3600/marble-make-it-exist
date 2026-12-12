"""Local JSON API and a small allowlist of public practice assets."""

from __future__ import annotations

import json
import mimetypes
import os
import re
import sqlite3
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from backend import loopback
from backend.api.events import learned_items, observe, routine_cards, valid_outcome
from backend.executor.desk import UPSTREAM, purchase_html
from backend.executor.runner import ExecutorRunner, is_mock_mode
from backend.llm import assist
from backend.recall.engine import RecallEngine
from backend.recall.llm import LLM_MODES
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient

ROOT = Path(__file__).resolve().parents[2]
# The brain switch answers under both prefixes: /v1/llm/* as asked and /api/v1/llm/* like every other route.
LLM_STATUS_PATHS = {"/v1/llm/status", "/api/v1/llm/status"}
LLM_MODE_PATHS = {"/v1/llm/mode", "/api/v1/llm/mode"}
ASSETS = {
    "/app/demo.html",
    "/app/demo.css",
    "/app/demo.js",
    "/app/invoice.css",
    "/browser/notice.js",
    "/browser/ghost-overlay.js",
    "/browser/api-client.js",
    "/browser/pip-browser.js",
    "/desktop/pill-preview.html",
    "/desktop/pip.css",
    "/desktop/pip-ui.mjs",
    "/desktop/pip-live.mjs",
    "/desktop/keys.mjs",
    "/desktop/pill-state.mjs",
    "/desktop/api-client.mjs",
    "/desktop/mock-backend.mjs",
    "/desktop/contract-validate.mjs",
    "/docs/marble-reference/upstream/app/index.html",
    "/spikes/pip/agent/pip-sprites.js",
}


def practice_page(purchase, case_id="P-104"):
    """Keep the original desks intact on disk. Add a tab-local restore hook for Undo."""
    style = (ROOT / "app/invoice.css").read_text("utf-8")
    if purchase:
        page = purchase_html(case_id)
        # The original fixed kiosk layout is too wide for an embedded desk.
        page = page[: page.index("<style>")] + page[page.index("</style>") + 8 :]
        return page.replace("<header>", f'<style>{style}</style><body class="purchase"><header>')
    page = (UPSTREAM / "app/index.html").read_text("utf-8")
    bridge = """
    <script>
      window.snapshot = () => ({result:active.result, body:active.body || '', date:active.date || ''});
      window.restore = (id, record) => {
        if (active?.id !== id) return false;
        active.body = el("body").value = record.body;
        active.date = el("date").value = record.date;
        save(record.result);
        return true;
      };
    </script>"""
    return page.replace("</style>", f"</style><style>{style}</style>").replace(
        "</html>", bridge + "</html>"
    )


def valid_notice(event):
    return (
        all(isinstance(event.get(k), str) and event[k] for k in ("session_id", "case_id"))
        and "open_cases" not in event
        and event.get("workflow_hint") in ("invoice-follow-up", "purchase-routing", "unknown")
        and event.get("surface") in ("desktop", "browser")
        and type(event.get("idle_ms")) is int
        and event["idle_ms"] >= 0
        and type(event.get("user_typing")) is bool
        and all(type(event.get(k, False)) is bool for k in ("reply_visible", "facts_visible"))
        and isinstance(event.get("waved_off_cases", []), list)
        and all(isinstance(v, str) for v in event.get("waved_off_cases", []))
        and all(isinstance(event.get(k, ""), str) for k in (
            "app", "window_title", "case_title", "visible_text", "routine_hint", "user_note", "in_reply_to",
        ))
        and len(event.get("user_note", "")) <= 280
        and (event.get("screenshot_b64") is None or isinstance(event["screenshot_b64"], str))
    )


class SharedRecallEngine(RecallEngine):
    """Share Recall state while keeping each request's trace and publication guard local."""

    def __init__(self, store, telemetry):
        self._request = threading.local()
        super().__init__(store, telemetry)

    @property
    def last_trace_id(self):
        return getattr(self._request, "trace_id", None)

    @last_trace_id.setter
    def last_trace_id(self, trace_id):
        self._request.trace_id = trace_id

    def evaluate_notice(self, event, today=None, *, diary_guard=None):
        self._request.diary_guard = diary_guard
        try:
            return super().evaluate_notice(event, today=today)
        finally:
            self._request.diary_guard = None

    def _write_diary(self, event, proposal, meta):
        # Recall remembers offers before returning. Protect that same-case
        # update as well as the response, without locking during inference.
        guard = getattr(self._request, "diary_guard", None)
        if guard is None:  # Follow-ups emitted directly from record_outcome.
            return super()._write_diary(event, proposal, meta)
        lock, is_current = guard
        with lock:
            if is_current():
                super()._write_diary(event, proposal, meta)


class PipApp:
    def __init__(self):
        self.telemetry = TelemetryClient()
        if is_mock_mode():
            self.telemetry.enabled = False
        self.store = PlaybookStore()
        self.recall = SharedRecallEngine(self.store, self.telemetry)
        self.recall.warm()
        self.executor = ExecutorRunner(self.telemetry, self.recall)

    def native_reminder(self, event):
        """Private, authenticated Mac bridge. No executable actions or free text."""
        kind = event.get("kind")
        common = {"kind", "offer_id", "revision", "proposal_id", "case_id"}
        invalid = 400, {"ok": False}
        if (not all(isinstance(event.get(k), str) and event[k] and event[k].isprintable()
                    for k in ("offer_id", "case_id", "proposal_id"))
                or not re.fullmatch(r"offer-[0-9a-f]{12}", event["offer_id"])
                or type(event.get("revision")) is not int or not 0 < event["revision"] < 2**53):
            return invalid
        try:
            if kind == "approved":
                if event.keys() != common | {"session_id"} or not isinstance(event["session_id"], str):
                    return invalid
                ok = self.executor.approve_reminder(event)
                return (200 if ok else 409), {"ok": ok}
            if kind == "not_saved":
                if event.keys() != common:
                    return invalid
            elif kind in ("finished", "undone"):
                receipt = common | {"item_id", "due_date", "verified"}
                if kind == "finished" and "elapsed_ms" in event:
                    if type(event["elapsed_ms"]) is not int or not 0 <= event["elapsed_ms"] < 2**53:
                        return invalid
                    receipt.add("elapsed_ms")
                item = event.get("item_id")
                if (event.keys() != receipt or event["verified"] is not True
                        or not isinstance(item, str) or not item or item.strip() != item or len(item) > 512
                        or not item.isprintable() or not isinstance(event["due_date"], str)):
                    return invalid
            else:
                return invalid
            result = self.recall.diary.reminder_receipt(event, self.recall._today().isoformat())
            return (200, result) if result else (409, {"ok": False})
        except sqlite3.Error:
            return 503, {"ok": False}

    def set_llm_mode(self, body):
        """Brain switch for the practice desk: mock | local | cloud. Local URLs must be on this machine."""
        mode, model, base_url = body.get("mode"), body.get("model"), body.get("base_url")
        if not isinstance(mode, str) or mode.strip().lower() not in LLM_MODES:
            return 400, {"error": "mode must be mock, local or cloud."}
        for name, value in (("model", model), ("base_url", base_url)):
            if value is not None and not isinstance(value, str):
                return 400, {"error": name + " must be a string."}
        try:
            self.recall.set_llm_mode(mode, model=model, base_url=base_url)
        except ValueError as exc:
            return 400, {"error": str(exc)}
        return 200, self.recall.llm_status()

    def handle(self, method, path, payload=None):
        body = {} if payload is None else payload
        if not isinstance(body, dict):
            return 400, {"error": "Expected a JSON object."}
        if method == "GET":
            if path in LLM_STATUS_PATHS:
                return 200, self.recall.llm_status()
            if path == "/api/v1/health":
                caps = self.executor.capabilities()
                return 200, {
                    "status": "ok",
                    "mock_mode": caps["mock_mode"],
                    "langfuse_enabled": self.telemetry.enabled and not caps["mock_mode"],
                    "playbooks_loaded": len(self.store.list_playbooks()),
                    "capabilities": caps,
                }
            if path == "/api/v1/playbooks":
                return 200, {"playbooks": self.store.list_playbooks()}
            if path == "/api/v1/routines":
                return 200, routine_cards(self.recall)
            if path == "/api/v1/learned":
                return 200, learned_items(self.recall)
            if path.startswith("/api/v1/progress/"):
                return 200, self.executor.get_progress(path.split("/")[-1])
            if path.startswith("/api/v1/runs/"):
                run = self.executor.get_run(path.split("/")[-1])
                return (200, run) if run else (404, {"error": "Unknown run."})
        if method == "POST":
            if path in LLM_MODE_PATHS:
                return self.set_llm_mode(body)
            if path in assist.ROUTES:  # the Mac app's questions to a model; the key stays in this process
                return assist.handle(path, body, self.recall.chat_client)
            if path == "/api/v1/prepare":
                if not valid_notice(body):
                    return 400, {"error": "Invalid notice."}
                return 200, self.recall.prepare(body)
            if path == "/api/v1/observe":
                return observe(self.recall, body)
            if path == "/api/v1/outcome":
                if not valid_outcome(body):
                    return 400, {"ok": False}
                result = self.executor.report_outcome(body)
                return (200, result) if result else (409, {"ok": False})
            if path == "/api/v1/notice":
                if not valid_notice(body):
                    return 400, {"error": "Invalid notice."}
                return 200, self.executor.notice(body)
            routes = {
                "/api/v1/execute": ("proposal_id", self.executor.execute),
                "/api/v1/confirm-send": ("run_id", self.executor.confirm_send),
                "/api/v1/undo": ("undo_token", self.executor.undo),
                "/api/v1/cancel": ("proposal_id", lambda b: self.executor.cancel(b["proposal_id"])),
            }
            if path in routes:
                field, handler = routes[path]
                if not isinstance(body.get(field), str) or not body[field]:
                    return 400, {"error": "Missing " + field}
                return 200, handler(body)
        return 404, {"error": "Unknown route."}


def create_server(host="127.0.0.1", port=None, *, app=None, web=False):
    offset = int(os.getenv("PORT_OFFSET", "0"))
    if port is None:
        port = int(os.getenv("API_PORT", "8000")) + offset
    web_port = int(os.getenv("WEB_PORT", "3000")) + offset
    app = app or PipApp()

    class Handler(BaseHTTPRequestHandler):
        timeout = 5

        def allowed(self):
            hosts = {"127.0.0.1", "localhost"}
            local = {f"{name}:{self.server.server_port}" for name in hosts}
            origins = {"http://" + name for name in local}
            if not self.launch_token():  # the Mac app has no web page of its own
                origins.update(f"http://{name}:{web_port}" for name in hosts)
            origin = self.headers.get("Origin")
            if self.headers.get("Host") not in local or (origin and origin not in origins):
                self.send_error(403)
                return False
            return True

        def launch_token(self):
            """Set only when the Mac app started this API. The practice desk and the website have none."""
            return "" if web else app.executor.reminder_token

        def trusted(self):
            """With a launch token, only the app and its helpers may ask: other programs on this Mac can reach
            this port too, read what Eti knows and spend the OpenAI key."""
            token = self.launch_token()
            if not token or loopback.authorized(self.headers.get("Authorization"), token):
                return True
            self.send_data(403, {"error": "Only the Etc. app may ask."})
            return False

        def send_data(self, status, data, mime="application/json"):
            if not isinstance(data, bytes):
                data = json.dumps(data).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", mime + "; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "SAMEORIGIN")
            if self.headers.get("Origin"):
                self.send_header("Access-Control-Allow-Origin", self.headers["Origin"])
                self.send_header("Vary", "Origin")
                self.send_header("Access-Control-Allow-Headers", "Content-Type")
                self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.end_headers()
            self.wfile.write(data)

        def do_OPTIONS(self):
            if self.allowed():
                self.send_data(200, {})

        def do_GET(self):
            if not self.allowed():
                return
            url = urlsplit(self.path)
            path = url.path
            if path != "/api/v1/health" and not self.trusted():
                return
            if path.startswith("/api/v1/progress/") and url.query:
                since = parse_qs(url.query).get("since", [None])[0]
                item = app.executor.get_progress(path.split("/")[-1], since)
                try:
                    self.send_data(200, item)
                except (ConnectionAbortedError, ConnectionResetError, BrokenPipeError):
                    pass  # The tab closed or stopped watching while waiting for the next frame.
                return
            if web:
                if path == "/":
                    path = "/app/demo.html"
                if path in {"/app/purchase.html", "/app/invoice.html"}:
                    case = parse_qs(url.query).get("case", ["P-104"])[0]
                    if case not in {"P-104", "P-105"}:
                        return self.send_data(404, {"error": "Unknown practice request."})
                    return self.send_data(
                        200, practice_page(path.endswith("purchase.html"), case).encode(), "text/html"
                    )
                if path in ASSETS and (ROOT / path[1:]).is_file():
                    file = ROOT / path[1:]
                    mime = (
                        "text/javascript"
                        if path.endswith((".js", ".mjs"))
                        else mimetypes.guess_type(path)[0]
                    )
                    return self.send_data(200, file.read_bytes(), mime)
            self.send_data(*app.handle("GET", path))

        def do_POST(self):
            if not self.allowed():
                return
            if self.headers.get_content_type() != "application/json":
                return self.send_data(415, {"error": "Use application/json."})
            path = urlsplit(self.path).path
            native = path == "/_native/reminder"
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= (4096 if native else 4 * 1024 * 1024):
                    return self.send_data(413, {"error": "Invalid body size."})
                payload = json.loads(self.rfile.read(length))
            except (ValueError, RecursionError):
                return self.send_data(400, {"error": "Invalid JSON."})
            if not isinstance(payload, dict):
                return self.send_data(400, {"error": "Expected a JSON object."})
            if native:
                token = self.launch_token()
                if not token:
                    return self.send_data(404, {"ok": False})
                if (self.client_address[0] != "127.0.0.1" or "Origin" in self.headers
                        or not loopback.authorized(self.headers.get("Authorization"), token)):
                    return self.send_data(403, {"ok": False})
                return self.send_data(*app.native_reminder(payload))
            if not self.trusted():
                return
            if self.launch_token() and path in LLM_MODE_PATHS:  # the person decides this in the app's Settings
                return self.send_data(403, {"error": "Choose the model in the Etc. app."})
            self.send_data(*app.handle("POST", path, payload))

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer((host, port), Handler)
    # Let the worker's context manager remove its own desktop before process exit.
    server.daemon_threads = False
    return server


if __name__ == "__main__":
    app = PipApp()
    with create_server(app=app) as api:
        try:
            api.serve_forever()
        finally:
            app.executor.close()
