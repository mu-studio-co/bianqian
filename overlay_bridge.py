#!/usr/bin/env python3
"""One-shot bridge between Hammerspoon hotkeys and iTerm2's Python API.

Hammerspoon owns interaction and drawing. This helper owns iTerm operations:
inspect the active selection, persist an anchor, send replies, and clear them.
Every invocation prints exactly one JSON object for the Lua callback.
"""

from __future__ import annotations

import argparse
import asyncio
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import unicodedata
import uuid
from pathlib import Path

import iterm2

import anchor_store
import capture_diag
import orphan_gc


ROOT = Path(__file__).resolve().parent
RUNTIME = ROOT / "runtime"
PENDING = RUNTIME / "pending_selection.json"
STATE = RUNTIME / "iterm_state.json"
TRACK_INTERVAL = 0.16  # 6.25 Hz idle cadence (unchanged since WP3).
# UX#9 自适应轮询: 画面在动(判决/可见行变了, 或 Lua 报了滚轮) → 快档 ~14Hz,
# 末次变动后 TRACK_FAST_HOLD 秒退回闲档。闲时开销与改前持平(多一次 stat)。
TRACK_FAST_INTERVAL = 0.125  # 8Hz: 实测快档比闲档每核 +3.1%; 10Hz +5.8%、14Hz +7% 超预算
TRACK_FAST_HOLD = 1.5
SCROLL_HINT = RUNTIME / "scroll_hint"  # Lua 收到滚轮就 touch; 只看 mtime
TRACK_RESCUE_RADIUS = 3
RELOCATE_TIMEOUT = 1.5  # UX#7: 落锚重定位的总预算, 超时即按原坐标落锚(批注不丢)


# Unicode separators that Python/Unicode classify as whitespace are converted
# below via ``isspace``/category Z*. These format characters need an explicit
# policy because terminal selection APIs sometimes retain them invisibly.
_QUOTE_SPACE_FORMATS = {
    "\x00",   # this iTerm2 host uses NUL for both terminal blanks and padding
    "\u200b",  # ZERO WIDTH SPACE: a word boundary here
}
_QUOTE_DROP_FORMATS = {"\u00ad", "\u2060", "\ufeff"}  # presentation only


def normalize_quote_text(value: str) -> tuple[str, list[dict]]:
    """Return stable, one-line quote text plus a replacement audit trail.

    Preserve real letters (including ``ø``) and script-shaping joiners. Map
    Unicode space/line/paragraph separators and U+200B to ASCII space; drop
    NUL to ASCII space; drop the remaining C0/C1 controls plus
    presentation-only soft-hyphen/word-joiner/BOM; collapse runs and trim.
    """
    output = []
    replacements = []
    pending_space = False
    for index, char in enumerate(value):
        category = unicodedata.category(char)
        if char.isspace() or category[0] == "Z" or char in _QUOTE_SPACE_FORMATS:
            pending_space = bool(output)
            if char != " ":
                replacements.append({
                    "index": index,
                    "from": f"U+{ord(char):04X}",
                    "name": unicodedata.name(char, "UNKNOWN"),
                    "action": "space",
                })
            continue
        if char in _QUOTE_DROP_FORMATS or category == "Cc":
            replacements.append({
                "index": index,
                "from": f"U+{ord(char):04X}",
                "name": unicodedata.name(char, "UNKNOWN"),
                "action": "drop-control" if category == "Cc" else "drop",
            })
            continue
        if pending_space:
            output.append(" ")
            pending_space = False
        output.append(char)
    return "".join(output), replacements


def terminal_row_hash(value: str) -> str:
    """Stable signature for one terminal row across iTerm blank encodings."""
    # Terminal renderers may expose the same glyph as either a precomposed
    # code point or a base character plus combining mark. Canonicalize before
    # the existing whitespace/control normalization so capture and polling
    # cannot disagree solely because of Unicode representation.
    canonical = unicodedata.normalize("NFC", value or "")
    normalized, _ = normalize_quote_text(canonical)
    return hashlib.sha256(normalized.encode("utf-8")).hexdigest()[:20]


def selection_line_signatures(
        coord_range, first_visible: int, overflow: int, screen) -> dict:
    """Capture absolute row identities for the selected terminal cells.

    A selection ending at column zero of the next line has no cells on that
    final line (the same EOL rule used by WP9's highlight geometry).
    """
    start = (int(coord_range.start.y), int(coord_range.start.x))
    finish = (int(coord_range.end.y), int(coord_range.end.x))
    if start > finish:
        start, finish = finish, start
    first_abs, last_abs = start[0], finish[0]
    if last_abs > first_abs and finish[1] == 0:
        last_abs -= 1
    rows = []
    for absolute_line in range(first_abs, last_abs + 1):
        visible_row = absolute_line - first_visible
        if 0 <= visible_row < screen.number_of_lines:
            rows.append({
                "absolute_line": absolute_line,
                "capture_visible_row": visible_row,
                "text_hash": terminal_row_hash(screen.line(visible_row).string),
            })
    return {
        "version": 1,
        "first_visible_at_capture": first_visible,
        "overflow_at_capture": overflow,
        "rows": rows,
    }


