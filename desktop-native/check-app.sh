#!/bin/sh
# Starts the engine inside a built Etc.app from another folder, with an empty environment, and asks it one
# fictional question. Opens no window and reads nothing on screen.
#   sh desktop-native/check-app.sh [path/to/Etc.app]
set -eu

here=$(cd "$(dirname "$0")" && pwd)
app=${1:-"$here/dist/Etc.app"}
work=$(mktemp -d)
pid=""
trap 'if [ -n "$pid" ]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi; rm -rf "$work"' EXIT
ditto "$app" "$work/Etc.app"   # away from the repo
res="$work/Etc.app/Contents/Resources"
python="$res/python/bin/python3"
[ -x "$python" ] || { echo "check-app.sh: no Python inside this app." >&2; exit 1; }
port=$("$python" -I -B -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')

export PYTHONDONTWRITEBYTECODE=1
cd /
if [ -f "$res/engine/backend/watch/teach_mac.py" ] || [ -f "$res/engine/backend/executor/mac_driver.py" ] || \
    [ -f "$res/engine/backend/watch/confidence.py" ]; then
    env -i HOME="$work" "$python" -I -B -c 'from AppKit import NSWorkspace
from ApplicationServices import AXUIElementCreateApplication
from CoreFoundation import CFRunLoopGetCurrent
from Quartz import CGEventTapCreate, CGEventCreateScrollWheelEvent2'
fi
env -i HOME="$work" PATH=/usr/bin:/bin PYTHONPATH="$res/engine" PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 MOCK_MODE=true \
    API_PORT="$port" PIP_TODAY=2026-12-07 PIP_DIARY_PATH="$work/diary.sqlite" PIP_LEARNED_PATH="$work/learned.json" \
    "$python" -m backend.api.server >"$work/log" 2>&1 &
pid=$!
if ! "$python" -I -B - "$port" <<'P'
import json, sys, time, urllib.request
url = "http://127.0.0.1:%s/api/v1/notice" % sys.argv[1]
event = {"session_id": "check", "surface": "browser", "workflow_hint": "invoice-follow-up", "case_id": "INV-204",
         "case_title": "Fern Workshop", "visible_text": "We will pay on 11 December.", "idle_ms": 900,
         "user_typing": False, "reply_visible": True}
for _ in range(60):
    try:
        request = urllib.request.Request(url, json.dumps(event).encode(), {"Content-Type": "application/json"})
        day = json.load(urllib.request.urlopen(request, timeout=2))["ghost_fields"][0]["value"]
        sys.exit(0 if day == "2026-12-14" else "wrong answer: " + day)
    except OSError:
        time.sleep(0.25)
sys.exit("the engine did not answer")
P
then
    cat "$work/log" >&2
    exit 1
fi
env -i HOME="$work" PYTHONPATH="$res/engine" PYTHONDONTWRITEBYTECODE=1 PYTHONNOUSERSITE=1 "$python" -m backend.watch --check >/dev/null
codesign --verify --deep --strict "$work/Etc.app"   # running it changed nothing inside the app
echo "check-app.sh: Etc.app runs on its own."
