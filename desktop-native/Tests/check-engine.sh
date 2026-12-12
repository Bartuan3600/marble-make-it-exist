#!/bin/sh
# Exercise engine.sh without downloading or executing a Mac binary.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
if ETC_RELEASE=1 ETC_SYSTEM_PYTHON=1 sh "$here/engine.sh" "$work/release" 2>"$work/error"; then
    echo "A release silently accepted system Python." >&2
    exit 1
fi
grep -q 'require bundled Python' "$work/error"
res="$work/Etc. Test.app/Contents/Resources"
ETC_RELEASE='' ETC_SYSTEM_PYTHON=1 sh "$here/engine.sh" "$res" 2>"$work/log" || { cat "$work/log"; exit 1; }
cd "$work"
"${PYTHON:-python3}" -I -S -B - "$res/engine" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
sys.path.insert(0, str(root))
from backend.api import server
from backend.watch import cli

for helper in (server, cli):
    Path(helper.__file__).resolve().relative_to(root)
for folder in ("data", "app"):
    assert (root / "docs/marble-reference/upstream" / folder).is_dir()
assert not (root / "backend/tests").exists()
assert not list(root.rglob(".env"))
assert not list(root.rglob("__pycache__"))
print("Both local helpers import outside the repo with isolated host Python.")
PY
cd "$here"
