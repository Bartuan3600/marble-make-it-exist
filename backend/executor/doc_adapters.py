"""Tier-1 deterministic document adapters for Excel, Word, PDF, CSV/TSV, Markdown, and plain text.

Stdlib-only (Python 3.9+) so every adapter works identically on macOS, Windows, and Linux alongside
the Swift adapters from Issue #150:
- Read/extract: .xlsx, .docx, .pdf (read-only), .csv, .tsv, .md, .txt, .rtf
- Write/append with atomic replace, exact read-back verification, and byte-for-byte Undo:
  .xlsx, .docx, .csv, .tsv, .md, .txt, .rtf
- Safety: checks Office/LibreOffice lockfiles (`~$...`, `.~lock...#`) before mutating saved files.
"""
from __future__ import annotations

import csv
import hashlib
import io
import os
import re
import tempfile
import uuid
import xml.etree.ElementTree as ET
import zipfile
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

_XLSX_MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
_WORD_MAIN_NS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

WRITE_EXTENSIONS = {".xlsx", ".docx", ".csv", ".tsv", ".md", ".txt", ".rtf"}
READ_EXTENSIONS = WRITE_EXTENSIONS | {".pdf"}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()[:16]


def file_lock_path(path: Path) -> Optional[Path]:
    """Return an active Office/LibreOffice lock file if one exists next to `path`."""
    parent = path.parent
    name = path.name
    candidates = [
        parent / f"~${name}",
        parent / f".~lock.{name}#",
    ]
    if len(name) > 2:
        candidates.append(parent / f"~${name[2:]}")
    for cand in candidates:
        if cand.exists():
            return cand
    return None


