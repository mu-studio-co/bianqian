"""Capture diagnostics for Annotate (UX#7, second cause).

Always on and cheap: every probe/commit/first tracker verdict appends one JSON
line to ``runtime/diag/capture.jsonl``. Budget rule: append-only file writes,
**no extra iTerm2 RPCs, nothing inside a Transaction**. The log keeps roughly
the last ``KEEP`` records (trimmed once it doubles).

Privacy: records hold line numbers, timestamps, statuses and row hashes only;
never quote, snapshot or row text. ``export`` re-hashes every hash with a
one-time random salt, so equality *inside* one export survives but short rows
("1.", blank lines) cannot be reversed with a dictionary.
—— 2026-12-02
"""

from __future__ import annotations

import hashlib
import hmac
import json
import os
import platform
import re
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DIAG_DIR = ROOT / "runtime" / "diag"
LOG = DIAG_DIR / "capture.jsonl"
PROMPT_TIMING = DIAG_DIR / "prompt_timing.jsonl"  # UX#10: Lua 每次建签一行
PREDICT_STATS = DIAG_DIR / "predict_stats.json"   # UX#9 回访: 滚轮预测计数器
FOCUS_CLEAR = DIAG_DIR / "focus_clear.jsonl"      # UX#14: 因焦点清屏, Lua 每次一行
UX15 = DIAG_DIR / "ux15.json"                     # UX#15: 空划拉贴便签 按结果分桶计数
UX5_RING = DIAG_DIR / "ux5_ring.json"             # UX#15b: 划拉各阶段定长环形缓冲
TRANSITIONS = DIAG_DIR / "anchor_transitions.json"  # UX#17: 每锚最近一次判决迁移
TRANSITIONS_KEEP = 20
KEEP = 50
SCHEMA = 1

# Keys whose values are row hashes (strings or lists of strings) and must be
# re-salted on export. Anything text-like must never be recorded at all.
HASH_KEYS = {"row_hashes", "text_hash", "session"}
ALLOWED_KINDS = {"probe", "commit", "first_verdict"}


def _collapse(value: str) -> str:
    return re.sub(r"\s+", " ", value or "").strip()


def _cells(line, start: int, stop: int) -> str:
    """Selected cells of one screen row (wide glyphs occupy one cell + a blank)."""
    string_at = getattr(line, "string_at", None)
    if callable(string_at):
        out = []
        for x in range(max(0, start), max(0, stop)):
            try:
                out.append(string_at(x) or "")
            except Exception:
                break
        return "".join(out)
    return (getattr(line, "string", "") or "")[max(0, start):max(0, stop)]


def _row_parts(start, finish, first_abs, last_abs, cols):
    """(absolute_line, col_from, col_to) for each selected row."""
    parts = []
    for absolute in range(first_abs, last_abs + 1):
        a = start[1] if absolute == start[0] else 0
        b = finish[1] if absolute == finish[0] else cols
        parts.append((absolute, a, b))
    return parts


def audit_selection(quote_text: str, coord_range, first_visible: int,
                    screen, cols: int, normalize=None) -> dict:
    """Does the selection's own text agree with the screen rows we hash?

    Returns only verdicts and row offsets, never text:
      match    — every non-blank selected row appears in the quote
      mismatch — some row does not; ``offsets`` lists row shifts (≤3) at which
                 the same column ranges *would* agree with the quote
      unknown  — nothing comparable (all blank / off screen)
    """
    normalize = normalize or (lambda s: s)
    start = (int(coord_range.start.y), int(coord_range.start.x))
    finish = (int(coord_range.end.y), int(coord_range.end.x))
    if start > finish:
        start, finish = finish, start
    first_abs, last_abs = start[0], finish[0]
    if last_abs > first_abs and finish[1] == 0:
        last_abs -= 1
        finish = (last_abs, cols)
    quote = _collapse(normalize(quote_text))
    parts = _row_parts(start, finish, first_abs, last_abs, cols)
    rows_on_screen = int(getattr(screen, "number_of_lines", 0))

    def verdicts(shift):
        out = []
        for absolute, a, b in parts:
            row = absolute - first_visible + shift
            if not 0 <= row < rows_on_screen:
                out.append("offscreen")
                continue
            text = _collapse(normalize(_cells(screen.line(row), a, b)))
            if not text:
                out.append("blank")
            else:
                out.append("match" if text in quote else "mismatch")
        return out

    rows = verdicts(0)
    comparable = [v for v in rows if v in {"match", "mismatch"}]
    if not comparable or not quote:
        return {"verdict": "unknown", "rows": rows}
    if "mismatch" not in comparable:
        return {"verdict": "match", "rows": rows}
    # Candidate shifts where the same column ranges agree with the quote,
    # strongest first (more matched rows, then nearer); blanks prove nothing.
    candidates = []
    for distance in range(1, rows_on_screen):
        for shift in (distance, -distance):
            trial = verdicts(shift)
            if "mismatch" in trial or "offscreen" in trial:
                continue
            matched = trial.count("match")
            if matched:
                candidates.append((-matched, distance, shift))
    candidates.sort()
    return {"verdict": "mismatch", "rows": rows,
            "offsets": [shift for _, _, shift in candidates[:3]]}


