"""Opt-in, private stdio. One poll per parent request. EOF stops immediately."""
import json
import os
from pathlib import Path
import sys

from backend.watch.windows import NOTICE, NativeReader, WindowsWatch, allowed_apps


def run(stream, send, reader_factory=NativeReader):
    # The allow-list arrives over a private pipe, never the process command line.
    config = json.loads(stream.readline(2048))
    apps = config["apps"]
    if config.get("consent") is not True or not allowed_apps(apps):
        raise ValueError()
    os.environ.update(MOCK_MODE="true", PIP_DB_PATH=":memory:")
    from backend.api.server import PipApp

    app = PipApp()
    status, health = app.handle("GET", "/api/v1/health")
    if status != 200 or not health["mock_mode"] or health["langfuse_enabled"]:
        raise RuntimeError()

    def post(event):
        # A separate, session-only PipApp. No raw text, title, offer, ID or
        # executable action ever crosses the pipe to the UI or the practice API.
        status, result = app.handle("POST", NOTICE, event)
        if status != 200:
            raise RuntimeError()
        return result

    watch = WindowsWatch(apps, reader_factory(Path(__file__).with_name("Pip.UIA.exe")), post)
    send("ready")
    while stream.readline(16) == "poll\n":
        send(watch.tick() or "idle")


def offline(event, args):
    if event in {"socket.connect", "socket.bind", "socket.sendto", "socket.getaddrinfo"}:
        raise PermissionError("Watch uses the in-memory service only.")


if __name__ == "__main__":
    sys.addaudithook(offline)
    try:
        run(sys.stdin, lambda message: print(message, flush=True))
    except Exception:
        sys.exit(1)
