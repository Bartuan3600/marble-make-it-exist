"""Offline adapters for the four fictional, bundled examples. Never edit user inputs."""
from __future__ import annotations

import base64
import hashlib
import json
import re
import zlib
from datetime import date
from decimal import Decimal
from email import policy
from email.parser import BytesParser
from pathlib import Path
from uuid import uuid4
from xml.dom import minidom
from zipfile import ZipFile

KIT = Path(__file__).resolve().parents[2] / "demo-kit"
TYPES = {1: "INV-*.pdf", 2: "*.txt", 3: "expenses-to-enter.txt", 4: "*.eml"}
DEST = {1: "Invoice_Log.xlsx", 2: "Client_Summary.docx", 3: "ClearLedger · Local form", 4: "Reminders · Etc Demo"}
TARGETS = {1: {"Microsoft Excel", "Excel", "Numbers"}, 2: {"Microsoft Word", "Word", "Pages"},
           3: {"Safari", "Google Chrome", "Chrome"}, 4: {"Reminders", "Erinnerungen"}}


def folder(case):
    return next(KIT.glob(f"case-{case}-*"))


def invoice(path):
    # This kit uses one ReportLab ASCII85 + Flate stream and literal WinAnsi strings.
    stream = path.read_bytes().split(b"stream", 1)[1].split(b"endstream", 1)[0].strip()
    pdf = zlib.decompress(base64.a85decode(stream, adobe=True))
    lines = [re.sub(rb"\\([0-7]{3})", lambda m: bytes([int(m[1], 8)]), t).decode("cp1252")
             for t in re.findall(rb"\((.*?)\) Tj", pdf)]

    def after(key):
        return lines[lines.index(key) + 1]

    amount = Decimal(after("Total amount due").split()[0].replace(".", "").replace(",", "."))
    return [after("Invoice No."), lines[0], str(amount), after("Due date"), "Open"]


def briefing(path):
    text = path.read_text(encoding="utf-8").strip()
    header, rest = text.split("\nKey decisions\n")
    summary, steps = rest.split("\nNext steps\n")
    lines = header.splitlines()
    return [lines[0].split(" - ", 1)[1], lines[2].split(":", 1)[1].split(",")[0].strip(),
            lines[3].split(":", 1)[1].strip(), " ".join(x[2:] for x in summary.splitlines() if x),
            steps.strip()]


def expenses(path):
    text = path.read_text(encoding="utf-8")
    fields = re.findall(r"Date:\s*(.+)\n\s*Vendor:\s*(.+)\n\s*Category:\s*(.+)\n\s*Amount \(EUR\):\s*(.+)", text)
    if len(fields) != 4:
        raise ValueError("Check the four expense entries.")
    return [list(row) for row in fields]


def mail(path):
    msg = BytesParser(policy=policy.default).parsebytes(path.read_bytes())
    text = msg.get_content()
    if "already settled" in text and "no follow-up needed" in text:
        return ["Conflict", re.search(r"INV-\d+", text)[0], "Already paid · review separately"]
    day, hour = re.search(r"Dec (\d+) at (\d\d:\d\d)", text).groups()
    title = ("Fernhill: Druckfreigabe geben" if "proof approval needed" in text
             else "Larkspur: Q4-Muster Empfang bestätigen")
    return [title, f"{msg['Date'].datetime.year}-12-{day} {hour}", msg["From"].addresses[0].display_name]


def matching_recording(root, case):
    # A recording identifies the destination. File contents, never captured keys, supply values.
    found = []
    for path in root.glob("*/workflow.json"):
        try:
            blueprint = json.loads(path.read_text(encoding="utf-8"))
            if blueprint["version"] != 1:
                continue
            if any(step["app"] in TARGETS[case] and step["kind"] in {"paste", "type", "click"}
                   for step in blueprint["steps"]):
                found.append(path.with_name("name.txt").read_text(encoding="utf-8"))
        except (OSError, KeyError, ValueError, TypeError):
            continue
    return found[0] if len(found) == 1 else None