def _trim(lines: list[str]) -> None:
    DIAG_DIR.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".capture.", dir=DIAG_DIR)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.writelines(lines[-KEEP:])
    os.replace(tmp, LOG)


def record(kind: str, **fields) -> None:
    """Append one record. Diagnostics must never break the real path."""
    try:
        if kind not in ALLOWED_KINDS:
            return
        entry = {"v": SCHEMA, "kind": kind, "ts": round(time.time(), 3), **fields}
        line = json.dumps(entry, ensure_ascii=False, sort_keys=True) + "\n"
        DIAG_DIR.mkdir(parents=True, exist_ok=True)
        with open(LOG, "a", encoding="utf-8") as handle:
            handle.write(line)
        if LOG.stat().st_size > KEEP * 2 * 1200:
            lines = LOG.read_text(encoding="utf-8").splitlines(keepends=True)
            if len(lines) > KEEP * 2:
                _trim(lines)
    except Exception:
        pass


def read_records(limit: int = KEEP) -> list[dict]:
    try:
        lines = LOG.read_text(encoding="utf-8").splitlines()
    except (FileNotFoundError, OSError):
        return []
    out = []
    for line in lines[-max(1, int(limit)):]:
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(item, dict) and item.get("kind") in ALLOWED_KINDS:
            out.append(item)
    return out


_ENUM = re.compile(r"^[A-Za-z0-9_-]{1,32}$")


def read_prompt_timing(limit: int = KEEP) -> list[dict]:
    """建签时序(Lua 写): 只放行数字/null/短枚举, 别的字段一律丢。"""
    return _read_enum_jsonl(PROMPT_TIMING, limit)


def read_focus_clear(limit: int = KEEP) -> list[dict]:
    """UX#14 因焦点清屏记录(Lua 写): 同一套放行规则。"""
    return _read_enum_jsonl(FOCUS_CLEAR, limit)


def read_ux5_ring() -> list[dict]:
    """UX#15b 划拉阶段环(Lua 写): 只放行 stage/detail/zone/ev 枚举与时刻 t。"""
    try:
        item = json.loads(UX5_RING.read_text(encoding="utf-8"))
    except (FileNotFoundError, OSError, json.JSONDecodeError):
        return []
    ring = item.get("ring") if isinstance(item, dict) else None
    if not isinstance(ring, list):
        return []
    out = []
    for entry in ring[-20:]:
        if not isinstance(entry, dict):
            continue
        clean = {}
        for key in ("stage", "detail", "zone", "ev"):  # ev: UX#16 拒单焦点现场枚举
            value = entry.get(key)
            if isinstance(value, str) and _ENUM.match(value):
                clean[key] = value
        t = entry.get("t")
        if isinstance(t, (int, float)) and not isinstance(t, bool):
            clean["t"] = t
        if "stage" in clean:
            out.append(clean)
    return out


_ANCHOR_ID = re.compile(r"^[A-Za-z0-9_-]{1,40}$")


def _verdict(entry) -> tuple:
    """tracker 判决 → (status, reason); 只认枚举, 别的一律当没有。"""
    if not isinstance(entry, dict):
        return None, None
    status, reason = entry.get("status"), entry.get("reason")
    return (status if isinstance(status, str) and _ENUM.match(status) else None,
            reason if isinstance(reason, str) and _ENUM.match(reason) else None)


def note_transitions(previous, current, now: float | None = None) -> bool:
    """UX#17 迁移小灯: 比对 tracker 上一份与这一份判决, 每锚只留最近一次
    status/reason 迁移(from/to/reason/t/n)。整文件覆盖, 最多 TRANSITIONS_KEEP 锚。
    只在 tracker 本来就要写盘(判决变了)时被调用; 诊断永不打断真路径。"""
    try:
        prev = previous if isinstance(previous, dict) else {}
        cur = current if isinstance(current, dict) else {}
        changes = {}
        for anchor_id, entry in cur.items():
            if not isinstance(anchor_id, str) or not _ANCHOR_ID.match(anchor_id):
                continue
            new, old = _verdict(entry), _verdict(prev.get(anchor_id))
            if new[0] is None or new == old:
                continue
            changes[anchor_id] = (old, new)
        if not changes:
            return False
        try:
            book = json.loads(TRANSITIONS.read_text(encoding="utf-8"))
        except (FileNotFoundError, OSError, json.JSONDecodeError):
            book = {}
        items = book.get("anchors") if isinstance(book, dict) else None
        items = dict(items) if isinstance(items, dict) else {}
        t = round(time.time() if now is None else now, 3)
        for anchor_id, (old, new) in changes.items():
            last = items.get(anchor_id)
            count = last.get("n") if isinstance(last, dict) else 0
            item = {"from": old[0] or "none", "to": new[0], "t": t,
                    "n": (count if isinstance(count, int) and not isinstance(count, bool) else 0) + 1}
            if new[1]:
                item["reason"] = new[1]
            items[anchor_id] = item
        newest = sorted(items.items(), key=lambda kv: kv[1].get("t", 0)
                        if isinstance(kv[1], dict) else 0, reverse=True)[:TRANSITIONS_KEEP]
        DIAG_DIR.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".transitions.", dir=DIAG_DIR)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump({"v": 1, "anchors": dict(newest)}, handle, sort_keys=True)
        os.replace(tmp, TRANSITIONS)
        return True
    except Exception:
        return False


