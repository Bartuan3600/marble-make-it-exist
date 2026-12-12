"""One row per job a model may do. Reading this table answers: which model, how fast, what leaves the Mac,
and what happens when the model does not answer. Rules always run first; a model never saves, sends or writes.

Lanes, by how long a person would notice the wait:
  autocomplete  before an offer appears. Asked ahead while the person still reads (backend/watch/core.py),
                so the answer is there when the pause ends. Picks an option; never writes text.
  thinking      after the person asked for something, or a replay lost its button. A visible wait is fine.
Anything not listed here is code only: timing, dates, amounts, ids, table writes, read-back, approval, Undo.
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from typing import Dict

FAST = "gpt-6-luna"       # smallest current OpenAI model; the only one the Decisions API serves
CAREFUL = "gpt-6.1-terra"  # compares several rows or controls at once; about four times slower


@dataclass(frozen=True)
class Task:
    name: str
    lane: str          # "autocomplete" | "thinking"
    model: str
    model_env: str     # environment variable that overrides `model`
    timeout_s: float   # past this the fallback answers
    sends: str         # what the prompt contains
    fallback: str      # what happens without an answer
    effort: str = "none"


TASKS: Dict[str, Task] = {t.name: t for t in (
    Task("option_choice", "autocomplete", FAST, "OPENAI_DECISION_MODEL", 3.0,
         "latest reply, case id, facts read by code", "the offline rules decide alone"),
    Task("mistake_pointer", "autocomplete", FAST, "OPENAI_MODEL", 3.0,
         "case text and the text about to go out", "the code checks decide alone"),
    Task("note_change", "thinking", FAST, "OPENAI_MODEL", 5.0,
         "the correction, the offer line, allowed changes", "Pip asks which change was meant"),
    Task("table_change", "thinking", CAREFUL, "OPENAI_TABLE_MODEL", 6.0,
         "the correction and the rows under review", "Eti asks which rows or date"),
    Task("routine_edit", "thinking", FAST, "OPENAI_MODEL", 5.0,
         "the correction and the routine's own text", "Pip asks which change was meant"),
    Task("routine_name", "thinking", FAST, "OPENAI_MODEL", 5.0,
         "step kinds and labels", "a template name"),
    Task("ui_target", "thinking", CAREFUL, "OPENAI_UI_MODEL", 8.0,
         "app, window title, control roles and names; never field values", "the replay stops, nothing is clicked",
         effort="low"),
    Task("screen_text", "thinking", CAREFUL, "OPENAI_VISION_MODEL", 8.0,
         "one screenshot of an allowed app; off in the Mac app", "stay silent"),
)}


def model_for(name: str) -> str:
    task = TASKS[name]
    return os.environ.get(task.model_env, "").strip() or task.model
