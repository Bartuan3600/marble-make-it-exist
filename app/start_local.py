#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["openai-agents==0.27.0", "playwright==1.59.0"]
# ///
"""Start Pip's local practice desk and the shared API."""

import argparse
import os
import sys
import threading
import webbrowser
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from backend.api.server import PipApp, create_server


def load_config(root=None):
    """Read the team's simple KEY=value files. No expansion or shell execution."""
    root = root or Path(__file__).resolve().parents[1]
    allowed = {
        "API_PORT",
        "WEB_PORT",
        "PORT_OFFSET",
        "MOCK_MODE",
        "OPENAI_API_KEY",
        "OPENAI_MODEL",
        "OPENAI_CUA_MODEL",
        "LANGFUSE_PUBLIC_KEY",
        "LANGFUSE_SECRET_KEY",
        "LANGFUSE_HOST",
    }
    for name in (".env.local", ".env"):
        path = root / name
        if not path.is_file():
            continue
        for line in path.read_text(encoding="utf-8-sig").splitlines():
            key, _, value = line.partition("=")
            key, value = key.strip(), value.strip()
            if key not in allowed or not value:
                continue
            if len(value) > 1 and value[0] == value[-1] and value[0] in ("'", '"'):
                value = value[1:-1]
            if key == "OPENAI_API_KEY" and os.getenv("OPENAI_BASE_URL", "").rstrip("/") not in (
                "",
                "https://api.openai.com/v1",
            ):
                # Never attach the saved OpenAI key to an unrelated model endpoint.
                continue
            os.environ.setdefault(key, value)


def main():
    load_config()
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument(
        "--live", action="store_true", help="Cua desktop, with OpenAI vision when configured"
    )
    modes.add_argument("--browser", action="store_true", help="Playwright and installed Chrome")
    parser.add_argument("--cold", action="store_true", help="Only start Docker after approval")
    parser.add_argument("--open", action="store_true", help="Open the desk in your browser")
    args = parser.parse_args()
    if args.live or args.browser:
        os.environ["MOCK_MODE"] = "false"
        os.environ["PIP_EXECUTOR"] = "browser" if args.browser else "cua"
    if args.browser:
        # This path is an on-device Chrome replay, even on a laptop with a saved key.
        os.environ.pop("OPENAI_API_KEY", None)
        os.environ.pop("OPENAI_BASE_URL", None)

    app = PipApp()
    port = int(os.getenv("WEB_PORT", "3000")) + int(os.getenv("PORT_OFFSET", "0"))
    with create_server(app=app) as api, create_server(port=port, app=app, web=True) as web:
        url = f"http://127.0.0.1:{web.server_port}/"
        print(f"Pip practice desk  {url}  ({app.executor.mode})")
        print(f"Shared API         http://127.0.0.1:{api.server_port}/api/v1/health")
        if app.executor.mode == "cua" and os.getenv("OPENAI_API_KEY"):
            print("Live mode sends synthetic replies and, with the SDK, desk screenshots to OpenAI.")
        print("Use fictional data only. Ctrl+C stops both servers.", flush=True)
        worker = threading.Thread(target=api.serve_forever, daemon=True)
        worker.start()
        try:
            if args.live and not args.cold:
                app.executor.prepare_live()
            if args.open:
                webbrowser.open(url)
            web.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            app.executor.close()
            api.shutdown()
            worker.join()
            app.telemetry.flush()


if __name__ == "__main__":
    main()
