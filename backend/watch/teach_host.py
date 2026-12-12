"""Local Teach Eti process. One explicitly requested operation, one JSON stream."""
from __future__ import annotations

import json
import os
import select
import sys
import tempfile
from pathlib import Path
from uuid import uuid4

from backend.watch.teach_mac import record


def emit(**event):
    print(json.dumps(event), flush=True)


def capture(root, apps, read, send=emit, recorder=record):
    if not apps or any(not isinstance(a, str) or not a.strip() for a in apps):
        raise ValueError("Choose the apps to record first.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = None

    def stop():
        nonlocal name
        command = read()
        if command is None:
            return False
        name = command.get("save", "").strip()[:100]
        return True

    def update(session):
        if session["isRecording"]:
            send(session=session)

    with tempfile.TemporaryDirectory(dir=root) as temp:
        path = Path(temp) / "capture"
        try:
            recorder(path, apps, 120, stop, on_session=update)
        except ValueError:
            if name == "":
                return
            raise
        if not name:
            if name is None:
                raise ValueError("Recording limit reached. Record a shorter routine and save before two minutes.")
            return
        (path / "name.txt").write_text(name, encoding="utf-8")
        path.rename(root / uuid4().hex)
        send(saved=name)


def read_command():
    if not select.select([sys.stdin], [], [], 0)[0]:
        return None
    line = sys.stdin.readline()
    return json.loads(line) if line else {}  # parent closed the pipe


def main():
    os.umask(0o077)
    request = json.loads(sys.argv[1])
    if request["action"] == "record":
        capture(Path(request["root"]), request["apps"], read_command)
    else:
        from backend.watch.teach_kit import plan, write_document

        item = plan(request["files"], request["case"], Path(request["root"]))
        if request["action"] == "plan":
            emit(plan=item)
        elif request["action"] == "run" and request["digest"] == item["digest"]:
            path = write_document(item, Path(request["root"]))
            emit(output=str(path))
        else:
            raise ValueError("Selection changed. Review the files again.")


if __name__ == "__main__":
    try:
        main()
    except PermissionError:
        emit(error="Check Accessibility, Input Monitoring, Screen Recording and folder permissions.")
    except ImportError:
        emit(error="The recorder needs the Mac bridges included in the packaged app.")
    except (ValueError, RuntimeError) as error:
        emit(error=str(error))
    except Exception:
        emit(error="Could not process the selection. Check the original demo files and try again.")
