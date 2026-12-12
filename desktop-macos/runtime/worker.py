"""Pip's private stdio entry points. Never open a socket or load a user profile."""
import json
import os
from pathlib import Path
import runpy
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))


def offline(event, args):
    if event in {"socket.connect", "socket.bind", "socket.sendto", "socket.getaddrinfo"}:
        raise PermissionError("Offline only")


def emit(result):
    print(json.dumps(result), flush=True)


def check():
    from backend.watch.cli import main
    lines = []
    code = main(["--check"], env={}, log=lines.append)
    # Do not expose the launch path, process id or full report to a renderer.
    states = {k: v.strip() == "usable" for k, _, v in (line.partition(":") for line in lines)}
    emit({"checked": code == 0 and {"Accessibility", "Screen Recording"} <= states.keys(),
          "accessibility": states.get("Accessibility", False),
          "screen": states.get("Screen Recording", False)})


def main():
    sys.addaudithook(offline)
    os.environ.update(MOCK_MODE="true", PIP_DB_PATH=":memory:", PIP_LEARNED_PATH=":memory:",
                      PIP_DIARY_PATH=":memory:")
    mode, *args = sys.argv[1:]
    if mode == "--check" and not args:
        check()
    elif mode == "desk" and not args:
        os.environ["PIP_TODAY"] = "2026-12-07"  # Monday on the synthetic desk, independent of the Mac clock.
        runpy.run_path(str(ROOT / "desktop-shell/worker.py"), run_name="__main__")
    elif mode == "watch" and sys.platform == "darwin" and args:
        from desktop_macos.watch import make_watcher, MacReader, current_signal
        from backend.api.server import PipApp

        watcher = make_watcher(args, MacReader(), PipApp())
        emit({"ready": True})
        # The parent leases one tick at a time. EOF on a crash stops all access.
        for line in sys.stdin:
            if line != "tick\n" or not watcher.reader.accessibility_ok():
                break
            watcher.tick()
            emit({"signal": current_signal(watcher)})
    elif mode == "smoke" and not args:
        from backend.api.server import PipApp
        from backend.watch import cli
        from desktop_macos.watch import make_watcher
        app = PipApp()
        status, health = app.handle("GET", "/api/v1/health")
        if (status != 200 or not health["mock_mode"] or health["langfuse_enabled"]
                or health["playbooks_loaded"] != 2 or app.recall.card_errors):
            raise RuntimeError("Bundled Recall checks failed")
        emit({"ready": True, "mock": True, "playbooks": 2, "watch": False,
              "python": list(sys.version_info[:3])})
    else:
        raise SystemExit(2)


if __name__ == "__main__":
    main()
