#!/usr/bin/env python3
"""One-command local launcher for Pip (MOCK_MODE=true default)."""
from __future__ import annotations

import functools
import os
import sys
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from backend.api.server import create_server  # noqa: E402


def main() -> None:
    os.environ.setdefault("MOCK_MODE", "true")
    offset = int(os.environ.get("PORT_OFFSET", "0"))
    api_port = int(os.environ.get("API_PORT", "8000")) + offset
    web_port = int(os.environ.get("WEB_PORT", "3000")) + offset

    api_srv = create_server("127.0.0.1", api_port)
    static_handler = functools.partial(SimpleHTTPRequestHandler, directory=str(REPO_ROOT))
    web_srv = ThreadingHTTPServer(("127.0.0.1", web_port), static_handler)

    api_thread = threading.Thread(target=api_srv.serve_forever, daemon=True)
    api_thread.start()

    print(f"Pip API:          http://127.0.0.1:{api_port}/api/v1/health (MOCK_MODE={os.environ['MOCK_MODE']})")
    print(f"Pip Pill Preview: http://127.0.0.1:{web_port}/desktop/pill-preview.html")
    print(f"Invoice Desk:     http://127.0.0.1:{web_port}/docs/marble-reference/upstream/app/index.html")
    print("Press Ctrl+C to stop.")
    try:
        web_srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        web_srv.server_close()
        api_srv.shutdown()
        api_srv.server_close()


if __name__ == "__main__":
    main()