def plan(files, case, root):
    selected = [Path(p) for p in files]
    if selected:
        choices = [n for n, pattern in TYPES.items() if all(p.match(pattern) for p in selected)]
        if len(choices) > 1:
            choices.remove(2)
        if len(choices) != 1 or len(set(p.name for p in selected)) != len(selected):
            raise ValueError("Drop one set of distinct demo files.")
        case = choices[0]
    if case not in TYPES:
        raise ValueError("Choose a demo first.")
    originals = sorted(folder(case).glob(TYPES[case]))
    by_name = {p.name: p for p in originals}
    for path in selected:
        if (path.name not in by_name or not path.is_file() or path.stat().st_size > 100_000
                or path.read_bytes().replace(b"\r\n", b"\n") != by_name[path.name].read_bytes().replace(b"\r\n", b"\n")):
            raise ValueError("Only unchanged demo-kit inputs are supported.")
    paths = [by_name[p.name] for p in sorted(selected)] if selected else originals
    if case in (1, 2):
        parse = invoice if case == 1 else briefing
        # The clean template has no taught example yet. Include it once in the new copy.
        rows = [parse(p) for p in sorted(set(paths + [originals[0]]))]
        labels = [[r[0], r[1] + " · €" + r[2] if case == 1 else r[1]] for r in rows]
    elif case == 3:
        rows = expenses(paths[0])
        labels = [[r[1], r[0] + " · €" + r[3]] for r in rows]
    else:
        rows = [mail(p) for p in paths]
        labels = [r[:2] for r in rows]
    if not rows or not all(all(r) for r in rows):
        raise ValueError("Some fields are empty. No changes made.")
    name = matching_recording(root, case)
    signals = ["Exact example files", "All required fields present"]
    if name:
        signals.append("Recorded destination app · " + name)
    result = {"kind": case, "rows": rows, "items": labels, "destination": DEST[case],
              "confidence": {"percent": 100, "executionMode": "instant_api" if case != 3 else "local_form",
                             "matchedSignals": signals}}
    result["digest"] = hashlib.sha256(json.dumps(result, sort_keys=True).encode()).hexdigest()
    return result


def fields(doc, case, rows):
    if case == 1:
        cells = {c.getAttribute("r"): c for c in doc.getElementsByTagName("c")}
        for i, row in enumerate(rows, 7):
            days = (date.fromisoformat("2026-12-" + row[3][:2]) - date(1899, 12, 30)).days
            for col, value in zip("ABCDE", [*row[:3], str(days), row[4]]):
                yield cells[col + str(i)], value, col in "CD"
    else:
        tables = doc.getElementsByTagName("w:tbl")
        for i, row in enumerate(rows, 1):
            trs = tables[i].getElementsByTagName("w:tr")
            for j, value in enumerate(row):
                cell = trs[j].getElementsByTagName("w:tc")[1]
                yield cell.getElementsByTagName("w:p")[0], value, False


def write_document(item, root):
    case, rows = item["kind"], item["rows"]
    if case not in (1, 2):
        raise ValueError("This case requires the native app.")
    part = "xl/worksheets/sheet1.xml" if case == 1 else "word/document.xml"
    source = folder(case) / DEST[case]
    root.mkdir(exist_ok=True, parents=True, mode=0o700)
    output = root / (source.stem + "-" + uuid4().hex + source.suffix)
    with ZipFile(source) as src:
        doc = minidom.parseString(src.read(part))
        for cell, value, numeric in fields(doc, case, rows):
            if case == 1:
                cell.setAttribute("t", "n" if numeric else "inlineStr")
                parent = cell if numeric else cell.appendChild(doc.createElement("is"))
                text = parent.appendChild(doc.createElement("v" if numeric else "t"))
            else:
                run = cell.appendChild(doc.createElement("w:r"))
                text = run.appendChild(doc.createElement("w:t"))
            text.appendChild(doc.createTextNode(value))
        with ZipFile(output, "x") as dst:
            for entry in src.namelist():
                dst.writestr(entry, doc.toxml(encoding="UTF-8") if entry == part else src.read(entry))
    try:
        with ZipFile(output) as result:
            check = minidom.parseString(result.read(part))
            for cell, expected, numeric in fields(check, case, rows):
                nodes = cell.getElementsByTagName(("v" if numeric else "t") if case == 1 else "w:t")
                if len(nodes) != 1 or nodes[0].firstChild.data != expected:
                    raise ValueError("Read-back failed. Discarded the output.")
    except Exception:
        output.unlink()
        raise
    return output
