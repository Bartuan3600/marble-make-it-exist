"""Private stdio adapter. Only the Electron parent owns a listening socket."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import sys
import threading

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from backend.api.server import PipApp

# The browser adapter uses Playwright's own driver and Chrome channel. Keep
# optional executables (including Docker) off the health probe's search path.
os.environ["PATH"] = os.path.join(os.environ["SystemRoot"], "System32") if os.name == "nt" else "/usr/bin:/bin"
app = PipApp()
status, health = app.handle("GET", "/api/v1/health")
if health["capabilities"]["executor_mode"] == "browser" and health["capabilities"]["browser"]["browser_ready"]:
    # The shared capability probe checks package presence. A partial install
    # can still be missing a required driver dependency.
    try:
        import playwright.sync_api  # noqa: F401
    except (ImportError, OSError):
        health["capabilities"]["browser"]["browser_ready"] = False
print(json.dumps({"ready": True, "status": status, "body": health}), flush=True)
output = threading.Lock()


def respond(call):
    try:
        method = "GET" if call["path"].startswith("/api/v1/runs/") else "POST"
        status, body = app.handle(method, call["path"], call.get("body"))
        result = {"id": call["id"], "status": int(status), "body": body}
    except Exception:
        result = {"id": call["id"], "status": 500}
    with output:
        print(json.dumps(result), flush=True)


# Only execute can hold Playwright. Keep the reader free to deliver /cancel
# while a slow action is between controls. EOF also covers parent shutdown.
with ThreadPoolExecutor(max_workers=1) as actions:
    running = None
    for line in sys.stdin:
        call = json.loads(line)
        if call["path"] == "/api/v1/execute":
            running = call["body"]["proposal_id"]
            actions.submit(respond, call)
        else:
            respond(call)
    if running:
        app.handle("POST", "/api/v1/cancel", {"proposal_id": running})
