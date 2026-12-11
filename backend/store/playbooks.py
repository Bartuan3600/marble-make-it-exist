"""Playbook & trace store seeded from docs/marble-reference/upstream/data/."""
from __future__ import annotations

import json
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
UPSTREAM_DATA = REPO_ROOT / "docs" / "marble-reference" / "upstream" / "data"


class PlaybookStore:
    """In-memory / JSON-backed playbook store seeded from Marble sample workflows."""

    def __init__(self, data_dir: Path | None = None) -> None:
        self.data_dir = data_dir or UPSTREAM_DATA
        self._playbooks: dict[str, dict[str, Any]] = {}
        self.seed_from_marble()

    def seed_from_marble(self) -> None:
        if not self.data_dir.exists():
            return
        for wf_file in sorted(self.data_dir.glob("*/workflow.json")):
            wf = json.loads(wf_file.read_text(encoding="utf-8"))
            wf_id = wf["workflow_id"]
            rollout_dir = wf_file.parent / "rollouts"
            rollouts = []
            if rollout_dir.exists():
                for rf in sorted(rollout_dir.glob("*.json")):
                    rollouts.append(json.loads(rf.read_text(encoding="utf-8")))
            self._playbooks[wf_id] = {
                "workflow_id": wf_id,
                "version": wf.get("version", 1),
                "title": wf.get("title", wf_id),
                "open_question": wf.get("open_question", ""),
                "nodes": wf.get("nodes", []),
                "edges": wf.get("edges", []),
                "rollout_count": len(rollouts),
                "rollouts": rollouts,
            }

    def list_playbooks(self) -> list[dict[str, Any]]:
        return [
            {
                "workflow_id": p["workflow_id"],
                "version": p["version"],
                "title": p["title"],
                "open_question": p["open_question"],
                "rollout_count": p["rollout_count"],
            }
            for p in self._playbooks.values()
        ]

    def get_playbook(self, workflow_id: str) -> dict[str, Any] | None:
        return self._playbooks.get(workflow_id)