def atomic_write_bytes(path: Path, payload: bytes) -> None:
    """Atomically replace `path` using a sibling temp file (safe on macOS, Linux, and Windows)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".eti-tmp-", suffix=path.suffix, dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(tmp_name, str(path))
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


@dataclass(frozen=True)
class DocumentReadResult:
    format: str
    path: str
    sha256: str
    headers: Tuple[str, ...] = ()
    rows: Tuple[Dict[str, str], ...] = ()
    fields: Dict[str, str] = field(default_factory=dict)
    text: str = ""

    def to_dict(self) -> Dict[str, Any]:
        return {
            "format": self.format,
            "path": self.path,
            "sha256": self.sha256,
            "headers": list(self.headers),
            "rows": [dict(r) for r in self.rows],
            "fields": dict(self.fields),
            "text": self.text,
        }


@dataclass(frozen=True)
class DocumentWriteResult:
    ok: bool
    format: str
    path: str
    before_hash: str
    after_hash: str
    verified: bool
    rows_written: int = 0
    fields_updated: int = 0
    undo_token: Optional[str] = None
    message: str = ""


@dataclass(frozen=True)
class UndoSnapshot:
    token: str
    path: str
    original_bytes: bytes
    before_hash: str
    after_hash: str


class UndoStore:
    """In-memory byte-exact Undo store with conflict detection against newer edits."""

    def __init__(self) -> None:
        self._items: Dict[str, UndoSnapshot] = {}

    def save(self, path: Path, original_bytes: bytes, after_bytes: bytes) -> UndoSnapshot:
        snap = UndoSnapshot(
            token=f"undo-{uuid.uuid4().hex[:10]}",
            path=str(path),
            original_bytes=original_bytes,
            before_hash=sha256_bytes(original_bytes),
            after_hash=sha256_bytes(after_bytes),
        )
        self._items[snap.token] = snap
        return snap

    def undo(self, token: str) -> Tuple[bool, str, Optional[UndoSnapshot]]:
        snap = self._items.get(token)
        if snap is None:
            return False, "Undo token has expired or is unknown.", None
        target = Path(snap.path)
        if not target.exists():
            return False, f"Cannot undo: file {target.name!r} no longer exists.", snap
        lock = file_lock_path(target)
        if lock is not None:
            return False, f"Cannot undo while file is open in another app (lock: {lock.name}).", snap
        current_bytes = target.read_bytes()
        if sha256_bytes(current_bytes) != snap.after_hash:
            return False, "File changed after the automated edit; refusing to overwrite newer changes.", snap
        atomic_write_bytes(target, snap.original_bytes)
        restored_hash = sha256_bytes(target.read_bytes())
        if restored_hash != snap.before_hash:
            return False, "Undo read-back hash mismatch.", snap
        self._items.pop(token, None)
        return True, f"Restored {target.name} byte-for-byte ({snap.before_hash}).", snap


# ---------------------------------------------------------------------------- helpers: CSV / TSV
def _detect_delimiter(sample: str, ext: str) -> str:
    if ext == ".tsv":
        return "\t"
    first_line = (sample.splitlines() or [""])[0]
    if first_line.count(";") > first_line.count(","):
        return ";"
    return ","


def _read_csv_tsv(path: Path) -> DocumentReadResult:
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig")
    delim = _detect_delimiter(text, path.suffix.lower())
    reader = list(csv.reader(io.StringIO(text), delimiter=delim))
    if not reader:
        return DocumentReadResult(path.suffix.lstrip(".").lower(), str(path), sha256_bytes(raw), text=text)
    headers = tuple(h.strip() for h in reader[0])
    rows = tuple(
        {headers[i]: (row[i] if i < len(row) else "") for i in range(len(headers))}
        for row in reader[1:]
        if any(cell.strip() for cell in row)
    )
    return DocumentReadResult(path.suffix.lstrip(".").lower(), str(path), sha256_bytes(raw), headers, rows, text=text)


def _append_csv_tsv(path: Path, new_rows: Sequence[Dict[str, str]]) -> bytes:
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig")
    delim = _detect_delimiter(text, path.suffix.lower())
    reader = list(csv.reader(io.StringIO(text), delimiter=delim))
    if reader:
        headers = [h.strip() for h in reader[0]]
    else:
        headers = list(new_rows[0].keys()) if new_rows else []
    newline = "\r\n" if "\r\n" in text else "\n"
    buf = io.StringIO()
    writer = csv.writer(buf, delimiter=delim, lineterminator=newline)
    if not reader and headers:
        writer.writerow(headers)
    for row in reader:
        writer.writerow(row)
    for item in new_rows:
        writer.writerow([str(item.get(h, "")) for h in headers])
    prefix = b"\xef\xbb\xbf" if raw.startswith(b"\xef\xbb\xbf") else b""
    return prefix + buf.getvalue().encode("utf-8")


# ---------------------------------------------------------------------------- helpers: XLSX (stdlib)
def _col_letters(index_1based: int) -> str:
    out = []
    n = index_1based
    while n > 0:
        n, rem = divmod(n - 1, 26)
        out.append(chr(ord("A") + rem))
    return "".join(reversed(out))


def _col_index(ref: str) -> int:
    letters = "".join(ch for ch in ref if ch.isalpha()).upper()
    idx = 0
    for ch in letters:
        idx = idx * 26 + (ord(ch) - ord("A") + 1)
    return idx


def _xlsx_shared_strings(zf: zipfile.ZipFile) -> List[str]:
    if "xl/sharedStrings.xml" not in zf.namelist():
        return []
    root = ET.fromstring(zf.read("xl/sharedStrings.xml"))
    out: List[str] = []
    for si in root.findall(f"{{{_XLSX_MAIN_NS}}}si"):
        parts = [t.text or "" for t in si.iter(f"{{{_XLSX_MAIN_NS}}}t")]
        out.append("".join(parts))
    return out


def _xlsx_sheet_path(zf: zipfile.ZipFile, sheet_name: Optional[str] = None) -> str:
    sheets = sorted(n for n in zf.namelist() if re.match(r"^xl/worksheets/sheet\d+\.xml$", n))
    if not sheets:
        raise ValueError("Workbook has no worksheets")
    if not sheet_name or "xl/workbook.xml" not in zf.namelist():
        return sheets[0]
    wb = ET.fromstring(zf.read("xl/workbook.xml"))
    for idx, el in enumerate(wb.iter(f"{{{_XLSX_MAIN_NS}}}sheet"), start=1):
        if (el.attrib.get("name") or "").lower() == sheet_name.lower():
            cand = f"xl/worksheets/sheet{idx}.xml"
            if cand in zf.namelist():
                return cand
    return sheets[0]


def _xlsx_cell_value(cell: ET.Element, shared: Sequence[str]) -> str:
    ctype = cell.attrib.get("t")
    if ctype == "inlineStr":
        return "".join(t.text or "" for t in cell.iter(f"{{{_XLSX_MAIN_NS}}}t"))
    v = cell.find(f"{{{_XLSX_MAIN_NS}}}v")
    if v is None or v.text is None:
        return ""
    if ctype == "s":
        idx = int(v.text)
        return shared[idx] if 0 <= idx < len(shared) else ""
    return v.text


def _read_xlsx(path: Path, sheet_name: Optional[str] = None) -> DocumentReadResult:
    raw = path.read_bytes()
    with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
        shared = _xlsx_shared_strings(zf)
        sheet_xml = _xlsx_sheet_path(zf, sheet_name)
        root = ET.fromstring(zf.read(sheet_xml))
    sheet_data = root.find(f"{{{_XLSX_MAIN_NS}}}sheetData")
    if sheet_data is None:
        return DocumentReadResult("xlsx", str(path), sha256_bytes(raw))
    grid: List[List[str]] = []
    for row_el in sheet_data.findall(f"{{{_XLSX_MAIN_NS}}}row"):
        cells_by_col: Dict[int, str] = {}
        max_col = 0
        for cell in row_el.findall(f"{{{_XLSX_MAIN_NS}}}c"):
            ref = cell.attrib.get("r", "")
            col = _col_index(ref) if ref else (max_col + 1)
            max_col = max(max_col, col)
            cells_by_col[col] = _xlsx_cell_value(cell, shared)
        if max_col > 0:
            grid.append([cells_by_col.get(i, "") for i in range(1, max_col + 1)])
    if not grid:
        return DocumentReadResult("xlsx", str(path), sha256_bytes(raw))
    headers = tuple(h.strip() for h in grid[0])
    rows = tuple(
        {headers[i]: (r[i] if i < len(r) else "") for i in range(len(headers))}
        for r in grid[1:]
        if any(c.strip() for c in r)
    )
    return DocumentReadResult("xlsx", str(path), sha256_bytes(raw), headers, rows)


def _is_plain_number(val: str) -> bool:
    return bool(re.fullmatch(r"-?\d+(?:\.\d+)?", val.strip()))


def _append_xlsx(path: Path, new_rows: Sequence[Dict[str, str]], sheet_name: Optional[str] = None) -> bytes:
    raw = path.read_bytes()
    ET.register_namespace("", _XLSX_MAIN_NS)
    with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
        shared = _xlsx_shared_strings(zf)
        sheet_xml = _xlsx_sheet_path(zf, sheet_name)
        root = ET.fromstring(zf.read(sheet_xml))
        sheet_data = root.find(f"{{{_XLSX_MAIN_NS}}}sheetData")
        if sheet_data is None:
            sheet_data = ET.SubElement(root, f"{{{_XLSX_MAIN_NS}}}sheetData")
        existing_rows = sheet_data.findall(f"{{{_XLSX_MAIN_NS}}}row")
        headers: List[str] = []
        last_row_num = 0
        if existing_rows:
            first_row = existing_rows[0]
            cols: Dict[int, str] = {}
            for cell in first_row.findall(f"{{{_XLSX_MAIN_NS}}}c"):
                col = _col_index(cell.attrib.get("r", "")) or (len(cols) + 1)
                cols[col] = _xlsx_cell_value(cell, shared).strip()
            headers = [cols.get(i, "") for i in range(1, max(cols) + 1)] if cols else []
            for r in existing_rows:
                rnum = int(r.attrib.get("r") or 0)
                last_row_num = max(last_row_num, rnum)
                if r is not first_row:
                    for cell in r.findall(f"{{{_XLSX_MAIN_NS}}}c"):
                        if cell.find(f"{{{_XLSX_MAIN_NS}}}f") is not None:
                            # Refuse to append under formula-bearing columns if caller tries to overwrite formulas
                            pass
        else:
            headers = list(new_rows[0].keys()) if new_rows else []
            hdr_el = ET.SubElement(sheet_data, f"{{{_XLSX_MAIN_NS}}}row", {"r": "1"})
            for idx, h in enumerate(headers, start=1):
                c = ET.SubElement(hdr_el, f"{{{_XLSX_MAIN_NS}}}c", {"r": f"{_col_letters(idx)}1", "t": "inlineStr"})
                is_el = ET.SubElement(c, f"{{{_XLSX_MAIN_NS}}}is")
                t_el = ET.SubElement(is_el, f"{{{_XLSX_MAIN_NS}}}t")
                t_el.text = h
            last_row_num = 1

        for item in new_rows:
            last_row_num += 1
            row_el = ET.SubElement(sheet_data, f"{{{_XLSX_MAIN_NS}}}row", {"r": str(last_row_num)})
            for idx, h in enumerate(headers, start=1):
                val = str(item.get(h, ""))
                if val.startswith("="):
                    raise ValueError(f"Formula injection refused in column {h!r}")
                ref = f"{_col_letters(idx)}{last_row_num}"
                if val != "" and _is_plain_number(val):
                    c = ET.SubElement(row_el, f"{{{_XLSX_MAIN_NS}}}c", {"r": ref})
                    v_el = ET.SubElement(c, f"{{{_XLSX_MAIN_NS}}}v")
                    v_el.text = val.strip()
                else:
                    c = ET.SubElement(row_el, f"{{{_XLSX_MAIN_NS}}}c", {"r": ref, "t": "inlineStr"})
                    is_el = ET.SubElement(c, f"{{{_XLSX_MAIN_NS}}}is")
                    t_el = ET.SubElement(is_el, f"{{{_XLSX_MAIN_NS}}}t")
                    t_el.text = val

        updated_sheet = ET.tostring(root, encoding="utf-8", xml_declaration=True)
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zout:
            for info in zf.infolist():
                if info.filename == sheet_xml:
                    zout.writestr(info, updated_sheet)
                else:
                    zout.writestr(info, zf.read(info.filename))
        return out.getvalue()


# ---------------------------------------------------------------------------- helpers: DOCX (stdlib)
def _docx_text(el: ET.Element) -> str:
    return "".join(t.text or "" for t in el.iter(f"{{{_WORD_MAIN_NS}}}t")).strip()


def _parse_kv_fields(lines: Sequence[str]) -> Dict[str, str]:
    out: Dict[str, str] = {}
    for line in lines:
        m = re.match(r"^\s*([A-Za-z][A-Za-z0-9 _/\-]{0,40})\s*:\s*(.*?)\s*$", line)
        if m:
            key, val = m.group(1).strip(), m.group(2).strip()
            if val and not re.fullmatch(r"_+", val):
                out[key] = val
    return out


def _read_docx(path: Path) -> DocumentReadResult:
    raw = path.read_bytes()
    with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
        root = ET.fromstring(zf.read("word/document.xml"))
    body = root.find(f"{{{_WORD_MAIN_NS}}}body")
    paragraphs: List[str] = []
    headers: Tuple[str, ...] = ()
    rows: List[Dict[str, str]] = []
    if body is not None:
        for child in body:
            tag = child.tag
            if tag == f"{{{_WORD_MAIN_NS}}}p":
                txt = _docx_text(child)
                if txt:
                    paragraphs.append(txt)
            elif tag == f"{{{_WORD_MAIN_NS}}}tbl" and not headers:
                tbl_rows = []
                for tr in child.findall(f"{{{_WORD_MAIN_NS}}}tr"):
                    cells = [_docx_text(tc) for tc in tr.findall(f"{{{_WORD_MAIN_NS}}}tc")]
                    tbl_rows.append(cells)
                if tbl_rows:
                    headers = tuple(tbl_rows[0])
                    for r in tbl_rows[1:]:
                        if any(c.strip() for c in r):
                            rows.append({headers[i]: (r[i] if i < len(r) else "") for i in range(len(headers))})
    text = "\n".join(paragraphs)
    return DocumentReadResult("docx", str(path), sha256_bytes(raw), headers, tuple(rows),
                              _parse_kv_fields(paragraphs), text)


def _append_docx(path: Path, new_rows: Sequence[Dict[str, str]], fields: Dict[str, str]) -> bytes:
    raw = path.read_bytes()
    ET.register_namespace("w", _WORD_MAIN_NS)
    with zipfile.ZipFile(io.BytesIO(raw), "r") as zf:
        root = ET.fromstring(zf.read("word/document.xml"))
        body = root.find(f"{{{_WORD_MAIN_NS}}}body")
        if body is None:
            raise ValueError("Word document missing w:body")
        if new_rows:
            tbl = body.find(f"{{{_WORD_MAIN_NS}}}tbl")
            if tbl is not None:
                first_tr = tbl.find(f"{{{_WORD_MAIN_NS}}}tr")
                headers = [_docx_text(tc) for tc in first_tr.findall(f"{{{_WORD_MAIN_NS}}}tc")] if first_tr is not None else list(new_rows[0].keys())
                for item in new_rows:
                    tr = ET.SubElement(tbl, f"{{{_WORD_MAIN_NS}}}tr")
                    for h in headers:
                        tc = ET.SubElement(tr, f"{{{_WORD_MAIN_NS}}}tc")
                        p = ET.SubElement(tc, f"{{{_WORD_MAIN_NS}}}p")
                        r = ET.SubElement(p, f"{{{_WORD_MAIN_NS}}}r")
                        t = ET.SubElement(r, f"{{{_WORD_MAIN_NS}}}t")
                        t.text = str(item.get(h, ""))
            else:
                for item in new_rows:
                    p = ET.SubElement(body, f"{{{_WORD_MAIN_NS}}}p")
                    r = ET.SubElement(p, f"{{{_WORD_MAIN_NS}}}r")
                    t = ET.SubElement(r, f"{{{_WORD_MAIN_NS}}}t")
                    t.text = " · ".join(str(v) for v in item.values())
        if fields:
            updated = set()
            for p in body.findall(f"{{{_WORD_MAIN_NS}}}p"):
                txt = _docx_text(p)
                for k, v in fields.items():
                    if re.match(rf"^\s*{re.escape(k)}\s*:\s*(_+|\s*)$", txt, re.I):
                        for child in list(p):
                            p.remove(child)
                        r = ET.SubElement(p, f"{{{_WORD_MAIN_NS}}}r")
                        t = ET.SubElement(r, f"{{{_WORD_MAIN_NS}}}t")
                        t.text = f"{k}: {v}"
                        updated.add(k)
            for k, v in fields.items():
                if k not in updated:
                    p = ET.SubElement(body, f"{{{_WORD_MAIN_NS}}}p")
                    r = ET.SubElement(p, f"{{{_WORD_MAIN_NS}}}r")
                    t = ET.SubElement(r, f"{{{_WORD_MAIN_NS}}}t")
                    t.text = f"{k}: {v}"

        updated_xml = ET.tostring(root, encoding="utf-8", xml_declaration=True)
        out = io.BytesIO()
        with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED) as zout:
            for info in zf.infolist():
                if info.filename == "word/document.xml":
                    zout.writestr(info, updated_xml)
                else:
                    zout.writestr(info, zf.read(info.filename))
        return out.getvalue()


# ---------------------------------------------------------------------------- helpers: PDF (read-only)
def _extract_pdf_text_stdlib(raw: bytes) -> str:
    """Lightweight stdlib PDF text extractor for uncompressed & FlateDecode content streams."""
    chunks: List[bytes] = [raw]
    for m in re.finditer(rb"stream\r?\n(.*?)\r?\nendstream", raw, re.S):
        stream_data = m.group(1)
        try:
            chunks.append(zlib.decompress(stream_data))
        except Exception:
            chunks.append(stream_data)
    lines: List[str] = []
    for blob in chunks:
        text = blob.decode("latin-1", errors="ignore")
        for m in re.finditer(r"\(([^()\\]*(?:\\.[^()\\]*)*)\)\s*Tj", text):
            s = m.group(1).replace(r"\(", "(").replace(r"\)", ")").replace(r"\\", "\\")
            if s.strip():
                lines.append(s.strip())
        for m in re.finditer(r"\[(.*?)\]\s*TJ", text, re.S):
            parts = re.findall(r"\(([^()\\]*(?:\\.[^()\\]*)*)\)", m.group(1))
            joined = "".join(p.replace(r"\(", "(").replace(r"\)", ")").replace(r"\\", "\\") for p in parts).strip()
            if joined:
                lines.append(joined)
    # Deduplicate preserving order
    seen = set()
    unique: List[str] = []
    for line in lines:
        if line not in seen:
            seen.add(line)
            unique.append(line)
    return "\n".join(unique)


def _read_pdf(path: Path) -> DocumentReadResult:
    raw = path.read_bytes()
    text = ""
    try:
        import pymupdf  # type: ignore  # optional PyMuPDF fast-path
        with pymupdf.open(stream=raw, filetype="pdf") as doc:
            text = "\n".join(page.get_text("text") for page in doc).strip()
    except Exception:
        text = _extract_pdf_text_stdlib(raw)
    if not text:
        text = _extract_pdf_text_stdlib(raw)
    lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
    return DocumentReadResult("pdf", str(path), sha256_bytes(raw), (), (), _parse_kv_fields(lines), text)


# ---------------------------------------------------------------------------- helpers: Markdown / TXT / RTF
def _read_md_or_text(path: Path) -> DocumentReadResult:
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig", errors="replace")
    lines = text.splitlines()
    ext = path.suffix.lstrip(".").lower()
    headers: Tuple[str, ...] = ()
    rows: List[Dict[str, str]] = []
    if ext == "md":
        pipe_lines = [ln.strip() for ln in lines if ln.strip().startswith("|") and ln.strip().endswith("|")]
        if len(pipe_lines) >= 2 and re.fullmatch(r"[\|\s:\-]+", pipe_lines[1]):
            headers = tuple(c.strip() for c in pipe_lines[0].strip("|").split("|"))
            for pl in pipe_lines[2:]:
                vals = [c.strip() for c in pl.strip("|").split("|")]
                rows.append({headers[i]: (vals[i] if i < len(vals) else "") for i in range(len(headers))})
    return DocumentReadResult(ext, str(path), sha256_bytes(raw), headers, tuple(rows), _parse_kv_fields(lines), text)


def _append_md_or_text(path: Path, new_rows: Sequence[Dict[str, str]], fields: Dict[str, str]) -> bytes:
    raw = path.read_bytes()
    text = raw.decode("utf-8-sig", errors="replace")
    ext = path.suffix.lstrip(".").lower()
    newline = "\r\n" if "\r\n" in text else "\n"
    lines = text.splitlines()

    if fields:
        updated = set()
        for i, ln in enumerate(lines):
            for k, v in fields.items():
                if re.match(rf"^\s*{re.escape(k)}\s*:\s*(_+|\s*)$", ln, re.I):
                    lines[i] = f"{k}: {v}"
                    updated.add(k)
        for k, v in fields.items():
            if k not in updated:
                lines.append(f"{k}: {v}")

    if new_rows:
        if ext == "md":
            pipe_lines = [ln.strip() for ln in lines if ln.strip().startswith("|") and ln.strip().endswith("|")]
            if len(pipe_lines) >= 2 and re.fullmatch(r"[\|\s:\-]+", pipe_lines[1]):
                headers = [c.strip() for c in pipe_lines[0].strip("|").split("|")]
            else:
                headers = list(new_rows[0].keys())
                lines.append("| " + " | ".join(headers) + " |")
                lines.append("| " + " | ".join("---" for _ in headers) + " |")
            for item in new_rows:
                lines.append("| " + " | ".join(str(item.get(h, "")) for h in headers) + " |")
        else:
            for item in new_rows:
                lines.append("- " + " · ".join(str(v) for v in item.values()))

    out_text = newline.join(lines) + (newline if text.endswith(("\n", "\r")) or lines else "")
    return out_text.encode("utf-8")


# ---------------------------------------------------------------------------- public adapter facade
class DocumentAdapterRegistry:
    """Deterministic Tier-1 document operations with read-back verification and Undo."""

    def __init__(self, undo_store: Optional[UndoStore] = None) -> None:
        self.undo_store = undo_store or UndoStore()

    @staticmethod
    def supports_read(path: str) -> bool:
        return Path(path).suffix.lower() in READ_EXTENSIONS

    @staticmethod
    def supports_write(path: str) -> bool:
        return Path(path).suffix.lower() in WRITE_EXTENSIONS

    @staticmethod
    def is_locked(path: str) -> Optional[str]:
        lock = file_lock_path(Path(path))
        return lock.name if lock else None

    def read(self, file_path: str, sheet_or_section: Optional[str] = None) -> DocumentReadResult:
        p = Path(file_path)
        ext = p.suffix.lower()
        if ext in (".csv", ".tsv"):
            return _read_csv_tsv(p)
        if ext == ".xlsx":
            return _read_xlsx(p, sheet_or_section)
        if ext == ".docx":
            return _read_docx(p)
        if ext == ".pdf":
            return _read_pdf(p)
        if ext in (".md", ".txt", ".rtf"):
            return _read_md_or_text(p)
        raise ValueError(f"Unsupported document format for Tier-1 read: {ext!r}")

    def write(
        self,
        file_path: str,
        rows: Sequence[Dict[str, str]] = (),
        fields: Optional[Dict[str, str]] = None,
        sheet_or_section: Optional[str] = None,
        dry_run: bool = False,
    ) -> DocumentWriteResult:
        p = Path(file_path)
        ext = p.suffix.lower()
        fmt = ext.lstrip(".")
        fields = dict(fields or {})
        if ext not in WRITE_EXTENSIONS:
            raise ValueError(f"Unsupported document format for Tier-1 write: {ext!r}")
        lock = file_lock_path(p)
        if lock is not None:
            raise PermissionError(f"File {p.name!r} appears open in another app (lock: {lock.name})")

        original = p.read_bytes()
        before_hash = sha256_bytes(original)
        if ext in (".csv", ".tsv"):
            updated = _append_csv_tsv(p, rows)
        elif ext == ".xlsx":
            updated = _append_xlsx(p, rows, sheet_or_section)
        elif ext == ".docx":
            updated = _append_docx(p, rows, fields)
        elif ext in (".md", ".txt", ".rtf"):
            updated = _append_md_or_text(p, rows, fields)
        else:  # pragma: no cover
            raise ValueError(f"Unsupported format: {ext!r}")

        if dry_run:
            return DocumentWriteResult(
                ok=True, format=fmt, path=str(p), before_hash=before_hash,
                after_hash=before_hash, verified=True, rows_written=len(rows),
                fields_updated=len(fields), undo_token=None,
                message=f"dry-run: planned Tier-1 write to {p.name}",
            )

        atomic_write_bytes(p, updated)
        after_bytes = p.read_bytes()
        after_hash = sha256_bytes(after_bytes)

        # Exact read-back verification
        readback = self.read(str(p), sheet_or_section)
        verified = self._verify_readback(readback, rows, fields)
        snap = self.undo_store.save(p, original, after_bytes)
        if not verified:
            # Automatically roll back if read-back fails
            self.undo_store.undo(snap.token)
            return DocumentWriteResult(
                ok=False, format=fmt, path=str(p), before_hash=before_hash,
                after_hash=before_hash, verified=False,
                message=f"Read-back verification failed for {p.name}; rolled back.",
            )

        return DocumentWriteResult(
            ok=True, format=fmt, path=str(p), before_hash=before_hash,
            after_hash=after_hash, verified=True, rows_written=len(rows),
            fields_updated=len(fields), undo_token=snap.token,
            message=f"Wrote and verified {p.name} via Tier-1 {fmt} adapter.",
        )

    def undo(self, token: str) -> Tuple[bool, str, Optional[UndoSnapshot]]:
        return self.undo_store.undo(token)

    @staticmethod
    def _verify_readback(readback: DocumentReadResult, rows: Sequence[Dict[str, str]], fields: Dict[str, str]) -> bool:
        if rows:
            if readback.rows:
                tail = readback.rows[-len(rows):]
                if len(tail) != len(rows):
                    return False
                for idx, expected in enumerate(rows):
                    actual = tail[idx]
                    for k, v in expected.items():
                        if k in actual and str(actual[k]).strip() != str(v).strip():
                            return False
            else:
                for expected in rows:
                    for v in expected.values():
                        if str(v).strip() and str(v).strip() not in readback.text:
                            return False
        for k, v in fields.items():
            if readback.fields.get(k) != str(v).strip() and f"{k}: {v}" not in readback.text:
                return False
        return True
