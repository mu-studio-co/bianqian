#!/usr/bin/env python3
"""便签回帖 C 线 · WP2 选区锚定 — 账本持久层 (python 侧)

宪法: 优雅! (用户, 2026-11-05)

职责:
  - 存账本 (每条锚: id / 坐标 / 行文本快照 / quote / note / 时间戳)
  - CRUD 接口: add / delete / list / clear
  - 持久化到 runtime/anchors.json (HS 侧读这个文件画 overlay)
  - 内容签名 = 锚点所在行的文本快照 · 用于 WP3 重绘后比对 (锚点漂移检测)

账本结构 (runtime/anchors.json):
  {
    "<session_id>": [
      {
        "id": "a1b2c3d4",
        "coord": {
          "start": [col, row],
          "end": [col, row]
        },
        "snapshot": "该行的实际文本内容 (写入时捕获)",
        "selection_spans": {"version": 1, "window_size": {...}, "rows": [...]},
        "quote": "选区文本 (给 _fmt 发射用)",
        "note": "用户批注",
        "ts": 1763234567.89
      },
      ...
    ]
  }

integration 点 (给 bianqian_c.py 或 coord_engine.py 调用):
  1. 用户按 Cmd-Shift-A → iTerm2 py API 取选区 (coordRange + quote text)
  2. 同时 async_get_screen_contents 捕获锚点行 snapshot
  3. iTerm2 TextInputAlert 收 note
  4. 调 anchor_store.add_anchor(...)
  5. HS pathwatcher 监听 anchors.json 变化 → 按 selection_spans 精确标记选区

—— 2026-11-15 17:35 AEDT 开工 WP2 scaffold
"""
import contextlib
import fcntl
import json
import threading
import time
import uuid
from pathlib import Path

ANCHORS_FILE = Path(__file__).resolve().parent / "runtime" / "anchors.json"
LOCK_TIMEOUT = 5.0
_lock_state = threading.local()


@contextlib.contextmanager
def ledger_lock():
    """I1b: 账本(及 gc_marks)读改写的跨进程互斥。

    probe 触发的 gc 和 Enter 触发的 commit 是两个 bridge.py 进程, 各自
    读-改-写 anchors.json 会互相覆盖。flock 锁文件放账本旁边; 同进程可重入
    (run_gc 持锁时调 remove_sessions)。只包读改写临界区, 纯读不加锁。
    超时抛 TimeoutError, 由调用方按失败处理(字不动)。
    —— 2026-11-30, I1b
    """
    depth = getattr(_lock_state, "depth", 0)
    if depth:
        _lock_state.depth = depth + 1
        try:
            yield
        finally:
            _lock_state.depth -= 1
        return
    lock_path = ANCHORS_FILE.parent / ".anchors.lock"
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with open(lock_path, "a") as handle:
        deadline = time.monotonic() + LOCK_TIMEOUT
        while True:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise TimeoutError("anchors ledger lock busy")
                time.sleep(0.02)
        _lock_state.depth = 1
        try:
            yield
        finally:
            _lock_state.depth = 0
            fcntl.flock(handle, fcntl.LOCK_UN)


def _load():
    if not ANCHORS_FILE.exists():
        return {}
    try:
        with open(ANCHORS_FILE) as f:
            return json.load(f)
    except Exception:
        return {}


def _save(anchors):
    ANCHORS_FILE.parent.mkdir(parents=True, exist_ok=True)
    with open(ANCHORS_FILE, "w") as f:
        json.dump(anchors, f, indent=2, ensure_ascii=False)


def add_anchor(
        session_id, visible_coord, raw_abs_y, quote, note, row_snapshot,
        selection_spans=None, line_signatures=None, capture_relocation=None):
    """新增一条锚。

    坐标基准合同条款 (2026-11-15 评审裁定):
      python 侧 **捕获瞬间就地转换** · anchors.json 主字段存 **可见屏相对行号**:

      visible_coord: {
        "start": {"col": int, "visible_row": int},  # visible_row 0 = 屏顶
        "end":   {"col": int, "visible_row": int}
      }

      转换公式 (由调用方做 · 本模块只收 pre-converted):
        line_info = await session.async_get_line_info()
        first_visible = line_info.first_visible_line_number  # scrollback 起点
        visible_row = coord.y - first_visible

      raw_abs_y: {"start": int, "end": int}  — scrollback 绝对行号 · 调试备查

      理由: CC 是 alt-screen 几乎不滚, 捕获瞬间转换最干净 · HS 侧零换算
      · 真漂了归 WP3 的内容签名管 (snapshot 字段).

    quote: 选区文本 (给 _fmt 发射用 · 可截断到 300 字)
    note: 用户批注
    row_snapshot: 锚点所在行 (或起止行 range) 的实际文本内容 · 给 WP3 签名比对
    selection_spans: WP9 捕获时的逐行窗口内像素范围；旧调用可省略
    line_signatures: WP3 每一选中行的绝对行号与文本签名；旧调用可省略
    capture_relocation: UX#7 落锚时重定位结论 {status, ...}；旧调用可省略

    返回: anchor id (8 位 uuid hex)
    """
    with ledger_lock():
        return _add_anchor_locked(
            session_id, visible_coord, raw_abs_y, quote, note, row_snapshot,
            selection_spans, line_signatures, capture_relocation)


