"""python3 -m backend.erp: opens the practice ERP and posts the rows Eti checked last, after one yes.

  --sample   the four fictional statements of the film, instead of Eti's last run
  --runs F   another table-runs.json
  --no-open  do not open the browser
"""
from __future__ import annotations

import argparse
import sys
import threading
import webbrowser
from pathlib import Path

from .poster import HttpERP, Poster, Result
from .runs import RUNS, SAMPLE, commission_rows, load
from .server import start


def main() -> int:
    parser = argparse.ArgumentParser(prog="python3 -m backend.erp", description=(__doc__ or "").splitlines()[0])
    parser.add_argument("--sample", action="store_true")
    parser.add_argument("--runs", type=Path, default=RUNS)
    parser.add_argument("--no-open", action="store_true")
    parser.add_argument("--pace", type=float, default=0.35)
    args = parser.parse_args()

    rows = SAMPLE if args.sample else commission_rows(load(args.runs))
    if not rows:
        print("Eti has no finished commission run yet. Let it fill a commission log first, or use --sample.")
        return 1
    server = start()
    url = f"http://127.0.0.1:{server.server_address[1]}"
    poster = Poster(HttpERP(url), pace=args.pace, tell=lambda line: print("  " + line))
    print(f"Practice ERP: {url}")
    if not args.no_open:
        webbrowser.open(url)

    try:
        plan = poster.plan(rows)
        print("\nEti will post" + (" (sample rows)" if args.sample else " (rows it filled and checked in your log)") + ":")
        for line in plan.lines:
            print("  {statement}  {partner}  {period}  EUR {amount}".format(**line.values))
        for name, why in plan.left_out:
            print(f"  Left for you: {name}, {why}")
        if not plan.lines or input("\nType yes to post, anything else to leave it: ").strip().lower() != "yes":
            print("Nothing was posted.")
            return 0
        print("Press Control-C to stop.")
        result = _run(poster, plan)
        print(result.message)
        if any(line.state == "posted" for line in result.lines) and \
                input("\nType undo to reverse them, or press Return to keep them: ").strip().lower() == "undo":
            print(poster.undo(result).message)
        input("Press Return to close the practice ERP. ")
    except (EOFError, KeyboardInterrupt):
        print()
    finally:
        server.shutdown()
        server.server_close()
    return 0


def _run(poster: Poster, plan) -> Result:  # type: ignore[no-untyped-def]
    out = []
    worker = threading.Thread(target=lambda: out.append(poster.run(plan, approved=plan.id)))
    worker.start()
    while worker.is_alive():
        try:
            worker.join(0.1)
        except KeyboardInterrupt:
            poster.stop()
    return out[0]


if __name__ == "__main__":
    sys.exit(main())
