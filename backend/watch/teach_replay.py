"""Replay local version-one recordings. Example data never enters this module."""
from __future__ import annotations

import hashlib
import json
import re
import time
from pathlib import Path
from uuid import uuid4

from backend.executor.controller import scripted_model
from backend.executor.hybrid_router import ActionRequest, HybridActionRouter
from backend.executor.mac_driver import MacOSUIDriver
from backend.executor.review import ExpectedState
from backend.executor.safety import commits
from backend.watch.confidence import _pattern

WRITES = {"type", "paste"}
EDITABLE = {"AXTextField", "AXTextArea", "AXComboBox", "AXCell", "Edit"}
TABLES = {".xlsx", ".csv", ".tsv"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def eligible(root, allowed):
    result = {}
    for folder in root.iterdir() if root.is_dir() else ():
        if not re.fullmatch("[0-9a-f]{32}", folder.name) or folder.is_symlink() or not folder.is_dir():
            continue
        path, title = folder / "workflow.json", folder / "name.txt"
        try:
            if path.is_symlink() or title.is_symlink() or path.stat().st_size > 2_000_000:
                continue
            bp = json.loads(path.read_text(encoding="utf-8"))
            if (bp["version"] != 1 or not 1 <= len(bp["steps"]) <= 100
                    or set(bp["apps"]) != {s["app"] for s in bp["steps"]}
                    or not set(bp["apps"]).issubset(allowed)):
                continue
            result[folder.name] = (bp, title.read_text(encoding="utf-8").strip()[:100])
        except (OSError, KeyError, TypeError, ValueError):
            continue
    return result


def describe(key, saved, score=None):
    require(key in saved, "Recording unavailable. Check your selected apps.")
    bp, name = saved[key]
    slots, items, writes = {}, [], []
    for step in bp["steps"]:
        kind, anchor = step["kind"], step["anchor"]
        require(kind in WRITES | {"click", "focus", "copy"}, "Unsupported recorded step.")
        label = anchor["label"] or anchor["role"]
        require(label and isinstance(anchor["window"]["title"], str), "Missing recorded target.")
        if kind in WRITES:
            slot = step["slot"]
            require(re.fullmatch(r"\{\{slot_[1-9]\d*\}\}", slot) and step["expected"]["value"] == slot,
                    "Invalid input binding. Record this routine again.")
            slots.setdefault(slot, []).append(f"{step['app']} · {label}")
            writes.append(step)
        items.append(f"{step['app']} · {kind} · {label}")
    # File mode substitutes only a contiguous set of edits to one named document.
    # A recorded button, menu, or second destination must not silently disappear.
    table = bool(writes) and all(s["anchor"].get("column") and s["anchor"].get("row") == "nextEmpty"
                                 for s in writes)
    text = bool(writes) and all(s["anchor"].get("window", {}).get("extension") in (".txt", ".md")
                                and not s["anchor"]["label"] for s in writes)
    dest = writes[0] if writes else None
    single = all((s["app"], s["anchor"]["window"]) == (dest["app"], dest["anchor"]["window"]) for s in writes)
    file_mode = ""
    if (table or text) and single and all(
            s["kind"] in WRITES | {"copy", "focus"} or s["anchor"]["role"] in EDITABLE
            for s in bp["steps"]):
        file_mode = "table" if table else "text"
    trigger = -1
    if score:
        trigger = next((i for i, s in enumerate(bp["steps"]) if s["kind"] in {"click", "copy", "focus"}), -1)
    digest = hashlib.sha256(json.dumps([key, name, bp, trigger], sort_keys=True).encode()).hexdigest()
    return dict(id=key, name=name, digest=digest, trigger=trigger, steps=items, fileMode=file_mode,
                inputs=[dict(id=k, label=" → ".join(dict.fromkeys(v))) for k, v in slots.items()],
                confidence=score)


def _document(root, source, mode, steps, values, approve):
    require(source.is_file() and not source.is_symlink(), "Choose a regular document.")
    ext = source.suffix.lower()
    require(ext in (TABLES if mode == "table" else {".txt", ".md"}), "Choose a compatible destination.")
    output = root / ("Result-" + uuid4().hex + ext)
    rows = []
    for step in steps:
        if step["kind"] not in WRITES:
            continue
        value = values[step["slot"]]
        if mode == "table":
            column = step["anchor"]["column"]
            require(not re.match(r"^[=+@-]", value.lstrip()) or re.fullmatch(r"-?\d+(\.\d+)?", value),
                    "Formula-like inputs cannot be written to a spreadsheet.")
            if not rows or column in rows[-1]:
                rows.append({})
            rows[-1][column] = value
        else:
            rows.append({"Text": value})
    router = HybridActionRouter()
    original = source.read_bytes()
    if mode == "text":
        original.decode("utf-8-sig")
    with output.open("xb") as f:
        f.write(original)
    try:
        before = router.documents.read(str(output))
        if mode == "text":
            require(not before.headers, "Use a plain document without an existing Markdown table.")
        if mode == "table":
            headers = before.headers
            require(headers and len(set(headers)) == len(headers) and all(headers)
                    and all(set(r).issubset(headers) for r in rows),
                    "Recorded columns must match unique headers in the destination.")
        request = ActionRequest("Append recorded values to a new copy", operation="append_rows",
                                rows=tuple(rows), file_path=str(output), allow_ui_fallback=False)
        def confirm(req, decision):
            return (approve(f"Append {len(rows)} to a copy of {source.name}", str(source))
                    and source.read_bytes() == original and output.read_bytes() == original)
        result = router.run(request, doc_approve_fn=confirm)
        require(result.status == "done" and result.verified, "Write declined or copy failed verification.")
        check = router.documents.read(str(output))
        if mode == "table":
            require(len(check.rows) == len(before.rows) + len(rows) and all(
                all(actual.get(k) == v for k, v in expected.items())
                for actual, expected in zip(check.rows[-len(rows):], rows)), "Row verification failed.")
        else:
            require(check.text != before.text and all(r["Text"] in check.text for r in rows),
                    "Text verification failed.")
        return dict(output=str(output), summary=f"{len(rows)} additions checked")
    except BaseException:
        output.unlink(missing_ok=True)
        raise


def _target(snapshot, step):
    anchor = step["anchor"]
    require(snapshot.app_name == step["app"] and _pattern(anchor["window"]["title"], snapshot.window_title),
            "Wrong app or window. Open the recorded destination and try again.")
    hits = [e for e in snapshot.elements if e.role == anchor["role"] and e.name == anchor["label"]]
    require(len(hits) == 1 and hits[0].enabled, "The recorded control is missing, disabled or ambiguous.")
    return hits[0]


def _renamed(snapshot, step, steps, find):
    """The recorded control is gone. Ask which listed control does its job now, or None.

    Code decides what may be chosen: enabled controls of the same kind with a unique name, none whose
    label commits something (sends, pays, approves, closes, deletes ...), and none that another recorded step already uses. The person still confirms the new name."""
    anchor = step["anchor"]
    if not find or not anchor["label"] or any(
            e.role == anchor["role"] and e.name == anchor["label"] for e in snapshot.elements):
        return None  # still there, but disabled or ambiguous: a person has to look
    names = [e.name for e in snapshot.elements if e.role == anchor["role"]]
    used = {s["anchor"]["label"] for s in steps}
    controls = [e for e in snapshot.elements if e.role == anchor["role"] and e.enabled and e.name.strip()
                and names.count(e.name) == 1 and e.name not in used and not commits(e.name)][:120]
    if not controls:
        return None
    chosen = find({"app": step["app"], "window": snapshot.window_title, "action": step["kind"],
                   "role": anchor["role"], "label": anchor["label"]},
                  [{"id": e.id, "role": e.role, "name": e.name[:300]} for e in controls])
    return next((e for e in controls if e.id == chosen), None)


def _wait_for_app(app, window, send, stopped):
    from AppKit import NSWorkspace
    workspace = NSWorkspace.sharedWorkspace()
    send(progress=f"Switch to {app} · {window}")
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline and not stopped():
        front = workspace.frontmostApplication()
        if front and front.localizedName() == app:
            return
        time.sleep(0.15)
    raise ValueError("Stopped waiting for the recorded app.")


def run(root, apps, request, values, approve, send, stopped, *, driver_factory=MacOSUIDriver, wait=_wait_for_app,
        find=None):
    key, trigger = request["id"], request["trigger"]
    saved = eligible(root, apps)
    desc = describe(key, saved, {"matched": True} if trigger >= 0 else None)
    require(trigger == desc["trigger"] and desc["digest"] == request["digest"],
            "The recording changed. Review it again.")
    require(set(values) == {s["id"] for s in desc["inputs"]} and all(
        isinstance(v, str) and 0 < len(v) <= 2000 and v.strip() and v.isprintable() for v in values.values()),
        "Supply a single line of text for each recorded input.")
    steps = saved[key][0]["steps"]
    if request.get("document"):
        require(desc["fileMode"], "This routine requires the live app.")
        return _document(root, Path(request["document"]), desc["fileMode"], steps, values, approve)

    actions = []
    for i, step in enumerate(steps):
        if i == trigger or step["kind"] == "copy":
            continue  # Trigger already occurred. A copy is a binding, never read the clipboard.
        anchor = step["anchor"]
        require(anchor["role"] not in {"visual", ""} and anchor["window"]["title"],
                "This recording needs an accessible control and window title.")
        require(not anchor.get("column"), "Choose a table copy for recorded column actions.")
        if step["kind"] in WRITES:
            require(anchor["role"] in EDITABLE, "This recorded control is not editable.")
            # ui_type already focuses the target; never double click an input.
            if (actions and actions[-1]["kind"] in {"click", "focus"} and actions[-1]["app"] == step["app"]
                    and all(actions[-1]["anchor"][k] == anchor[k] for k in ("window", "role", "label"))):
                actions.pop()
        else:
            require(anchor["label"] or anchor["role"] in EDITABLE, "Cannot identify an unnamed button.")
        actions.append(step)
    require(actions, "No actions remain after this trigger.")
    fixes = found = 0
    for i, step in enumerate(actions, 1):
        require(not stopped(), "Stopped before the next action.")
        app = step["app"]
        wait(app, step["anchor"]["window"]["title"], send, stopped)
        driver = driver_factory(app_name=app)
        snap = driver.observe()
        recorded = step["anchor"]["label"]
        renamed = (_renamed(snap, step, steps, find)
                   if snap.app_name == app and _pattern(step["anchor"]["window"]["title"], snap.window_title) else None)
        if renamed:  # from here on the step means this one control, by its exact name
            step = {**step, "anchor": {**step["anchor"], "label": renamed.name}}
            found += 1
        target = _target(snap, step)
        identity = getattr(driver, "identity", None)
        writing = step["kind"] in WRITES
        if writing:
            require(target.value is not None and len(target.value) < 2000,
                    "Cannot verify the original field value.")
            require(not (target.role == "AXTextArea" and target.value),
                    "Choose a document copy or an empty text area to avoid replacing a document.")
            expected = ExpectedState.from_step(step, window=snap.window_title, slots=values)
            call = ("ui_type", dict(target_id=target.id, text=expected.value, clear_first=True))
        else:
            expected = ExpectedState(app, snap.window_title, target.name, role=target.role,
                                     changed_from=snap.state_hash())
            call = ("ui_click", dict(target_id=target.id))
        calls = [call, ("ui_done", {"success": True})]
        router = HybridActionRouter(driver=driver, model_fn=scripted_model(calls))
        first = True

        def confirm(action, decision, current):
            nonlocal first
            if (stopped() or getattr(driver, "identity", None) != identity or
                    (first and current.state_hash() != snap.state_hash()) or
                    _target(current, step).id != action.target_id):
                return False
            verb = "Click" if not writing else ("Replace" if first else "Correct")
            first = False
            title = f"{i}/{len(actions)} · {verb} {target.name or target.role}"
            if renamed:
                title += f" (recorded as {recorded})"
            detail = f"{app} · {current.window_title}"
            if writing:
                detail += f" → {action.text}"
            if not approve(title, detail):
                return False
            fresh = driver.observe()
            return (not stopped() and getattr(driver, "identity", None) == identity
                    and fresh.state_hash() == current.state_hash() and _target(fresh, step).id == target.id)

        result = router.run(ActionRequest("Replay one reviewed step", operation="ui_interact", expected=expected),
                            approve_fn=confirm)
        require(result.status == "done" and result.verified and any(s.executed for s in result.steps),
                f"Stopped at step {i}. Check the target app before retrying.")
        fixes += result.corrections
        send(progress=f"Checked {i} of {len(actions)}")
    summary = f"{len(actions)} actions checked" + (f" · {found} renamed control found" if found == 1 else
                                                   f" · {found} renamed controls found" if found else "")
    return dict(summary=summary, fixes=fixes)
