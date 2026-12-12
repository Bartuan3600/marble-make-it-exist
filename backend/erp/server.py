"""The practice ERP as a page on this Mac (127.0.0.1). Type into it yourself or watch Eti do it: there is one form."""
from __future__ import annotations

import json
import threading
from dataclasses import asdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Optional

from .ledger import Ledger, LedgerError

PAGE = (Path(__file__).parent / "page.html")


class _Handler(BaseHTTPRequestHandler):
    ledger: Ledger
    server_version = "PracticeERP"

    def log_message(self, *_: Any) -> None:
        pass

    def _send(self, status: int, body: bytes, kind: str = "application/json") -> None:
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.end_headers()
        self.wfile.write(body)

    def _json(self, status: int, value: Any) -> None:
        self._send(status, json.dumps(value).encode())

    def _ours(self) -> bool:
        """Another website must not reach this page: right host, and no foreign origin."""
        port = self.server.server_address[1]
        here = {f"127.0.0.1:{port}", f"localhost:{port}"}
        origin = self.headers.get("Origin")
        return self.headers.get("Host") in here and (origin is None or origin in {"http://" + h for h in here})

    def do_GET(self) -> None:
        if not self._ours():
            return self._json(403, {"error": "Not from here."})
        if self.path == "/":
            return self._send(200, PAGE.read_bytes(), "text/html")
        if self.path == "/api/state":
            return self._json(200, self.ledger.state())
        self._json(404, {"error": "Not found."})

    def do_POST(self) -> None:
        if not self._ours() or self.headers.get_content_type() != "application/json":
            return self._json(403, {"error": "Not from here."})
        try:
            length = int(self.headers.get("Content-Length") or 0)
            if not 0 <= length <= 4096:
                raise ValueError
            body = json.loads(self.rfile.read(length) or b"{}")
            if not isinstance(body, dict):
                raise ValueError
            if self.path == "/api/type":
                out: Any = self.ledger.type(str(body.get("field")), body.get("text"))  # type: ignore[arg-type]
            elif self.path == "/api/clear":
                out = self.ledger.clear() or {}
            elif self.path == "/api/post":
                out = asdict(self.ledger.post())
            elif self.path == "/api/reverse":
                out = asdict(self.ledger.reverse(int(body.get("number", 0))))
            else:
                return self._json(404, {"error": "Not found."})
        except LedgerError as error:
            return self._json(409, {"error": str(error)})
        except (ValueError, TypeError):
            return self._json(400, {"error": "This request is not clear."})
        self._json(200, out)


def start(port: int = 0, ledger: Optional[Ledger] = None) -> ThreadingHTTPServer:
    """Serves in the background. `port` 0 takes a free one."""
    handler = type("Handler", (_Handler,), {"ledger": ledger or Ledger()})
    server = ThreadingHTTPServer(("127.0.0.1", port), handler)
    server.daemon_threads = True
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server