def read_anchor_transitions() -> dict:
    """UX#17 导出: 只放行 锚 id → from/to/reason 枚举 + t/n 数字。"""
    try:
        book = json.loads(TRANSITIONS.read_text(encoding="utf-8"))
    except (FileNotFoundError, OSError, json.JSONDecodeError):
        return {}
    items = book.get("anchors") if isinstance(book, dict) else None
    out = {}
    for anchor_id, entry in (items.items() if isinstance(items, dict) else []):
        if not isinstance(anchor_id, str) or not _ANCHOR_ID.match(anchor_id) \
                or not isinstance(entry, dict):
            continue
        clean = {}
        for key in ("from", "to", "reason"):
            value = entry.get(key)
            if isinstance(value, str) and _ENUM.match(value):
                clean[key] = value
        for key in ("t", "n"):
            value = entry.get(key)
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                clean[key] = value
        if "to" in clean:
            out[anchor_id] = clean
        if len(out) >= TRANSITIONS_KEEP:
            break
    return out


def _read_enum_jsonl(source: Path, limit: int) -> list[dict]:
    try:
        lines = source.read_text(encoding="utf-8").splitlines()
    except (FileNotFoundError, OSError):
        return []
    out = []
    for line in lines[-max(1, int(limit)):]:
        try:
            item = json.loads(line)
        except json.JSONDecodeError:
            continue
        if not isinstance(item, dict):
            continue
        clean = {}
        for key, value in item.items():
            if not isinstance(key, str) or isinstance(value, bool):
                continue
            if value is None or isinstance(value, (int, float)):
                clean[key] = value
            elif isinstance(value, str) and _ENUM.match(value):
                clean[key] = value
        out.append(clean)
    return out


def read_predict_stats() -> dict | None:
    """滚轮预测计数(Lua 写): 顶层只放数字, blocked 子表只放 枚举→数字。"""
    return _read_counter_json(PREDICT_STATS, "blocked")


def read_ux15() -> dict | None:
    """UX#15 空划拉计数(Lua 写): 顶层只放数字, counts 子表只放 枚举→数字。"""
    return _read_counter_json(UX15, "counts")


def _read_counter_json(source: Path, sub: str) -> dict | None:
    try:
        item = json.loads(source.read_text(encoding="utf-8"))
    except (FileNotFoundError, OSError, json.JSONDecodeError):
        return None
    if not isinstance(item, dict):
        return None
    out = {}
    for key, value in item.items():
        if not isinstance(key, str) or isinstance(value, bool):
            continue
        if isinstance(value, (int, float)):
            out[key] = value
        elif key == sub and isinstance(value, dict):
            out[sub] = {k: v for k, v in value.items()
                              if isinstance(k, str) and _ENUM.match(k)
                              and isinstance(v, (int, float)) and not isinstance(v, bool)}
    return out


def _salted(salt: bytes, value):
    if isinstance(value, list):
        return [_salted(salt, item) for item in value]
    if isinstance(value, str):
        return hmac.new(salt, value.encode("utf-8"), hashlib.sha256).hexdigest()[:12]
    return value


def _scrub(value, salt: bytes):
    if isinstance(value, dict):
        return {key: (_salted(salt, item) if key in HASH_KEYS else _scrub(item, salt))
                for key, item in value.items()}
    if isinstance(value, list):
        return [_scrub(item, salt) for item in value]
    return value


def build_export(limit: int = KEEP, salt: bytes | None = None) -> dict:
    salt = salt or os.urandom(16)
    return {
        "annotate_diagnostics": SCHEMA,
        "exported_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "environment": {
            "python": platform.python_version(),
            "macos": platform.mac_ver()[0],
            "bridge_mtime": int((ROOT / "overlay_bridge.py").stat().st_mtime)
            if (ROOT / "overlay_bridge.py").exists() else None,
        },
        "privacy": "row hashes re-salted per export; no quote/snapshot/row text",
        "records": [_scrub(item, salt) for item in read_records(limit)],
        "prompt_timing": read_prompt_timing(limit),
        "predict_stats": read_predict_stats(),
        "focus_clear": read_focus_clear(limit),
        "ux15": read_ux15(),
        "ux5_ring": read_ux5_ring(),
        "anchor_transitions": read_anchor_transitions(),
    }


def export(out_dir: Path | None = None, limit: int = KEEP) -> Path:
    out_dir = Path(out_dir or Path.home() / "Desktop")
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / time.strftime("annotate-diagnostics-%Y%m%d-%H%M%S.json")
    fd, tmp = tempfile.mkstemp(prefix=".annotate-diag.", dir=out_dir)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(build_export(limit), handle, ensure_ascii=False, indent=2)
        handle.write("\n")
    os.replace(tmp, path)
    return path
