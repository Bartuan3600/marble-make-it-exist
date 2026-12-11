"""Playbook & trace store (SQLite) seeded from docs/marble-reference/upstream/data/."""
from __future__ import annotations

import json
import os
import sqlite3
import threading
from pathlib import Path
from typing import Any, Dict, List, Optional

REPO_ROOT = Path(__file__).resolve().parents[2]
UPSTREAM_DATA = REPO_ROOT / "docs" / "marble-reference" / "upstream" / "data"

_SCHEMA = """
CREATE TABLE IF NOT EXISTS playbooks (
    workflow_id   TEXT PRIMARY KEY,
    version       INTEGER NOT NULL,
    title         TEXT NOT NULL,
    open_question TEXT NOT NULL,
    nodes_json    TEXT NOT NULL,
    edges_json    TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS rollouts (
    workflow_id TEXT NOT NULL,
    rollout_id  TEXT NOT NULL,
    raw_json    TEXT NOT NULL,
    PRIMARY KEY (workflow_id, rollout_id)
);
"""


class PlaybookStore:
    """SQLite-backed playbook store seeded from Marble sample workflows."""

    def __init__(
        self, data_dir: Optional[Path] = None, db_path: Optional[str] = None
    ) -> None:
        self.data_dir = Path(data_dir) if data_dir else UPSTREAM_DATA
        self.db_path = db_path or os.environ.get("PIP_DB_PATH") or ":memory:"
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(self.db_path, check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        with self._lock:
            self._conn.executescript(_SCHEMA)
            self._conn.commit()
        self.seed_from_marble()

    def seed_from_marble(self) -> None:
        if not self.data_dir.exists():
            return
        with self._lock:
            with self._conn:
                for wf_file in sorted(self.data_dir.glob("*/workflow.json")):
                    wf = json.loads(wf_file.read_text(encoding="utf-8"))
                    wf_id = wf["workflow_id"]
                    self._conn.execute(
                        "INSERT OR REPLACE INTO playbooks VALUES (?,?,?,?,?,?)",
                        (
                            wf_id,
                            wf.get("version", 1),
                            wf.get("title", wf_id),
                            wf.get("open_question", ""),
                            json.dumps(wf.get("nodes", [])),
                            json.dumps(wf.get("edges", [])),
                        ),
                    )
                    rollout_dir = wf_file.parent / "rollouts"
                    if not rollout_dir.exists():
                        continue
                    for rf in sorted(rollout_dir.glob("*.json")):
                        ro = json.loads(rf.read_text(encoding="utf-8"))
                        ro_id = str(ro.get("rollout_id", rf.stem))
                        self._conn.execute(
                            "INSERT OR REPLACE INTO rollouts VALUES (?,?,?)",
                            (wf_id, ro_id, json.dumps(ro)),
                        )

    # ---- reads -------------------------------------------------------

    def _rollouts(self, workflow_id: str) -> List[Dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT raw_json FROM rollouts WHERE workflow_id=? ORDER BY rollout_id",
                (workflow_id,),
            ).fetchall()
        return [json.loads(r["raw_json"]) for r in rows]

    def list_playbooks(self) -> List[Dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                "SELECT p.workflow_id, p.version, p.title, p.open_question,"
                " (SELECT COUNT(*) FROM rollouts r WHERE r.workflow_id=p.workflow_id)"
                " AS rollout_count FROM playbooks p ORDER BY p.workflow_id"
            ).fetchall()
        return [dict(r) for r in rows]

    def get_playbook(self, workflow_id: str) -> Optional[Dict[str, Any]]:
        with self._lock:
            row = self._conn.execute(
                "SELECT * FROM playbooks WHERE workflow_id=?", (workflow_id,)
            ).fetchone()
        if row is None:
            return None
        rollouts = self._rollouts(workflow_id)
        return {
            "workflow_id": row["workflow_id"],
            "version": row["version"],
            "title": row["title"],
            "open_question": row["open_question"],
            "nodes": json.loads(row["nodes_json"]),
            "edges": json.loads(row["edges_json"]),
            "rollout_count": len(rollouts),
            "rollouts": rollouts,
        }

    def get_examples(self, workflow_id: str) -> List[Dict[str, Any]]:
        pb = self.get_playbook(workflow_id)
        if pb is None:
            return []
        labels = {n.get("id"): n.get("label", "") for n in pb["nodes"]}
        out: List[Dict[str, Any]] = []
        for ro in pb["rollouts"]:
            events = ro.get("events") or []
            rid = str(ro.get("rollout_id", ""))
            receipt = ro.get("expected_receipt")
            if receipt:
                outcome = str(receipt).split("→", 1)[-1].strip()
                case_label = rid
            else:
                outcome = labels.get(events[-1].get("node_id"), "") if events else ""
                case_label = (events[0].get("target") or rid) if events else rid
            out.append(
                {
                    "rollout_id": rid,
                    "case_label": case_label,
                    "outcome": outcome,
                    "operator_feedback": ro.get("operator_feedback") or "",
                    "step_labels": [e.get("target", "") for e in events],
                }
            )
        out.sort(key=lambda e: e["rollout_id"])
        return out

    def get_example_for_case(
        self, workflow_id: str, case_id: str
    ) -> Optional[Dict[str, Any]]:
        for ex in self.get_examples(workflow_id):
            if ex["case_label"] == case_id or ex["case_label"].startswith(case_id):
                return ex
        return None