def evaluate_anchor_tracking(anchor: dict, line_info: dict,
                             visible_hashes: dict[int, str],
                             prior_rescue: int = 0,
                             allow_viewport_search: bool = False) -> dict:
    """Pure WP3 anchor evaluator, separated for deterministic tests."""
    evidence = anchor.get("line_signatures")
    rows = evidence.get("rows") if isinstance(evidence, dict) else None
    if not isinstance(rows, list) or not rows:
        return {"status": "legacy"}

    overflow = int(line_info["overflow"])
    first_visible = int(line_info["first_visible"])
    screen_rows = int(line_info["rows"])
    parsed = []
    for item in rows:
        try:
            parsed.append((
                int(item["absolute_line"]),
                int(item["capture_visible_row"]),
                str(item["text_hash"]),
            ))
        except (KeyError, TypeError, ValueError):
            return {"status": "stale", "reason": "invalid-signature"}
    prior_rescue = int(prior_rescue)
    capture_first = int(evidence.get("first_visible_at_capture", first_visible))
    viewport_mode = allow_viewport_search and first_visible == capture_first
    if not viewport_mode:
        prior_rescue = max(-TRACK_RESCUE_RADIUS,
                           min(prior_rescue, TRACK_RESCUE_RADIUS))
    effective = [(absolute + prior_rescue, capture_row, expected)
                 for absolute, capture_row, expected in parsed]
    if (not viewport_mode
            and any(absolute < overflow for absolute, _, _ in effective)):
        return {"status": "dead", "reason": "scrollback-trimmed"}

    visible = [item for item in effective
               if 0 <= item[0] - first_visible < screen_rows]
    if not visible and not viewport_mode:
        return {"status": "hidden", "reason": "offscreen"}

    if visible and all(visible_hashes.get(absolute) == expected
           for absolute, _, expected in visible):
        current_row = visible[0][0] - first_visible
        delta = current_row - visible[0][1]
        return {
            "status": "visible" if len(visible) == len(parsed) else "partial",
            "visible_delta": delta,
            "rescue_delta": prior_rescue,
            **({"rescued": True} if prior_rescue else {}),
        }

    # Resize/reflow can move a whole anchor by a few physical rows. In a
    # full-screen TUI, however, scroll gestures often redraw different text
    # onto the *same* alternate-screen rows while first_visible never moves.
    # There the absolute coordinate is a physical cell, not a logical line,
    # so search the whole viewport. In both modes rescue only a unique match.
    shifts = range(-TRACK_RESCUE_RADIUS, TRACK_RESCUE_RADIUS + 1)
    if viewport_mode:
        first_absolute = min(item[0] for item in parsed)
        last_absolute = max(item[0] for item in parsed)
        min_shift = first_visible - first_absolute
        max_shift = first_visible + screen_rows - 1 - last_absolute
        shifts = range(min_shift, max_shift + 1)
    candidates = []
    for shift in shifts:
        if shift == prior_rescue:
            continue
        if all(0 <= absolute + shift - first_visible < screen_rows
               and visible_hashes.get(absolute + shift) == expected
               for absolute, _, expected in parsed):
            candidates.append(shift)
    if len(candidates) == 1:
        shift = candidates[0]
        delta = parsed[0][0] + shift - first_visible - parsed[0][1]
        return {
            "status": "visible",
            "visible_delta": delta,
            "rescue_delta": shift,
            "rescued": True,
            **({"viewport_rescued": True} if viewport_mode else {}),
        }
    if viewport_mode:
        reason = ("viewport-signature-ambiguous" if len(candidates) > 1
                  else "viewport-signature-missing")
        return {"status": "hidden", "reason": reason}
    return {"status": "stale", "reason": "signature-mismatch"}


# —— UX#7 落锚重定位 (2026-12-01) ————————————————————————————
# 病灶: 落锚 → tracker 首次判决之间, 新锚 tracking 为 nil, Lua 按捕获坐标画;
# 输入窗开着时屏幕已被推走 → 高亮趴错位置。落锚那一刻用 WP3 同一套签名机器
# 在当前屏重定位一次: 唯一命中才认, 整组平移; 认不出就标记, Lua 宁不画。

def relocate_pending(pending: dict, line_info: dict, visible_hashes: dict,
                     viewport_search: bool) -> tuple[dict, dict]:
    """纯函数。返回 (要入账的 pending, relocation 记录)。

    relocation.status:
      unchanged — 原位命中, pending 原样返回(快速路径, 零改写)
      moved     — 唯一命中新位置, 坐标/签名/像素 span 整组平移 delta 行
      legacy    — 没有签名证据(旧调用), 原样
      stale / hidden / dead — 当前屏认不出, 原坐标入账, Lua 据此不画
    """
    evidence = pending.get("line_signatures")
    if not isinstance(evidence, dict) or not evidence.get("rows"):
        return pending, {"status": "legacy"}
    verdict = evaluate_anchor_tracking(
        {"line_signatures": evidence}, line_info, visible_hashes,
        0, allow_viewport_search=viewport_search,
    )
    status = verdict.get("status")
    if status not in {"visible", "partial"}:
        return pending, {"status": status, "reason": verdict.get("reason")}
    delta = int(verdict.get("visible_delta", 0))
    shift = int(verdict.get("rescue_delta", 0))
    first_visible = int(line_info["first_visible"])
    capture_first = int(evidence.get("first_visible_at_capture", first_visible))
    if delta == 0 and shift == 0 and first_visible == capture_first:
        return pending, {"status": "unchanged", "coverage": status}

    out = dict(pending)
    coord = pending.get("coord") or {}
    out["coord"] = {
        key: {**coord[key], "visible_row": int(coord[key]["visible_row"]) + delta}
        for key in ("start", "end") if isinstance(coord.get(key), dict)
    }
    raw = pending.get("raw_abs_y")
    if isinstance(raw, dict):
        out["raw_abs_y"] = {k: int(v) + shift for k, v in raw.items()}
    rows = []
    for item in evidence["rows"]:
        moved = dict(item)
        moved["absolute_line"] = int(item["absolute_line"]) + shift
        moved["capture_visible_row"] = moved["absolute_line"] - first_visible
        rows.append(moved)
    # 以落锚时为新"捕获时刻": tracker 接手后首判 delta=0, 与本次结论一致不打架
    out["line_signatures"] = {
        **evidence,
        "first_visible_at_capture": first_visible,
        "overflow_at_capture": int(line_info.get("overflow", 0)),
        "rows": rows,
    }
    spans = pending.get("selection_spans")
    if isinstance(spans, dict) and isinstance(spans.get("rows"), list):
        out["selection_spans"] = {
            **spans,
            "rows": [{**row, "visible_row": int(row["visible_row"]) + delta}
                     if isinstance(row, dict) and "visible_row" in row else row
                     for row in spans["rows"]],
        }
    return out, {"status": "moved", "delta": delta, "rescue_delta": shift,
                 "coverage": status}


