"""Trace the Swift table trial. Only --publish-fictional permits network export."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

from backend.telemetry.langfuse_client import TelemetryClient, _otel_trace_id

ENVIRONMENT = "etc-fictional"
CASES = {
    "corrected": "A correction needs fresh approval",
    "reordered": "A different example changes the column order",
    "ambiguous": "Two possible columns",
    "mismatch": "A cell changes during read-back",
    "stopped": "Stop after one verified row",
    "edited": "A later edit blocks Undo",
}
# Only fields emitted by the fictional trial can leave this process.
STEPS = {
    "offered": ("Matched a unique column order", {"examples", "sourceColumns", "rows"}),
    "revised": ("Revised the proposal", {"changedColumns", "removedRows", "rows"}),
    "approvalBlocked": ("Blocked the previous approval", set()),
    "approved": ("Accepted approval", {"rows"}),
    "verified": ("Verified the saved row", {"row"}),
    "finished": ("Verified the full batch", {"verified"}),
    "readbackMismatch": ("Read-back differed from the approved row", {"row"}),
    "stopped": ("Stopped on request", {"verified"}),
    "undone": ("Verified Undo", {"rows"}),
    "undoRefused": ("Refused Undo", set()),
    "ambiguousColumns": ("Waited for a clearer example", set()),
}


def run_swift() -> str:
    root = Path(__file__).resolve().parents[2] / "desktop-native"
    sources = ["Feed", "FeedClient", "PillMachine", "Steering", "TableMemory", "TableTransfer"]
    flags = ["-swift-version", "5", "-warnings-as-errors", "-parse-as-library"]
    if sys.platform.startswith("linux"):
        flags += ["-Xfrontend", "-import-module", "-Xfrontend", "FoundationNetworking"]
    # Do not pass backend credentials to the compiler or the Swift trial.
    env = {k: v for k, v in os.environ.items() if not k.startswith("LANGFUSE_")}
    with tempfile.TemporaryDirectory() as tmp:
        binary = Path(tmp) / "DecisionCheck"
        subprocess.run(["swiftc", *flags, *(f"Sources/PipCore/{s}.swift" for s in sources),
                        "Tests/DecisionCheck.swift", "-o", binary], cwd=root, env=env, check=True)
        return subprocess.run([binary], check=True, stdout=subprocess.PIPE, text=True,
                              env=dict(env, ETC_TRACE_TABLES="1")).stdout


def parse(output: str) -> dict:
    trials = {}
    case = None
    sessions = {}
    for line in output.splitlines():
        if line.startswith("trial "):
            case = line[6:]
            if case not in CASES or case in trials:
                raise ValueError("Unexpected or duplicate trial")
            trials[case] = []
            continue
        prefix, session, ms, data = line.split(" ", 3)
        if prefix != "etc.table" or not case or not ms.isdigit() or len(ms) != 13:
            raise ValueError("Invalid trace line")
        if sessions.setdefault(case, session) != session:
            raise ValueError("Mixed table runs")
        (step, fields), = json.loads(data).items()
        if step not in STEPS or not isinstance(fields, dict) or fields.keys() != STEPS[step][1]:
            raise ValueError("Unexpected decision fields")
        for key, value in fields.items():
            items = value if key.endswith("Columns") else [value]
            if not isinstance(items, list) or not 1 <= len(items) <= 4 or any(
                type(n) is not int or not 0 <= n <= 4 for n in items
            ):
                raise ValueError("Expected bounded counts or column positions")
        trials[case].append((int(ms), step, fields))
    if trials.keys() != CASES.keys() or len(set(sessions.values())) != len(CASES):
        raise ValueError("Incomplete Swift trial")
    return trials


def scores(case, events):
    names = [name for _, name, _ in events]
    if case == "ambiguous":
        return {"etc_quiet_on_ambiguity": int(names == ["ambiguousColumns"])}
    result = {
        "etc_rows_approved": sum(v["rows"] for _, n, v in events if n == "approved"),
        "etc_rows_verified": names.count("verified"),
        "etc_rows_undone": sum(v["rows"] for _, n, v in events if n == "undone"),
        "etc_readback_mismatch": int("readbackMismatch" in names),
    }
    if case == "corrected":
        result["etc_stale_approval_blocked"] = int(names[:4] == [
            "offered", "revised", "approvalBlocked", "approved"
        ])
    return result


def publish(client: TelemetryClient, trials: dict) -> None:
    if not client.enabled:
        raise SystemExit("Export disabled. Check MOCK_MODE, PIP_EXECUTOR and Langfuse credentials.")
    session = "etc-trial-" + uuid.uuid4().hex[:12]
    for case, events in trials.items():
        metrics = scores(case, events)
        tid = client.record_span(
            "Etc. / " + CASES[case], {"fixture": case, "source": "Swift TableBatch / fictional files"},
            input={"scenario": CASES[case]}, output=metrics, session_id=session,
            start_ms=events[0][0], end_ms=events[-1][0],
        )
        for order, (ms, step, fields) in enumerate(events, 1):
            client.record_span(f"{order:02} {STEPS[step][0]}", {"decision": step},
                               trace_id=tid, output=fields, start_ms=ms, end_ms=ms)
        for name, value in metrics.items():
            client.record_score(tid, name, value)
        print(case, _otel_trace_id(tid))
    client.flush(timeout=20)
    if client.send_errors:
        raise SystemExit("Langfuse reported an export failure. Check the session before retrying.")
    print("Check Langfuse session", session, "in", ENVIRONMENT)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--publish-fictional", action="store_true")
    args = parser.parse_args()
    trials = parse(run_swift())
    for case, events in trials.items():
        print(case, " -> ".join(name for _, name, _ in events))
    if args.publish_fictional:
        publish(TelemetryClient(environment=ENVIRONMENT), trials)


if __name__ == "__main__":
    main()
