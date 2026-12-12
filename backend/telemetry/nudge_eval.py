"""Does Pip speak when it should, and only then? Compare any revisions on the same replies.

Offline table (standard library only, no keys, no network):
    python3 -m backend.telemetry.nudge_eval 13c3718^1 13c3718 .

Same runs as Langfuse experiments on one dataset (needs the three LANGFUSE_* settings):
    uv run --no-project --with langfuse==5.3.0 python -m backend.telemetry.nudge_eval --publish 13c3718^1 13c3718 .

"." is the working tree. Add "+model" to let the configured OpenAI model read unclear replies,
for example ".+model" (needs OPENAI_API_KEY). Only the fictional replies in nudge_cases.json are sent.
Two error rates stay separate on purpose. One accuracy number would hide a fix that trades one for the other.
"""
from __future__ import annotations

import argparse
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from typing import Any, Optional

ROOT = Path(__file__).resolve().parents[2]
CASES = Path(__file__).with_name("nudge_cases.json")
SPLITS = ("tuning", "held_out", "blind")


# ------------------------------------------------------------------ worker
def worker(today: str) -> None:
    """Runs inside a checked-out revision. One reply per input line, one decision per output line."""
    sys.path.insert(0, os.getcwd())
    from datetime import date

    from backend.recall import llm
    from backend.recall.engine import RecallEngine
    from backend.store.playbooks import PlaybookStore
    from backend.telemetry.langfuse_client import TelemetryClient

    calls: list = []
    client = getattr(llm, "OpenAIDecisionClassifier")
    post = client._post

    def counted(self: Any, url: str, body: dict, headers: dict) -> Any:
        payload = post(self, url, body, headers)
        calls.append({"model": payload.get("model") or body.get("model"), "usage": payload.get("usage") or {}})
        return payload

    client._post = counted
    out, sys.stdout = sys.stdout, sys.stderr  # keep stray prints off the protocol
    day = date.fromisoformat(today)
    for line in sys.stdin:
        case = json.loads(line)
        calls.clear()
        telemetry = TelemetryClient()
        telemetry.enabled = False  # the runner reports; the engine under test stays local
        number = int(case["id"].rsplit("-", 1)[1]) + 7000
        engine = RecallEngine(PlaybookStore(), telemetry)
        p = engine.evaluate_notice({
            "session_id": case["id"], "case_id": f"INV-{number}", "case_title": "Example Co", "surface": "browser",
            "workflow_hint": "invoice-follow-up", "visible_text": case["reply"], "reply_visible": True,
            "idle_ms": 900, "user_typing": False}, today=day)
        meta = engine.last_meta
        dates = [g["value"] for g in p["ghost_fields"] if g["field_id"] == "followup-date"]
        quiet = p["decision"] == "stay_silent"
        result = {"decision": p["decision"], "action": "none" if quiet else p["action_type"],
                  "followup": dates[0] if dates and not quiet else None, "reason_silent": p["reason_silent"],
                  "asks_first": meta.get("tier") == "unsure", "decided_by": meta.get("decided_by"),
                  "matched_by": meta.get("matched_by"), "fallback": meta.get("llm_fallback_reason"),
                  "calls": list(calls)}
        out.write(json.dumps(result) + "\n")
        out.flush()