def _tracker_viewport_policy(session_id: str):
    """tracker 已为本会话判过 viewport_search 就沿用(同一口径, 零额外成本)。"""
    try:
        state = json.loads(STATE.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return None
    tracking = state.get("scroll_tracking")
    if isinstance(tracking, dict) and tracking.get("session_id") == session_id:
        return bool(tracking.get("viewport_search"))
    return None


async def _relocate_live(connection, pending: dict):
    app = await iterm2.async_get_app(connection)
    session = app.get_session_by_id(pending["session_id"])
    if session is None:
        return pending, {"status": "skipped", "reason": "session-not-found"}
    viewport_search = _tracker_viewport_policy(pending["session_id"])
    if viewport_search is None:
        context = await _capture_terminal_context(connection, session)
        viewport_search = bool(context.get("outer_alternate")
                               or context.get("baseline_alternate"))
    grid = session.grid_size
    async with iterm2.Transaction(connection):
        line = await session.async_get_line_info()
        rows = int(grid.height) if grid else int(line.mutable_area_height)
        first_visible = int(line.first_visible_line_number)
        contents = await session.async_get_contents(first_visible, rows)
    hashes = {first_visible + offset: terminal_row_hash(item.string)
              for offset, item in enumerate(contents)}
    info = {"first_visible": first_visible, "overflow": int(line.overflow),
            "rows": rows}
    return relocate_pending(pending, info, hashes, viewport_search)


async def relocate_for_commit_async(pending: dict, connection) -> tuple[dict, dict]:
    """同 relocate_for_commit, 但复用已有连接(守护进程)。失败/超时一律 skipped。"""
    started = time.monotonic()
    try:
        out, relocation = await asyncio.wait_for(
            _relocate_live(connection, pending), RELOCATE_TIMEOUT)
    except asyncio.CancelledError:
        raise
    except Exception as exc:
        out, relocation = pending, {"status": "skipped", "reason": type(exc).__name__}
    relocation["ms"] = round((time.monotonic() - started) * 1000)
    return out, relocation


def relocate_for_commit(pending: dict, runner=None) -> tuple[dict, dict]:
    """连 iTerm 重定位; 任何失败/超时都退回原坐标(status=skipped), 批注绝不因此丢。"""
    started = time.monotonic()
    box = {}

    async def job(connection):
        box["result"] = await asyncio.wait_for(
            _relocate_live(connection, pending), RELOCATE_TIMEOUT)

    try:
        (runner or iterm2.run_until_complete)(job)
        result = box.get("result")
        if result is None:
            raise RuntimeError("no-result")
        out, relocation = result
    except BaseException as exc:  # SystemExit 来自 run_until_complete 连接被拒
        if isinstance(exc, KeyboardInterrupt):
            raise
        out, relocation = pending, {"status": "skipped",
                                    "reason": type(exc).__name__}
    relocation["ms"] = round((time.monotonic() - started) * 1000)
    return out, relocation


def quote_codepoint_diagnostic(raw: str, normalized: str, replacements: list[dict]):
    """Small forensic sample; never stores a second copy of the raw quote."""
    unusual = []
    seen = set()
    for char in raw:
        if ord(char) < 128 or char in seen:
            continue
        seen.add(char)
        unusual.append({
            "code": f"U+{ord(char):04X}",
            "name": unicodedata.name(char, "UNKNOWN"),
            "category": unicodedata.category(char),
        })
        if len(unusual) >= 24:
            break
    return {
        "raw_length": len(raw),
        "normalized_length": len(normalized),
        "raw_codepoints": [f"U+{ord(char):04X}" for char in raw[:96]],
        "unusual_codepoints": unusual,
        "replacements": replacements[:48],
        "replacement_count": len(replacements),
    }


_GC_EXTRA: dict = {}  # I1: gc 摘要随本次唯一一条 emit 带回 Lua


def emit(**payload):
    print(json.dumps({**_GC_EXTRA, **payload}, ensure_ascii=False))


def _gc_quietly(app):
    """I1 残锚清理: 挂在用户主动动作上顺手跑; 任何失败都不许挡主流程。"""
    try:
        live, ok = orphan_gc.live_ids_from_app(app, anchor_store.all_sessions())
        summary = orphan_gc.run_gc(live, enumeration_ok=ok)
        if summary["archived"]:
            _GC_EXTRA["archived"] = summary["archived"]
    except Exception as exc:  # noqa: BLE001 — fail-closed, 账本原样
        _GC_EXTRA["gc_error"] = type(exc).__name__


def atomic_json_write(path: Path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(tmp_name, path)
    finally:
        if os.path.exists(tmp_name):
            os.unlink(tmp_name)


def merge_state(update):
    current = {}
    try:
        current = json.loads(STATE.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        pass
    current.update(update)
    current["updated_at"] = time.strftime("%Y-%m-%d %H:%M:%S")
    atomic_json_write(STATE, current)


def active_session(app):
    window = app.current_terminal_window
    if not window or not window.current_tab:
        return None
    return window.current_tab.current_session


def _metric_context(app, expected_session_id):
    """Return one internally-related active window/tab/session context.

    ``App.current_terminal_window`` is deliberately resolved only here.  A
    probe performs several awaits, so mixing its original ``session`` with a
    newly-focused window would otherwise create a plausible but invalid
    geometry snapshot.  Non-plain layouts are marked as split so Lua fails
    closed: ``Tab.sessions`` excludes floating/minimized panes, while
    ``Tab.all_sessions`` includes them.
    """
    window = app.current_terminal_window
    tab = window.current_tab if window else None
    session = tab.current_session if tab else None
    if not window or not tab or not session:
        return None
    if session.session_id != expected_session_id:
        return None
    if session.window is None or session.window.window_id != window.window_id:
        return None
    if session.tab is None or session.tab.tab_id != tab.tab_id:
        return None
    visible_ids = {item.session_id for item in tab.sessions}
    all_ids = {item.session_id for item in tab.all_sessions}
    split = session.session_id not in visible_ids or len(all_ids) != 1
    return window, tab, session, split


def _session_geometry(session):
    frame = session.frame  # api_pb2.Frame | None (None when buried)
    if frame is None:
        return None
    size = frame.size
    grid = session.grid_size
    if (size.width <= 0 or size.height <= 0 or not grid
            or grid.width <= 0 or grid.height <= 0):
        return None
    return {
        "session_frame": {
            "x": float(frame.origin.x),
            "y": float(frame.origin.y),
            "w": float(size.width),
            "h": float(size.height),
        },
        "grid": {"cols": grid.width, "rows": grid.height},
    }


async def runtime_metrics(connection, expected_session_id):
    """WP7 (2026-11-25, rev C): capture one coherent geometry snapshot
    of everything the Lua side needs to derive vertical geometry at draw time
    instead of trusting constants calibrated on one machine (AGENTS.md Bug#3).

    - session_frame: the session view's frame in points, from the iTerm2
      SessionSummary — grid plus iTerm2's small inner margins, origin in the
      window's bottom-left coordinate convention, so chrome *below* the
      session (bottom status/tab bar) shows up in ``y``.
    - window_size: the window frame size from the iTerm2 API at the same
      moment; the Lua side compares it against the live Hammerspoon frame to
      reject stale snapshots after a resize.
    - grid: rows/cols at the same moment (kept inside the snapshot so the
      pieces can never drift apart).
    - split: explicit non-plain-layout flag. Split, floating and minimized
      panes are all rejected because their session frame is not a safe proxy
      for the whole Hammerspoon window.

    A fresh app model is taken after the selection work.  After the awaited
    window-frame read, active IDs and session geometry are sampled again; any
    focus/layout/grid movement makes the whole snapshot ``None``.  This is a
    coherent, fail-closed snapshot rather than a promise that iTerm2 exposes
    a transaction across its separate RPCs.
    """
    try:
        app = await iterm2.async_get_app(connection)
        before = _metric_context(app, expected_session_id)
        if before is None:
            return None
        window, tab, session, split = before
        geometry = _session_geometry(session)
        if geometry is None:
            return None
        win_frame = await window.async_get_frame()
        if win_frame.size.width <= 0 or win_frame.size.height <= 0:
            return None

        # Re-fetch instead of trusting the model captured before the await.
        # A focus switch or layout/grid update invalidates the entire sample.
        app_after = await iterm2.async_get_app(connection)
        after = _metric_context(app_after, expected_session_id)
        if after is None:
            return None
        window_after, tab_after, session_after, split_after = after
        geometry_after = _session_geometry(session_after)
        if (window_after.window_id != window.window_id
                or tab_after.tab_id != tab.tab_id
                or split_after != split
                or geometry_after != geometry):
            return None

        result = {
            **geometry,
            "window_size": {
                "w": float(win_frame.size.width),
                "h": float(win_frame.size.height),
            },
            "split": split,
            "session_id": session.session_id,
            "window_id": window.window_id,
            "tab_id": tab.tab_id,
            "ts": time.time(),
        }
        return result
    except Exception:
        return None


async def probe_result(connection, gesture=None) -> dict:
    """probe 本体: 返回要回给 Lua 的结果(一次性入口 emit 它, 守护进程按行回它)。"""
    app = await iterm2.async_get_app(connection)
    _gc_quietly(app)
    session = active_session(app)
    if not session:
        return dict(ok=False, error="no-active-session")

    # UX#7 第二病因: 选区坐标/选区文字/屏幕/行号必须同一瞬间取。原先前两者在
    # Transaction 外, Claude Code(Ink) 原地重绘夹在中间时, 坐标是 t0 的、签名
    # hash 却是 t1 同一绝对行上的别的字 → 錨"自洽地"指错行。(2026-12-02)
    started = time.monotonic()
    async with iterm2.Transaction(connection):
        selection = await session.async_get_selection()
        raw_text = await session.async_get_selection_text(selection) or ""
        screen = await session.async_get_screen_contents()
        line_info = await session.async_get_line_info()
    read_ms = round((time.monotonic() - started) * 1000)
    text, quote_replacements = normalize_quote_text(raw_text)
    subselections = getattr(selection, "subSelections", None) or []
    if not text or not subselections:
        return dict(ok=False, error="no-selection")

    coord_range = subselections[0].windowedCoordRange.coordRange
    first_visible = line_info.first_visible_line_number
    start_row = coord_range.start.y - first_visible
    end_row = coord_range.end.y - first_visible
    lo_row = min(start_row, end_row)
    hi_row = max(start_row, end_row)
    if hi_row < 0 or lo_row >= screen.number_of_lines:
        return dict(ok=False, error="selection-offscreen")

    lo_row = max(lo_row, 0)
    hi_row = min(hi_row, screen.number_of_lines - 1)
    snapshots = [screen.line(row).string for row in range(lo_row, hi_row + 1)]
    quote = text if len(text) <= 300 else text[:300] + "…"
    grid = session.grid_size  # api_pb2.Size | None — 用 .width/.height, 不可下标 (11/16 评审终验修)
    grid_info = {"cols": grid.width, "rows": grid.height} if grid else None
    diag_id = uuid.uuid4().hex[:10]
    pending = {
        "diag_id": diag_id,
        "session_id": session.session_id,
        "coord": {
            "start": {"col": coord_range.start.x, "visible_row": start_row},
            "end": {"col": coord_range.end.x, "visible_row": end_row},
        },
        "raw_abs_y": {"start": coord_range.start.y, "end": coord_range.end.y},
        "snapshot": "\n".join(snapshots),
        "line_signatures": selection_line_signatures(
            coord_range, first_visible, line_info.overflow, screen
        ),
        "quote": quote,
        "quote_text_diagnostic": quote_codepoint_diagnostic(
            raw_text, text, quote_replacements
        ),
        "grid": grid_info,
        "ts": time.time(),
    }
    atomic_json_write(PENDING, pending)
    _diag_probe(diag_id, session.session_id, pending, raw_text, coord_range,
                first_visible, line_info, screen, grid_info, read_ms, gesture)
    # metrics may be None (old iTerm2, buried session, API hiccup): write it
    # anyway so stale metrics from another window state never linger — the
    # Lua side then simply falls back to the calibrated constants.
    metrics = await runtime_metrics(connection, session.session_id)
    merge_state({
        "session_id": session.session_id,
        "grid": metrics["grid"] if metrics else pending["grid"],
        "metrics": metrics,
    })
    return dict(ok=True, quote=quote, session_id=session.session_id)


async def probe_selection(connection, gesture=None):
    emit(**await probe_result(connection, gesture))


def _clean_gesture(gesture) -> dict | None:
    """Lua 传来的拖拽证据只收数字(像素行号/毫秒), 别的一律丢。"""
    if not isinstance(gesture, dict):
        return None
    out = {key: value for key, value in gesture.items()
           if isinstance(key, str) and isinstance(value, (int, float))
           and not isinstance(value, bool)}
    return out or None


def _diag_probe(diag_id, session_id, pending, raw_text, coord_range,
                first_visible, line_info, screen, grid_info, read_ms, gesture):
    try:
        signatures = pending.get("line_signatures") or {}
        cols = int((grid_info or {}).get("cols") or 0) or 10_000
        capture_diag.record(
            "probe", diag_id=diag_id, session=session_id,
            read_ms=read_ms, atomic=True,
            first_visible=int(first_visible),
            overflow=int(getattr(line_info, "overflow", 0)),
            screen_rows=int(screen.number_of_lines),
            grid=grid_info,
            raw_abs_y=pending.get("raw_abs_y"),
            visible_rows=[pending["coord"]["start"]["visible_row"],
                          pending["coord"]["end"]["visible_row"]],
            row_hashes=[row.get("text_hash") for row in signatures.get("rows", [])],
            audit=capture_diag.audit_selection(
                raw_text, coord_range, int(first_visible), screen, cols,
                normalize=lambda value: normalize_quote_text(value)[0],
            ),
            gesture=_clean_gesture(gesture),
        )
    except Exception:
        pass


def diag_export(limit=capture_diag.KEEP, out_dir=None):
    try:
        path = capture_diag.export(Path(out_dir) if out_dir else None, limit)
    except OSError as exc:
        emit(ok=False, error="diag-export-failed", detail=type(exc).__name__)
        return 1
    emit(ok=True, path=str(path),
         records=len(capture_diag.read_records(limit)))
    return 0


_ENUM = re.compile(r"^[a-z_-]{1,32}$")


def _clean_geometry(geometry) -> dict | None:
    """Lua 的几何证据: 只收数字和短枚举(小写/下划线/连字符), 别的一律丢。"""
    if not isinstance(geometry, dict):
        return None
    out = {}
    for key, value in geometry.items():
        if not isinstance(key, str) or isinstance(value, bool):
            continue
        if isinstance(value, (int, float)):
            out[key] = value
        elif isinstance(value, str) and _ENUM.match(value):
            out[key] = value
    return out or None


def _load_pending():
    """(pending, None) 或 (None, 错误结果)。"""
    try:
        pending = json.loads(PENDING.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        return None, dict(ok=False, error="no-pending-selection")
    if time.time() - pending.get("ts", 0) > 300:
        return None, dict(ok=False, error="stale-selection")
    return pending, None


def commit(note, geometry=None):
    pending, error = _load_pending()
    if error:
        emit(**error)
        return 2
    pending, relocation = relocate_for_commit(pending)
    emit(**_finish_commit(pending, relocation, note, geometry))
    return 0


async def commit_async(note, geometry, connection) -> dict:
    """守护进程版: 复用常驻连接做落锚重定位, 其余与一次性 commit 逐字段一致。"""
    pending, error = _load_pending()
    if error:
        return error
    pending, relocation = await relocate_for_commit_async(pending, connection)
    return _finish_commit(pending, relocation, note, geometry)


def _finish_commit(pending, relocation, note, geometry) -> dict:
    anchor_id = anchor_store.add_anchor(
        pending["session_id"],
        pending["coord"],
        pending["raw_abs_y"],
        pending["quote"], note, pending["snapshot"],
        pending.get("selection_spans"),
        pending.get("line_signatures"),
        capture_relocation=relocation,
    )
    PENDING.unlink(missing_ok=True)
    capture_diag.record(
        "commit", diag_id=pending.get("diag_id"), anchor_id=anchor_id,
        session=pending["session_id"],
        pending_age_ms=round((time.time() - float(pending.get("ts", 0))) * 1000),
        relocation={key: relocation.get(key) for key in
                    ("status", "reason", "delta", "rescue_delta", "coverage", "ms")
                    if key in relocation},
        raw_abs_y=pending.get("raw_abs_y"),
        row_hashes=[row.get("text_hash") for row in
                    (pending.get("line_signatures") or {}).get("rows", [])],
        geometry=_clean_geometry(geometry),
        warn=("default-geometry" if (geometry or {}).get("vsource") == "default"
              and isinstance(geometry, dict) else None),
    )
    return dict(ok=True, anchor_id=anchor_id, session_id=pending["session_id"],
                relocation=relocation)


TEMPLATE_FILE = Path(__file__).resolve().parent / "template.txt"
DEFAULT_LINE_TEMPLATE = '{i}. "{quote}" - {note}'


def format_notes(notes):
    """One line per note. Per-line format comes from template.txt next to
    this script when present (placeholders: {i} {quote} {note}), else the
    built-in default. No header/footer (用户 2026-11-25 定稿)."""
    line_template = DEFAULT_LINE_TEMPLATE
    try:
        if TEMPLATE_FILE.exists():
            raw = TEMPLATE_FILE.read_text(encoding="utf-8").strip("\n")
            if raw.strip():
                line_template = raw
    except OSError:
        pass
    lines = []
    for index, item in enumerate(notes, 1):
        quote, _ = normalize_quote_text(str(item["quote"]))
        try:
            lines.append(line_template.format(i=index, quote=quote, note=item["note"]))
        except (KeyError, IndexError, ValueError):
            lines.append(DEFAULT_LINE_TEMPLATE.format(i=index, quote=quote, note=item["note"]))
    return "\n".join(lines)


async def send_notes(connection):
    app = await iterm2.async_get_app(connection)
    _gc_quietly(app)
    session = active_session(app)
    if not session:
        emit(ok=False, error="no-active-session")
        return
    notes = anchor_store.list_anchors(session.session_id)
    if not notes:
        emit(ok=False, error="empty-ledger")
        return
    await session.async_send_text(format_notes(notes), suppress_broadcast=True)
    anchor_store.clear_anchors(session.session_id)
    emit(ok=True, sent=len(notes), session_id=session.session_id)


async def clear_notes(connection):
    app = await iterm2.async_get_app(connection)
    _gc_quietly(app)
    session = active_session(app)
    if not session:
        emit(ok=False, error="no-active-session")
        return
    count = len(anchor_store.list_anchors(session.session_id))
    anchor_store.clear_anchors(session.session_id)
    emit(ok=True, cleared=count, session_id=session.session_id)


def delete(session_id, anchor_id):
    removed = anchor_store.delete_anchor(session_id, anchor_id)
    emit(ok=removed, error=None if removed else "anchor-not-found", anchor_id=anchor_id)
    return 0 if removed else 2


def _tmux_context_for_tty(tty: str | None) -> dict | None:
    """Resolve an iTerm tty to its tmux pane without assuming a session name."""
    if not tty:
        return None
    try:
        result = subprocess.run(
            ["tmux", "list-panes", "-a", "-F",
             "#{pane_tty}\t#{pane_current_command}\t#{alternate_on}"],
            check=False, capture_output=True, text=True, timeout=0.3,
        )
    except (FileNotFoundError, OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    for line in result.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) == 3 and fields[0] == tty:
            return {
                "kind": "tmux",
                "command": fields[1],
                "outer_alternate": fields[2] == "1",
            }
    return None


async def _capture_terminal_context(connection, session) -> dict:
    """Capture a fail-open baseline for nested full-screen applications.

    Claude Code itself commonly keeps tmux in alternate-screen mode, so the
    raw flag cannot distinguish normal Claude from a nested vim/less session.
    On tmux we instead compare the foreground command to this capture-time
    baseline. Outside tmux, iTerm's menu state is usable directly.
    """
    tty = None
    job = None
    try:
        tty = await session.async_get_variable("tty")
    except Exception:
        pass
    try:
        job = await session.async_get_variable("jobName")
    except Exception:
        pass
    tmux = _tmux_context_for_tty(tty)
    if tmux:
        return {**tmux, "tty": tty, "baseline_command": tmux["command"]}
    checked = False
    try:
        item = await iterm2.MainMenu.async_get_menu_item_state(
            connection, "Alternate Screen"
        )
        checked = bool(item.checked)
    except Exception:
        pass
    return {
        "kind": "iterm",
        "baseline_alternate": checked,
        "baseline_command": job,
    }


async def _terminal_context_changed(connection, session, baseline: dict) -> bool:
    """True means hide overlays; uncertainty deliberately returns False."""
    if baseline.get("kind") == "tmux":
        current = _tmux_context_for_tty(baseline.get("tty"))
        return bool(current and current.get("command")
                    and baseline.get("baseline_command")
                    and current["command"] != baseline["baseline_command"])
    try:
        item = await iterm2.MainMenu.async_get_menu_item_state(
            connection, "Alternate Screen"
        )
        if not baseline.get("baseline_alternate"):
            return bool(item.checked)
        job = await session.async_get_variable("jobName")
        return bool(job and baseline.get("baseline_command")
                    and job != baseline["baseline_command"])
    except Exception:
        return False


class AdaptiveCadence:
    """纯状态机: 有变动或滚轮先导 → 快档, 静止 hold 秒后回闲档。"""

    def __init__(self, idle=None, fast=None, hold=None):
        self.idle = TRACK_INTERVAL if idle is None else idle
        self.fast = TRACK_FAST_INTERVAL if fast is None else fast
        self.hold = TRACK_FAST_HOLD if hold is None else hold
        self.fast_until = 0.0
        self.last_hint = None

    def observe(self, now: float, changed: bool, hint_mtime=None) -> float:
        if hint_mtime is not None and hint_mtime != self.last_hint:
            first = self.last_hint is None
            self.last_hint = hint_mtime
            if not first:  # 启动时已存在的旧 hint 不算滚动
                self.fast_until = now + self.hold
        if changed:
            self.fast_until = now + self.hold
        return self.fast if now < self.fast_until else self.idle


def _capped(value, rows):
    if value is None:
        return None
    return min(int(value), max(int(rows or 0), 1))


def _any_anchor_on_screen(payload) -> bool:
    return any(item.get("status") in {"visible", "partial"}
               for item in (payload or {}).get("anchors", {}).values())


def _scroll_hint_mtime():
    try:
        return SCROLL_HINT.stat().st_mtime_ns
    except OSError:
        return None


def _tracking_payload(session_id: str, anchors: list[dict], *, active=False,
                      split=False, alternate=False, line_info=None,
                      visible_hashes=None, error=None,
                      rescue_offsets=None, viewport_search=False) -> dict:
    info = line_info or {
        "first_visible": 0, "overflow": 0, "rows": 0, "cols": 0,
    }
    results = {}
    for anchor in anchors:
        anchor_id = anchor.get("id")
        if not anchor_id:
            continue
        if error:
            results[anchor_id] = {"status": "inactive", "reason": error}
        elif not active:
            results[anchor_id] = {"status": "inactive", "reason": "session-inactive"}
        elif split:
            results[anchor_id] = {"status": "inactive", "reason": "split-layout"}
        elif alternate:
            results[anchor_id] = {"status": "alternate"}
        else:
            results[anchor_id] = evaluate_anchor_tracking(
                anchor, info, visible_hashes or {},
                (rescue_offsets or {}).get(anchor_id, 0),
                allow_viewport_search=viewport_search,
            )
    return {
        "version": 1,
        "session_id": session_id,
        "active": bool(active),
        "split": bool(split),
        "alternate_screen": bool(alternate),
        "viewport_search": bool(viewport_search),
        "first_visible": int(info.get("first_visible", 0)),
        "overflow": int(info.get("overflow", 0)),
        "rows": int(info.get("rows", 0)),
        "cols": int(info.get("cols", 0)),
        # UX#9: 视口离历史顶/底还能滚几行(Lua 预测撞顶底不猜); 未知时 None。
        # 封顶一屏: 远离边缘时数值不变, 不因历史增长触发无谓写盘/重画。
        "room_up": _capped(info.get("room_up"), info.get("rows")),
        "room_down": _capped(info.get("room_down"), info.get("rows")),
        # UX#15: CC 输入框上下框线的视口相对行号(只数字); 找不到/未采样 → None
        "input_top": info.get("input_top"),
        "input_bottom": info.get("input_bottom"),
        "input_empty": info.get("input_empty"),  # UX#15b: 只布尔
        "anchors": results,
    }


def _publish_tracking_if_changed(payload: dict, sampled_at=None) -> bool:
    """只在判决变了才写盘; sampled_at(采样时刻)随写入, 但不参与"变没变"。"""
    current = {}
    try:
        current = json.loads(STATE.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        pass
    rows, cols = payload.get("rows", 0), payload.get("cols", 0)
    grid = {"rows": rows, "cols": cols} if rows > 0 and cols > 0 else None
    previous = current.get("scroll_tracking")
    if isinstance(previous, dict):
        previous = {k: v for k, v in previous.items() if k != "sampled_at"}
    if (previous == payload
            and (grid is None or current.get("grid") == grid)):
        return False
    # UX#17 迁移小灯: 判决本来就变了才走到这里, 顺手比对每锚 status/reason(零 RPC)
    capture_diag.note_transitions(
        previous.get("anchors") if isinstance(previous, dict) else None,
        payload.get("anchors"))
    if sampled_at is not None:
        payload = {**payload, "sampled_at": round(sampled_at, 4)}
    update = {"scroll_tracking": payload}
    if grid is not None:
        update["grid"] = grid
    merge_state(update)
    return True


FIRST_VERDICT_WINDOW = 120.0  # 只记"新錨"的首判; 重启 watcher 不给老錨补记


def _diag_first_verdicts(seen: set, anchors: list[dict], payload: dict) -> None:
    """诊断: 每个新錨 tracker 首次给出的结论(只追加写, 不加 RPC)。"""
    now = time.time()
    for anchor in anchors:
        anchor_id = anchor.get("id")
        if not anchor_id or anchor_id in seen:
            continue
        seen.add(anchor_id)
        if now - float(anchor.get("ts") or 0) > FIRST_VERDICT_WINDOW:
            continue
        verdict = payload.get("anchors", {}).get(anchor_id) or {}
        capture_diag.record(
            "first_verdict", anchor_id=anchor_id,
            session=payload.get("session_id"),
            age_ms=round((now - float(anchor.get("ts") or now)) * 1000),
            status=verdict.get("status"), reason=verdict.get("reason"),
            visible_delta=verdict.get("visible_delta"),
            rescue_delta=verdict.get("rescue_delta"),
            first_visible=payload.get("first_visible"),
            viewport_search=payload.get("viewport_search"),
        )


async def watch_session(connection, session_id: str):
    """WP3 low-frequency viewport tracker; lives only while anchors exist."""
    app = await iterm2.async_get_app(connection)
    session = app.get_session_by_id(session_id)
    if session is None:
        emit(ok=False, error="session-not-found", session_id=session_id)
        return
    baseline = await _capture_terminal_context(connection, session)
    viewport_search = bool(
        baseline.get("outer_alternate") or baseline.get("baseline_alternate")
    )
    alternate = False
    rescue_offsets = {}
    diag_seen = set()
    cadence = AdaptiveCadence()
    last_view = None
    was_on_screen = False
    next_context_check = 0.0
    while True:
        interval = TRACK_INTERVAL
        anchors = anchor_store.list_anchors(session_id)
        if not anchors:
            emit(ok=True, stopped="empty-ledger", session_id=session_id)
            return
        try:
            app = await iterm2.async_get_app(connection)
            session = app.get_session_by_id(session_id)
            if session is None:
                payload = _tracking_payload(
                    session_id, anchors, error="session-not-found"
                )
                _publish_tracking_if_changed(payload)
                emit(ok=False, error="session-not-found", session_id=session_id)
                return
            current = active_session(app)
            active = bool(current and current.session_id == session_id)
            tab = session.tab
            split = bool(tab and len(tab.all_sessions) != 1)
            now = time.monotonic()
            if active and now >= next_context_check:
                alternate = await _terminal_context_changed(
                    connection, session, baseline
                )
                next_context_check = now + 0.5

            if not active or split or alternate:
                payload = _tracking_payload(
                    session_id, anchors, active=active, split=split,
                    alternate=alternate,
                )
            else:
                sampled_at = time.time()
                info, visible_hashes = await _poll_viewport(connection, session)
                view = (info["first_visible"], tuple(visible_hashes.values()))
                moved = view != last_view and last_view is not None
                last_view = view
                payload = _tracking_payload(
                    session_id, anchors, active=True, split=False,
                    alternate=False, line_info=info,
                    visible_hashes=visible_hashes,
                    rescue_offsets=rescue_offsets,
                    viewport_search=viewport_search,
                )
                for anchor_id, result in payload["anchors"].items():
                    if result.get("status") in {"visible", "partial", "hidden"}:
                        rescue_offsets[anchor_id] = int(
                            result.get("rescue_delta", rescue_offsets.get(anchor_id, 0))
                        )
                # 只有屏上有錨时, 画面变动才值得提频(CC 长时间推屏而錨早已滚走
                # 时不陪跑); 滚轮先导一律提频。
                on_screen = _any_anchor_on_screen(payload)
                interval = cadence.observe(
                    time.monotonic(), moved and (on_screen or was_on_screen),
                    _scroll_hint_mtime())
                was_on_screen = on_screen
                _publish_tracking_if_changed(payload, sampled_at)
                _diag_first_verdicts(diag_seen, anchors, payload)
                await asyncio.sleep(interval)
                continue
            _publish_tracking_if_changed(payload)
            _diag_first_verdicts(diag_seen, anchors, payload)
        except Exception as exc:
            payload = _tracking_payload(
                session_id, anchors, error=type(exc).__name__
            )
            _publish_tracking_if_changed(payload)
        await asyncio.sleep(interval)


# UX#15 (12/03): CC 输入框定位。只在视口底部 INPUT_SCAN_ROWS 行里找提示符行
# (`❯`/`›`/`>` 打头且后随空白或行尾, 可带左框 `│`), 其上一行须是框线/横线, 其下(可隔多行
# 续行)须有框线/横线。只回报两条框线的视口相对行号和"框里空不空"的布尔, 不回报任何文本;
# 找不到 → None(Lua 侧不触发)。
# UX#15b (12/03 17:30): 真屏实测(三个活 CC 会话, 打码取样)定罪两处——提示符实为 `❯`
# (U+276F)+nbsp; 上框线右端嵌会话标签(`──── name ─`)。另 iTerm 空格子给 NUL。
INPUT_SCAN_ROWS = 12
_RULE_CHARS = set("─━═╌╍┄┅")
_BLANK = " \u00a0\x00"
_SIDE = "│┃"
_PROMPT_GLYPHS = "❯›>"


def _is_rule(text: str) -> bool:
    t = (text or "").strip(_BLANK).lstrip("╭╰").rstrip("╮╯")
    if len(t) < 8 or not all(ch in _RULE_CHARS for ch in t[:8]):
        return False
    # UX#15c: 会话标题是 /rename 自由文本, 长度不可控, 不得进占比判定——
    # 真屏形状 `──── <title> ─` 横线开头+横线收口, 结构本身即框线证据。
    if t[-1] in _RULE_CHARS:
        return True
    # 无收口横线的旧形状: 维持"横线占大头"占比判定(正文行不会以 8 个横线开头还占六成)
    return sum(ch in _RULE_CHARS for ch in t) >= 0.6 * len(t)


def _prompt_rest(text: str):
    """提示符行 → 去掉提示符后的剩余(含右框); 不是提示符行 → None。"""
    t = (text or "").lstrip(_BLANK).lstrip(_SIDE).lstrip(_BLANK)
    if not t or t[0] not in _PROMPT_GLYPHS or (len(t) > 1 and t[1] not in _BLANK):
        return None
    return t[1:]


def _is_prompt(text: str) -> bool:
    return _prompt_rest(text) is not None


def _blank(text: str) -> bool:
    return not (text or "").strip(_BLANK + _SIDE)


def find_input_box(lines: list[str]):
    n = len(lines)
    lo = max(1, n - INPUT_SCAN_ROWS)
    for p in range(n - 2, lo - 1, -1):
        if not _is_prompt(lines[p]) or not _is_rule(lines[p - 1]):
            continue
        for b in range(p + 1, n):
            if _is_rule(lines[b]):
                return p - 1, b
    return None


def input_box_empty(lines: list[str], top: int, bottom: int) -> bool:
    """框里没有她的字: 提示符行去掉提示符后只剩空白, 且没有非空续行。"""
    rest = _prompt_rest(lines[top + 1]) if 0 <= top + 1 < len(lines) else None
    if rest is None or not _blank(rest):
        return False
    return all(_blank(lines[r]) for r in range(top + 2, bottom))


async def _poll_viewport(connection, session):
    """一拍 tracker 采样: 同一 Transaction 里取行号+可见行。bench 也复用这条。"""
    grid = session.grid_size
    async with iterm2.Transaction(connection):
        line = await session.async_get_line_info()
        rows = (int(grid.height) if grid
                else int(line.mutable_area_height))
        first_visible = int(line.first_visible_line_number)
        contents = await session.async_get_contents(first_visible, rows)
    visible_hashes = {
        first_visible + offset: terminal_row_hash(item.string)
        for offset, item in enumerate(contents)
    }
    overflow = int(line.overflow)
    history = int(getattr(line, "scrollback_buffer_height", 0) or 0)
    box = find_input_box([item.string for item in contents])
    info = {
        "first_visible": first_visible,
        "overflow": overflow,
        "rows": rows,
        "cols": int(grid.width) if grid else 0,
        "room_up": max(0, first_visible - overflow),
        "room_down": max(0, overflow + history - first_visible),
        "input_top": box[0] if box else None,
        "input_bottom": box[1] if box else None,
        "input_empty": (input_box_empty([item.string for item in contents], *box)
                        if box else None),
    }
    return info, visible_hashes


async def gc_command(connection, dry_run=False):
    app = await iterm2.async_get_app(connection)
    live, ok = orphan_gc.live_ids_from_app(app, anchor_store.all_sessions())
    summary = orphan_gc.run_gc(live, enumeration_ok=ok, dry_run=dry_run)
    emit(ok=True, enumeration_ok=ok, **summary)


def orphans_command(copy=False):
    records = orphan_gc.load_orphans()
    if not copy:
        emit(ok=True, count=len(records), orphans=[{
            "session_id": r.get("session_id"),
            "orphaned_at": r.get("orphaned_at"),
            "quote": r.get("anchor", {}).get("quote"),
            "note": r.get("anchor", {}).get("note"),
        } for r in records])
        return 0
    if not records:
        emit(ok=False, error="no-orphans")
        return 2
    text = format_notes([r["anchor"] for r in records])
    subprocess.run(["pbcopy"], input=text.encode("utf-8"), check=True)
    emit(ok=True, copied=len(records))
    return 0


# ---------------------------------------------------------------- UX#11 serve
# 常驻守护进程: Lua 用 hs.task 起一次, stdin/stdout 一行一条 JSON。
#   请求 {"id": n, "cmd": "ping"|"probe"|"commit", ...}  →  回 {"id": n, "result": {...}}
#   启动即回 {"event": "ready"}; stdin 关闭(HS 退出)即退出, 不留孤儿。
# 连接在闲时预热(AppleScript cookie/握手不在建签关键路径上); 断线后下次请求重连,
# 每次请求都重新 async_get_app 取会话, 不持有任何旧 session 引用(评审刺②)。
# 输出/日志沿用脱敏纪律: 只有结果 JSON, 错误只报异常类名(评审刺①)。
SERVE_CONNECT_TIMEOUT = 10.0


class _ConnectionKeeper:
    def __init__(self, connect):
        self._connect = connect
        self._task = None
        self.reconnects = 0

    def warm(self):
        if self._task is None:
            self._task = asyncio.ensure_future(self._open())
            self._task.add_done_callback(lambda t: t.exception() if not t.cancelled() else None)
        return self._task

    async def _open(self):
        return await asyncio.wait_for(self._connect(), SERVE_CONNECT_TIMEOUT)

    async def get(self):
        task = self.warm()
        try:
            return await asyncio.shield(task)
        except Exception:
            self.drop()
            raise

    def drop(self):
        if self._task is not None:
            self.reconnects += 1
        self._task = None


def _json_or_none(value):
    if isinstance(value, dict):
        return value
    if isinstance(value, str) and value:
        try:
            parsed = json.loads(value)
        except json.JSONDecodeError:
            return None
        return parsed if isinstance(parsed, dict) else None
    return None


async def serve_loop(lines: asyncio.Queue, write, connect=None):
    keeper = _ConnectionKeeper(connect or iterm2.Connection.async_create)
    if os.environ.get("ANNOTATE_SERVE_NO_WARM") != "1":  # 安装自检/测试: 不碰真 iTerm
        keeper.warm()
    write({"event": "ready"})
    while True:
        line = await lines.get()
        if line is None:
            break
        try:
            request = json.loads(line)
            if not isinstance(request, dict):
                raise ValueError
        except ValueError:
            write({"id": None, "result": {"ok": False, "error": "bad-request"}})
            continue
        rid, cmd = request.get("id"), request.get("cmd")
        result = None
        _GC_EXTRA.clear()  # 一次性进程里它随进程消失; 常驻进程必须逐请求清
        for attempt in (1, 2):
            try:
                if cmd == "ping":
                    result = {"ok": True, "pong": True, "reconnects": keeper.reconnects}
                elif cmd == "probe":
                    result = await probe_result(await keeper.get(),
                                                _json_or_none(request.get("gesture")))
                elif cmd == "commit":
                    result = await commit_async(str(request.get("note") or ""),
                                                _json_or_none(request.get("geom")),
                                                await keeper.get())
                else:
                    result = {"ok": False, "error": "unknown-command"}
                break
            except asyncio.CancelledError:
                raise
            except Exception as exc:
                keeper.drop()  # 断线/连不上: 下次(或下一轮)重连
                # probe 幂等, 重连再试一次; commit 不重试(防重复落账)
                if cmd == "probe" and attempt == 1:
                    continue
                result = {"ok": False, "error": "daemon-error", "detail": type(exc).__name__}
                break
        write({"id": rid, "result": {**_GC_EXTRA, **result}})


def serve():
    def write(payload):
        sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    async def main_async():
        loop = asyncio.get_running_loop()
        lines: asyncio.Queue = asyncio.Queue()

        def pump():
            for raw in sys.stdin:
                loop.call_soon_threadsafe(lines.put_nowait, raw)
            loop.call_soon_threadsafe(lines.put_nowait, None)

        import threading
        threading.Thread(target=pump, daemon=True).start()
        await serve_loop(lines, write)

    asyncio.run(main_async())
    return 0


def main():
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    probe_parser = subparsers.add_parser("probe")
    probe_parser.add_argument("--gesture", default=None)
    diag_parser = subparsers.add_parser("diag")
    diag_parser.add_argument("action", choices=["export"])
    diag_parser.add_argument("--limit", type=int, default=capture_diag.KEEP)
    diag_parser.add_argument("--out", default=None)
    commit_parser = subparsers.add_parser("commit")
    commit_parser.add_argument("--geom", default=None)
    commit_parser.add_argument("note")
    delete_parser = subparsers.add_parser("delete")
    delete_parser.add_argument("session_id")
    delete_parser.add_argument("anchor_id")
    subparsers.add_parser("send")
    subparsers.add_parser("clear")
    gc_parser = subparsers.add_parser("gc")
    gc_parser.add_argument("--dry-run", action="store_true")
    orphans_parser = subparsers.add_parser("orphans")
    orphans_parser.add_argument("action", nargs="?", choices=["copy"])
    subparsers.add_parser("serve")
    watch_parser = subparsers.add_parser("watch")
    watch_parser.add_argument("session_id")
    args = parser.parse_args()

    if args.command == "probe":
        gesture = None
        if args.gesture:
            try:
                gesture = json.loads(args.gesture)
            except json.JSONDecodeError:
                gesture = None

        async def probe_job(connection):
            await probe_selection(connection, gesture)

        iterm2.run_until_complete(probe_job)
    elif args.command == "serve":
        return serve()
    elif args.command == "diag":
        return diag_export(args.limit, args.out)
    elif args.command == "commit":
        geometry = None
        if args.geom:
            try:
                geometry = json.loads(args.geom)
            except json.JSONDecodeError:
                geometry = None
        return commit(args.note, geometry)
    elif args.command == "delete":
        return delete(args.session_id, args.anchor_id)
    elif args.command == "send":
        iterm2.run_until_complete(send_notes)
    elif args.command == "clear":
        iterm2.run_until_complete(clear_notes)
    elif args.command == "gc":
        iterm2.run_until_complete(
            lambda connection: gc_command(connection, args.dry_run)
        )
    elif args.command == "orphans":
        return orphans_command(copy=args.action == "copy")
    elif args.command == "watch":
        iterm2.run_until_complete(
            lambda connection: watch_session(connection, args.session_id)
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