def _add_anchor_locked(
        session_id, visible_coord, raw_abs_y, quote, note, row_snapshot,
        selection_spans, line_signatures, capture_relocation=None):
    anchors = _load()
    anchor_id = uuid.uuid4().hex[:8]
    anchor = {
        "id": anchor_id,
        "coord": visible_coord,
        "raw_abs_y": raw_abs_y,
        "snapshot": row_snapshot,
        "quote": quote[:300] if len(quote) > 300 else quote,
        "note": note,
        "ts": time.time(),
    }
    if selection_spans is not None:
        anchor["selection_spans"] = selection_spans
    if line_signatures is not None:
        anchor["line_signatures"] = line_signatures
    if capture_relocation is not None:
        anchor["capture_relocation"] = capture_relocation
    anchors.setdefault(session_id, []).append(anchor)
    _save(anchors)
    return anchor_id


def delete_anchor(session_id, anchor_id):
    """按 id 删除单条锚 (WP4 展开便签点红色 × 时调用 · 本线核心卖点)。

    返回: True = 删掉了 · False = 没找到
    """
    with ledger_lock():
        anchors = _load()
        if session_id not in anchors:
            return False
        before = len(anchors[session_id])
        anchors[session_id] = [a for a in anchors[session_id] if a["id"] != anchor_id]
        _save(anchors)
        return len(anchors[session_id]) < before


def list_anchors(session_id):
    """列出某 session 当前所有锚 (HS 侧读这个画 overlay · WP5 发射前读账本格式化批注)。"""
    return _load().get(session_id, [])


def clear_anchors(session_id):
    """清空某 session 的所有锚 (WP5 发射成功后调用)。"""
    with ledger_lock():
        anchors = _load()
        if session_id in anchors:
            anchors[session_id] = []
            _save(anchors)


def remove_sessions(expected):
    """I1 残锚清理用: 整个 session key 出账本。

    expected: {session_id: set(已归档的 anchor id)}。重读账本后只有当前锚 id
    全部在 expected 里(空 key 即空集)才删——读到删之间若有新锚写入, 该 key
    原样保留, 留给下一轮 gc, 字不会在缝里丢。返回实际删掉的 session_id 列表。
    —— 2026-11-30, I1
    """
    with ledger_lock():
        anchors = _load()
        removed = []
        for session_id, archived_ids in expected.items():
            if session_id not in anchors:
                continue
            current_ids = {a.get("id") for a in anchors[session_id]}
            if current_ids <= set(archived_ids):
                del anchors[session_id]
                removed.append(session_id)
        if removed:
            _save(anchors)
        return removed


def all_sessions():
    """列出当前账本里所有 session_id (调试用)。"""
    return list(_load().keys())


# —— 内容签名比对 (WP3 后置 · 这里先占位) —————————————————————
def snapshot_matches(session_id, anchor_id, current_row_text):
    """WP3 用 · 比对锚点所在行当前内容是否跟当初 snapshot 一致。
    不一致 = TUI 重绘 · 锚点漂移 · WP3 处理折叠入屏边。
    """
    for anchor in list_anchors(session_id):
        if anchor["id"] == anchor_id:
            return anchor["snapshot"] == current_row_text
    return None  # 锚不存在


if __name__ == "__main__":
    # smoke test (不依赖 iterm2)
    print("smoke test anchor_store.py")
    # 模拟捕获侧已做过转换的 visible coord
    visible_coord = {
        "start": {"col": 5, "visible_row": 10},
        "end":   {"col": 20, "visible_row": 10},
    }
    raw_abs_y = {"start": 1234, "end": 1234}  # 调试备查: scrollback 绝对行号
    aid = add_anchor(
        "test-session",
        visible_coord,
        raw_abs_y,
        "selected text snippet",
        "my annotation",
        "this is the full row text at visible_row 10",
    )
    print(f"  added anchor id={aid}")
    print(f"  list: {list_anchors('test-session')}")
    ok = delete_anchor("test-session", aid)
    print(f"  delete returned {ok}")
    clear_anchors("test-session")
    print(f"  after clear: {list_anchors('test-session')}")
    print("done")