class Engine:
    """One revision of Pip in its own process, with its own files and a clean environment."""

    def __init__(self, spec: str, today: str) -> None:
        rev, _, mode = spec.partition("+")
        if mode not in ("", "model"):
            raise SystemExit(f"unknown mode in {spec!r}; use REV or REV+model")
        self.model = mode == "model"
        self.tmp: Optional[tempfile.TemporaryDirectory] = None
        if rev == ".":
            self.dir, sha = ROOT, _git("rev-parse", "--short", "HEAD")
            dirty = _git("status", "--porcelain", "--", "backend/recall", "backend/store")
            self.revision = sha + ("-uncommitted" if dirty else "")
        else:
            self.revision = _git("rev-parse", "--short", rev + "^{commit}")
            self.tmp = tempfile.TemporaryDirectory()
            self.dir = Path(self.tmp.name)
            tar = subprocess.run(["git", "archive", self.revision, "backend", "docs/marble-reference"], cwd=ROOT,
                                 check=True, capture_output=True).stdout
            with tarfile.open(fileobj=io.BytesIO(tar)) as archive:
                archive.extractall(self.dir, filter="data")
        self.name = self.revision + ("+model" if self.model else "")
        env = {k: v for k, v in os.environ.items() if not k.startswith(("LANGFUSE_", "OPENAI_", "PIP_", "OLLAMA_"))}
        env.update(MOCK_MODE="true", PIP_DB_PATH=":memory:", PIP_DIARY_PATH=":memory:", PIP_LEARNED_PATH=":memory:",
                   PYTHONDONTWRITEBYTECODE="1", PYTHONWARNINGS="ignore")
        if self.model:
            live = {k: v for k, v in os.environ.items() if k.startswith("OPENAI_") and v}
            if not (live.get("OPENAI_API_KEY") or live.get("OPENAI_BASE_URL")):
                raise SystemExit(f"{spec} needs OPENAI_API_KEY")
            env.update(live, MOCK_MODE="false")
        self.proc = subprocess.Popen([sys.executable, str(Path(__file__).resolve()), "--worker", today], cwd=self.dir,
                                     env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def decide(self, case_id: str, reply: str) -> dict:
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(json.dumps({"id": case_id, "reply": reply}) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(f"{self.name} stopped while reading {case_id}")
        return json.loads(line)

    def close(self) -> None:
        if self.proc.stdin:
            self.proc.stdin.close()
        self.proc.wait(timeout=30)
        if self.proc.stdout:
            self.proc.stdout.close()
        if self.tmp:
            self.tmp.cleanup()


def _git(*args: str) -> str:
    return subprocess.run(["git", *args], cwd=ROOT, check=True, capture_output=True, text=True).stdout.strip()


# ------------------------------------------------------------------ scoring
def verdict(expect: dict, got: dict) -> str:
    """ok, false_nudge (spoke when it should not), missed_help (silent on a promise) or wrong_offer."""
    quiet = got["decision"] == "stay_silent"
    if expect["expect"] == "quiet":
        return "ok" if quiet else "false_nudge"
    if quiet:
        return "missed_help"
    right = got["action"] == "schedule_followup" and got["followup"] == expect["followup"]
    return "ok" if right else "wrong_offer"


def rates(pairs: list) -> dict:
    """pairs: [(case, verdict)]. Counts keep their own denominators."""
    quiet = [v for c, v in pairs if c["expect"] == "quiet"]
    promises = [v for c, v in pairs if c["expect"] == "follow_up"]
    return {"false_nudges": quiet.count("false_nudge"), "should_be_quiet": len(quiet),
            "helped": promises.count("ok"), "missed_help": promises.count("missed_help"),
            "wrong_offers": promises.count("wrong_offer"), "promises": len(promises)}


def load() -> dict:
    return json.loads(CASES.read_text(encoding="utf-8"))


def show(name: str, results: list) -> None:
    print(f"\n{name}")
    for split in SPLITS:
        r = rates([(c, v) for c, _, v in results if c["split"] == split])
        print(f"  {split:9} promises caught {r['helped']:2}/{r['promises']}   missed {r['missed_help']}"
              f"   wrong {r['wrong_offers']}   false nudges {r['false_nudges']}/{r['should_be_quiet']}")
    for case, got, v in results:
        if v != "ok":
            print(f"    {v:12} {case['id']} {case['split']:9} {case['reply']}"
                  + (f"  -> {got['followup'] or got['action']}" if v != "missed_help" else f"  ({got['reason_silent']})"))
    calls = [c for _, got, _ in results for c in got["calls"]]
    if calls:
        print(f"  model calls {len(calls)} for {len(results)} replies, {sum(_tokens(c['usage'])[0] for c in calls)} tokens in,"
              f" {sum(_tokens(c['usage'])[1] for c in calls)} out")


def _tokens(usage: dict) -> tuple:
    return (int(usage.get("input_tokens") or usage.get("prompt_tokens") or 0),
            int(usage.get("output_tokens") or usage.get("completion_tokens") or 0))


# ------------------------------------------------------------------ Langfuse
def publish(data: dict, engines: list) -> list:
    """One hosted dataset, one experiment run per revision. Returns the run links."""
    from langfuse import Evaluation, Langfuse

    for key in ("LANGFUSE_PUBLIC_KEY", "LANGFUSE_SECRET_KEY"):
        if not os.environ.get(key, "").strip():
            raise SystemExit(f"--publish needs {key}")
    lf = Langfuse(base_url=os.environ.get("LANGFUSE_HOST") or os.environ.get("LANGFUSE_BASE_URL"),
                  environment="pip-evals")
    if not lf.auth_check():
        raise SystemExit("Langfuse did not accept these keys. Check LANGFUSE_HOST and the project's region.")
    name = data["dataset"]
    lf.create_dataset(name=name, description=data["about"], metadata={"today": data["today"], "fictional": True})
    for c in data["cases"]:
        expected = {k: c[k] for k in ("expect", "followup") if k in c}
        lf.create_dataset_item(dataset_name=name, id=f"{name}-{c['id']}", input={"reply": c["reply"]},
                               expected_output=expected, metadata={"case": c["id"], "split": c["split"]})
    dataset = lf.get_dataset(name)
    links = []

    def score(*, output: Any, expected_output: Any, **_: Any) -> list:
        v = verdict(expected_output, output)
        comment = output["reason_silent"] or output["followup"] or output["action"]
        out = [Evaluation(name="right_call", value=float(v == "ok"), comment=f"{v}: {comment}")]
        if expected_output["expect"] == "quiet":
            out.append(Evaluation(name="false_nudge", value=float(v == "false_nudge"), comment=comment))
        else:
            out.append(Evaluation(name="missed_help", value=float(v == "missed_help"), comment=comment))
            out.append(Evaluation(name="wrong_offer", value=float(v == "wrong_offer"), comment=comment))
        return out

    def totals(*, item_results: list, **_: Any) -> list:
        out = []
        for split in SPLITS:
            rows = [r for r in item_results if r.item.metadata["split"] == split]
            r = rates([(x.item.expected_output, verdict(x.item.expected_output, x.output)) for x in rows])
            if not rows:
                continue
            out += [Evaluation(name=f"{split}_promises_caught", value=r["helped"] / r["promises"],
                               comment=f"{r['helped']}/{r['promises']}"),
                    Evaluation(name=f"{split}_false_nudge_rate", value=r["false_nudges"] / r["should_be_quiet"],
                               comment=f"{r['false_nudges']}/{r['should_be_quiet']}")]
        return out

    for engine in engines:
        def task(*, item: Any, **_: Any) -> dict:
            with lf.start_as_current_observation(name="notice_recall", as_type="agent", input=item.input,
                                                 version=engine.revision) as span:
                got = engine.decide(item.metadata["case"], item.input["reply"])
                for call in got["calls"]:
                    tokens_in, tokens_out = _tokens(call["usage"])
                    with lf.start_as_current_observation(
                            name="read_unclear_reply", as_type="generation", model=call["model"], input=item.input,
                            output={"decided_by": got["decided_by"]},
                            usage_details={"input": tokens_in, "output": tokens_out}):
                        pass
                output = {k: v for k, v in got.items() if k != "calls"}
                # A silent decision on a customer reply is the failure an ordinary trace makes easy to overlook.
                span.update(output=output, metadata={"revision": engine.revision, "split": item.metadata["split"],
                                                     "reason_silent": got["reason_silent"] or "spoke"})
            return {**output, "model_calls": len(got["calls"])}

        result = dataset.run_experiment(name="When should Pip speak?", run_name=engine.name, task=task,
                                        evaluators=[score], run_evaluators=[totals], max_concurrency=1,
                                        metadata={"revision": engine.revision, "model": str(engine.model).lower()})
        if len(result.item_results) != len(data["cases"]):
            raise SystemExit(f"{engine.name}: only {len(result.item_results)} of {len(data['cases'])} replies ran")
        links.append((engine.name, getattr(result, "dataset_run_url", None)))
    lf.flush()
    return links


def main(argv: Optional[list] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("revisions", nargs="*", default=["."], help='git revisions, "." or REV+model')
    ap.add_argument("--publish", action="store_true", help="also create the dataset and runs in Langfuse")
    ap.add_argument("--worker", help=argparse.SUPPRESS)
    args = ap.parse_args(argv)
    if args.worker:
        worker(args.worker)
        return 0
    data = load()
    engines: list = []
    try:
        for spec in args.revisions:
            engines.append(Engine(spec, data["today"]))
        if args.publish:
            for name, url in publish(data, engines):
                print(f"published {name}: {url}")
            return 0
        for engine in engines:
            rows = []
            for case in data["cases"]:
                got = engine.decide(case["id"], case["reply"])
                rows.append((case, got, verdict(case, got)))
            show(engine.name, rows)
    finally:
        for engine in engines:
            engine.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
