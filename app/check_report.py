# /// script
# requires-python = ">=3.10"
# dependencies = ["playwright==1.59.0"]
# ///
"""Standalone read-only transfer test. Keep new workflows out of the shared API until reviewed."""

import argparse
import json
import re
import sys
from pathlib import Path
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from backend.executor.browser_adapter import BrowserDesktop
from backend.executor.cua_adapter import CuaDesktop
from backend.executor.desk import act_on_screen, read_screen, shared_sequence

# WONDERBREAD, task 0, tkukurin/wonderbread (CC BY 4.0). See app/README.md.
# Only these locally defined targets can be exercised, never downloaded code or URLs.
SOURCE = (
    "https://datasets-server.huggingface.co/rows?"
    "dataset=tkukurin%2Fwonderbread&config=default&split=train&offset=0&length=4"
)
LABELS = {
    "reports": "Reports",
    "bestsellers": "Bestsellers",
    "period": "Period",
    "year": "Year",
    "start": "From",
    "end": "To",
    "show": "Show Report",
}
# Compact local snapshot of the normalized, first-occurrence control names.
# The demonstrations use 2022 and include both typing and calendar selection.
EXAMPLES = {
    "0 @ 2023-12-25-15-10-58": "reports bestsellers period year start end show",
    "0 @ 2023-12-25-16-43-12": "reports bestsellers period year start end show",
    "0 @ 2024-01-05-01-55-35": "reports bestsellers period year start end show",
    "0 @ 2024-01-08-14-57-29": "reports bestsellers period year start end show",
}
SALES = {
    2024: {"Desk lamp": 124, "Desk mat": 87, "Book stand": 42},
    2025: {"Desk lamp": 99, "Desk mat": 159, "Book stand": 93},
    2026: {"Desk lamp": 93, "Desk mat": 114, "Book stand": 168},
}


def controls(sop):
    names = {label.casefold(): key for key, label in LABELS.items()}
    terms = re.findall(r"""["'“]([^"“”'\n]+)["'”]""", sop.casefold())
    return list(dict.fromkeys(names[t] for t in terms if t in names))


def demonstrated_steps(sop, events):
    """Keep control identities only. Check clicks against the accompanying procedure."""
    plan = controls(sop)
    clicks = []
    for event in events:
        action = event["data"]
        if event["type"] != "action" or action.get("type") != "mouseup":
            continue
        el = (action.get("element_attributes") or {}).get("element") or {}
        path = el.get("xpath") or ""
        text = (el.get("text") or "").strip().casefold()
        if text in ("reports", "bestsellers", "show report"):
            clicks.append("show" if text == "show report" else text)
        elif "sales_report_period_type" in path:
            # The second click chooses the unit named in the written SOP.
            clicks.append("year" if clicks[-1:] == ["period"] else "period")
        elif "sales_report_from" in path or path.endswith("/fieldset[1]/div[3]/div[1]/button[1]"):
            clicks.append("start")
        elif "sales_report_to" in path or path.endswith("/fieldset[1]/div[4]/div[1]/button[1]"):
            clicks.append("end")
    return clicks if clicks == plan else []


def load_plan(public=False):
    if public:
        with urlopen(SOURCE, timeout=30) as response:
            rows = json.loads(response.read(16 * 1024 * 1024))["rows"]
        examples = {}
        for record in rows:
            row = record["row"]
            key = row["workflow_id"]
            if row["task_id"] == 0 and row["site"] == "shopping_admin" and key in EXAMPLES:
                examples[key] = demonstrated_steps(row["sop"], json.loads(row["trace"]))
        if set(examples) != set(EXAMPLES):
            raise RuntimeError("The public examples changed. Check the source before replaying.")
    else:
        examples = {key: steps.split() for key, steps in EXAMPLES.items()}
    return shared_sequence(examples.values(), LABELS)


def run_report(desktop, year, order):
    html = Path(__file__).with_name("report.html").read_text("utf-8")
    desktop.open(html.replace("/*SALES*/ {}", json.dumps(SALES)))
    values = {"start": f"01/01/{year}", "end": f"12/31/{year}"}
    for control in order:
        state = read_screen(desktop, lambda s, key=control: key in s["controls"])
        if control == "show" and state["dates"] != values:
            raise RuntimeError("The visible date range changed.")
        act_on_screen(
            desktop,
            state,
            control,
            LABELS[control],
            lambda label, *_: print("  " + label, flush=True),
            lambda: None,
            values.get(control),
        )
        if control in values:
            read_screen(desktop, lambda s, key=control: s["dates"][key] == values[key])
    result = read_screen(desktop, lambda s: bool(s.get("receipt")))["receipt"]
    top = max(SALES[year], key=SALES[year].get)
    if result != f"{year} · {top} · {SALES[year][top]} units":
        raise RuntimeError("The report on screen did not match the practice data.")
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--public",
        action="store_true",
        help="Read four public SOPs and traces from Hugging Face",
    )
    parser.add_argument("--year", type=int, choices=sorted(SALES), default=2025)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--watch", action="store_true", help="Show the isolated Chrome session")
    mode.add_argument(
        "--cua",
        action="store_true",
        help="Use the local Docker desktop instead of Chrome",
    )
    args = parser.parse_args()
    order, support = load_plan(args.public)
    source = "public traces and SOPs" if args.public else "local summaries"
    print(
        f"WONDERBREAD · {support} matching {source} · fictional {args.year} sales",
        flush=True,
    )
    with CuaDesktop() if args.cua else BrowserDesktop(watch=args.watch) as desktop:
        print("Verified", run_report(desktop, args.year, order), flush=True)
        if args.watch:
            input("Press Enter to close the practice report. ")


if __name__ == "__main__":
    main()
