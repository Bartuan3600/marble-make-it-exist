"""Zero-dependency HTTP API implementing contracts/openapi.yaml (API_PORT=8000)."""
from __future__ import annotations

import json
import os
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any

from backend.executor.runner import ExecutorRunner, is_mock_mode
from backend.recall.engine import RecallEngine
from backend.store.playbooks import PlaybookStore
from backend.telemetry.langfuse_client import TelemetryClient


class PipApp:
    """In-process application container used by both HTTP server and unit tests."""

    def __init__(self) -> None:
        self.telemetry = TelemetryClient()
        self.store = PlaybookStore()
        self.recall = RecallEngine(self.store, self.telemetry)
        self.executor = ExecutorRunner(self.telemetry)

    def handle(self, method: str, path: str, payload: dict[str, Any] | None = None) -> tuple[int, Any]:
        body = payload or {}
        if method == "GET" and path == "/api/v1/health":
            return HTTPStatus.OK, {
                "status": "ok",
                "mock_mode": is_mock_mode(),
                "langfuse_enabled": self.telemetry.enabled,
                "playbooks_loaded": len(self.store.list_playbooks()),
            }
        if method == "GET" and path == "/api/v1/playbooks":
            return HTTPStatus.OK, {"playbooks": self.store.list_playbooks()}
        if method == "POST" and path == "/api/v1/notice":
            return HTTPStatus.OK, self.recall.evaluate_notice(body)
        if method == "POST" and path == "/api/v1/execute":
            return HTTPStatus.OK, self.executor.execute(body)
        if method == "POST" and path == "/api/v1/confirm-send":
            return HTTPStatus.OK, self.executor.confirm_send(body)
        if method == "POST" and path == "/api/v1/undo":
            return HTTPStatus.OK, self.executor.undo(body)
        return HTTPStatus.NOT_FOUND, {"error": f"Unknown route: {method} {path}"}


def create_server(host: str = "127.0.0.1", port: int | None = None) -> ThreadingHTTPServer:
    base_port = int(os.environ.get("API_PORT", "8000"))
    offset = int(os.environ.get("PORT_OFFSET", "0"))
    listen_port = port if port is not None else base_port + offset
    app = PipApp()

    class Handler(BaseHTTPRequestHandler):
        def _send_json(self, status: int, data: Any) -> None:
            raw = json.dumps(data).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Access-Control-Allow-Origin", "*")
            self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.end_headers()
            self.wfile.write(raw)

        def do_OPTIONS(self) -> None:  # noqa: N802
            self._send_json(HTTPStatus.OK, {"ok": True})

        def do_GET(self) -> None:  # noqa: N802
            status, data = app.handle("GET", self.path.split("?", 1)[0])
            self._send_json(status, data)

        def do_POST(self) -> None:  # noqa: N802
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length) if length > 0 else b"{}"
            try:
                payload = json.loads(raw.decode("utf-8"))
            except json.JSONDecodeError:
                self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid JSON body"})
                return
            status, data = app.handle("POST", self.path.split("?", 1)[0], payload)
            self._send_json(status, data)

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

    return ThreadingHTTPServer((host, listen_port), Handler)


if __name__ == "__main__":
    srv = create_server()
    host, port = srv.server_address
    print(f"Pip API listening on http://{host}:{port} (MOCK_MODE={is_mock_mode()})")
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
