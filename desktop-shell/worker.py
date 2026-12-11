"""Private stdio adapter. Only the Electron parent owns a listening socket."""
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from backend.api.server import PipApp

app = PipApp()
_, health = app.handle("GET", "/api/v1/health")
if not health.get("mock_mode") or health.get("langfuse_enabled"):
    raise RuntimeError("The practice desk requires an offline backend")
print(json.dumps({"ready": True}), flush=True)

# Parent shutdown/crash closes stdin. There is no daemon, saved DB or port to clean up.
for line in sys.stdin:
    call = json.loads(line)
    try:
        status, body = app.handle("POST", call["path"], call["body"])
        result = {"id": call["id"], "status": int(status), "body": body}
    except Exception:
        result = {"id": call["id"], "status": 500}
    print(json.dumps(result), flush=True)
