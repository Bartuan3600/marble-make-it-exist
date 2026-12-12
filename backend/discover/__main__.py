"""python3 -m backend.discover: looks at what Eti kept on this Mac and asks "Is this your work?".

  --sample       a made-up quarter of an office worker, nothing from this Mac
  --folder F     another folder with table-runs.json and habits.json
  --log F        a step log (one JSON object per line)
"""
from __future__ import annotations

import argparse
import sys
from datetime import date
from pathlib import Path

from .book import Book
from .find import find
from .sample import quarter
from .steps import PIP, history, read_log, split


def main() -> int:
    parser = argparse.ArgumentParser(prog="python3 -m backend.discover", description=(__doc__ or "").splitlines()[0])
    parser.add_argument("--sample", action="store_true")
    parser.add_argument("--folder", type=Path, default=PIP)
    parser.add_argument("--log", type=Path)
    args = parser.parse_args()

    if args.sample:
        episodes = split(read_log(quarter()))
    elif args.log:
        episodes = split(read_log(args.log.read_text("utf-8").splitlines()))
    else:
        episodes = history(args.folder)
    found = find(episodes)
    print(f"Looked at {len(episodes)} pieces of work" + (" (made-up sample)" if args.sample else "") +
          f", {len(found)} of them repeat." if found else
          f"Looked at {len(episodes)} pieces of work. Nothing repeats on three different days yet.")
    book = None if args.sample else Book(args.folder / "discovered.json")
    for proposal in book.open(found, date.today()) if book else found:
        print(f"\nIs this your work?\n  {proposal.title}\n  {' → '.join(proposal.apps)}"
              f"\n  {proposal.reason}. Fills {', '.join(proposal.fills)}.")
        if book and sys.stdin.isatty():
            said = input("  Type yes or no, Return to decide later: ").strip().lower()
            if said in ("yes", "no"):
                book.answer(proposal, said == "yes", date.today())
    print("\nAn answer is only noted. Eti still shows its plan and waits for a yes before it writes anything.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (EOFError, KeyboardInterrupt):
        print()
