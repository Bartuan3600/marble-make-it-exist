"""Serve the checked-in practice page byte-for-byte, plus the team's local mock API."""
from contextlib import contextmanager, ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import sys
import threading
import time

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
HOST = "127.0.0.1"
WEB_PORT = int(os.getenv("PIP_DESK_PORT", "43170"))
API_PORT = int(os.getenv("PIP_API_PORT", "43171"))
DESK_PATH = "/docs/marble-reference/upstream/app/index.html"
URL = f"http://{HOST}:{WEB_PORT}{DESK_PATH}"
for var in list(os.environ):
    if var.startswith(("LANGFUSE_", "OPENAI_")):
        del os.environ[var]
os.environ.update(MOCK_MODE="true", PIP_DB_PATH=":memory:", PIP_DIARY_PATH=":memory:",
                  PIP_TODAY="2026-12-07", PORT_OFFSET="0",
                  WEB_PORT=str(WEB_PORT), API_PORT=str(API_PORT))


class Desk(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != DESK_PATH:
            return self.send_error(404)
        data = (ROOT / DESK_PATH[1:]).read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


@contextmanager
def serve(server):
    with server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield server
        finally:
            server.shutdown()
            thread.join(timeout=3)


@contextmanager
def demo(offline=False):
    from backend.api.server import create_server
    with ExitStack() as stack:
        stack.enter_context(serve(ThreadingHTTPServer((HOST, WEB_PORT), Desk)))
        if not offline:
            stack.enter_context(serve(create_server(HOST, API_PORT)))
        yield


if __name__ == "__main__":
    try:
        with demo():
            print("Synthetic practice desk · loopback mock API · Ctrl+C to stop", flush=True)
            print(URL, flush=True)
            while True:
                time.sleep(3600)
    except KeyboardInterrupt:
        pass
