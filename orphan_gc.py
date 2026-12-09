#!/usr/bin/env python3
"""便签回帖 · I1 残锚清理 (orphan GC)

问题: overlay 只画当前 session_id 的锚; iTerm 关窗/重开后旧 session_id 下的
锚不画不发 = silent drop。本模块把"真死了"的 session 的锚**原样搬进归档**,
用户的字一个不删。

判死(两段式, 宁晚勿错):
  - 存活判定由调用方给出(iterm2 ``App.get_session_by_id`` 默认含 buried)。
  - 首次缺席只在 ``gc_marks.json`` 记 ``missing_since``; 任一次再查到即撤标。
  - 缺席 >= MIN_AGE 且累计缺席查询 >= MIN_MISSES 才归档。计数口径: 立标那次
    查询记 misses=1; 归档那次必是立标 >= 24h 之后的另一次查询(misses >= 2),
    即"相隔 >= 24h 的两次独立缺席观测"。墙钟到了也要等用户下一次动作才判。
  - 枚举不可信(异常 / iTerm 报 0 个 session)→ 本轮什么都不做 (fail-closed)。
空数组 key(clear 后的空壳, 无字)只要不在存活集合里就直接删。

写序(宪法四"成功才清账"): 先原子写 orphans.json 并回读校验, 成功后才从账本
移除; 归档按 (session_id, anchor id) 去重, 中途失败重跑幂等。归档永不自动过期。

—— 2026-11-30 08:47 AEDT, I1 实装 (评审过闸方案后)
"""
from __future__ import annotations

import json
import os
import tempfile
import time
from pathlib import Path

import anchor_store

RUNTIME = Path(__file__).resolve().parent / "runtime"
MARKS_FILE = RUNTIME / "gc_marks.json"
ORPHANS_FILE = RUNTIME / "orphans.json"
MIN_AGE = 24 * 3600
MIN_MISSES = 2


def plan_gc(ledger: dict, live_ids: set, marks: dict, now: float, *,
            enumeration_ok: bool = True, min_age: float = MIN_AGE,
            min_misses: int = MIN_MISSES) -> dict:
    """纯函数: 账本 + 存活集合 + 旧标记 → 动作清单。不碰磁盘, 不碰 iTerm。

    返回 {"prune_empty": [sid], "archive": [sid], "marks": {...}}。
    """
    if not enumeration_ok:
        return {"prune_empty": [], "archive": [], "marks": dict(marks)}
    prune_empty, archive, new_marks = [], [], {}
    for sid, anchors in ledger.items():
        if sid in live_ids:
            continue  # 活着: 不带标记进新表 = 复活撤标
        if not anchors:
            prune_empty.append(sid)
            continue
        mark = marks.get(sid) or {}
        missing_since = float(mark.get("missing_since", now))
        if missing_since > now:
            missing_since = now  # 时钟倒拨: 从当下重新计时, 宁晚勿错
        misses = int(mark.get("misses", 0)) + 1
        if now - missing_since >= min_age and misses >= min_misses:
            archive.append(sid)  # 归档后删标
        else:
            new_marks[sid] = {"missing_since": missing_since, "misses": misses}
    # 账本里已不存在的 sid 的标记不会被抄进 new_marks = 自然清掉
    return {"prune_empty": prune_empty, "archive": archive, "marks": new_marks}


def _read_json(path: Path, default):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return default


def _atomic_write(path: Path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(value, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def load_orphans(path: Path = ORPHANS_FILE) -> list:
    data = _read_json(path, [])
    if not isinstance(data, list):
        raise ValueError("orphans.json is not a list")
    return data


def archive_sessions(ledger: dict, sids: list, marks: dict, now: float,
                     path: Path = ORPHANS_FILE) -> int:
    """把 sids 的锚追加进归档并回读校验。返回新写入的锚条数。

    任何异常向上抛 —— 调用方据此**不**清账本。
    """
    records = load_orphans(path)
    seen = {(r.get("session_id"), r.get("anchor", {}).get("id")) for r in records}
    added = 0
    for sid in sids:
        missing_since = (marks.get(sid) or {}).get("missing_since")
        for anchor in ledger.get(sid, []):
            key = (sid, anchor.get("id"))
            if key in seen:
                continue
            records.append({
                "session_id": sid,
                "missing_since": missing_since,
                "orphaned_at": now,
                "anchor": anchor,
            })
            seen.add(key)
            added += 1
    _atomic_write(path, records)
    check = load_orphans(path)
    check_keys = {(r.get("session_id"), r.get("anchor", {}).get("id")) for r in check}
    for sid in sids:
        for anchor in ledger.get(sid, []):
            if (sid, anchor.get("id")) not in check_keys:
                raise IOError(f"orphan archive verify failed for {sid}")
    return added


def run_gc(live_ids: set, *, enumeration_ok: bool, now: float | None = None,
           dry_run: bool = False) -> dict:
    """读账本 → plan → (先归档后清账) → 写标记。返回摘要。

    I1b: 整段在 ledger_lock 内——账本与 gc_marks 同一把锁(评审刺⑤)。
    """
    now = time.time() if now is None else now
    with anchor_store.ledger_lock():
        return _run_gc_locked(live_ids, enumeration_ok, now, dry_run)


def _run_gc_locked(live_ids, enumeration_ok, now, dry_run):
    ledger = anchor_store._load()
    try:
        marks = _read_json(MARKS_FILE, {})
    except (json.JSONDecodeError, OSError, UnicodeDecodeError):
        marks = {}  # 标记坏了 = 从头计时, 只会更晚归档, 不会误删
    if not isinstance(marks, dict):
        marks = {}
    plan = plan_gc(ledger, live_ids, marks, now, enumeration_ok=enumeration_ok)
    summary = {
        "pruned": plan["prune_empty"],
        "archived_sessions": plan["archive"],
        "archived": sum(len(ledger.get(s, [])) for s in plan["archive"]),
        "pending": sorted(plan["marks"]),
        "dry_run": dry_run,
    }
    if dry_run or not enumeration_ok:
        return summary
    if plan["archive"]:
        # 用旧 marks 取 missing_since: 归档的 sid 已不在新标记表里
        archive_sessions(ledger, plan["archive"], marks, now)
    expected = {sid: set() for sid in plan["prune_empty"]}
    for sid in plan["archive"]:
        expected[sid] = {a.get("id") for a in ledger.get(sid, [])}
    if expected:
        anchor_store.remove_sessions(expected)
    if plan["marks"] != marks:
        _atomic_write(MARKS_FILE, plan["marks"])
    return summary


def live_ids_from_app(app, ledger_ids) -> tuple[set, bool]:
    """iTerm 侧存活查询。0 个 terminal session 视为枚举不可信。"""
    total = sum(len(tab.all_sessions)
                for window in app.terminal_windows for tab in window.tabs)
    if total == 0:
        return set(), False
    live = {sid for sid in ledger_ids if app.get_session_by_id(sid) is not None}
    return live, True
