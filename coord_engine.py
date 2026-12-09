#!/usr/bin/env python3
"""便签回帖 C 线 · WP1 坐标引擎 (python 侧) — f(row,col)→(x,y) 的 python 半

宪法: 优雅! (用户, 2026-11-05)

职责:
  - iTerm2 py API 报 grid 尺寸 (columns, rows)
  - 导出 session/window metadata 到 JSON state file 给 Hammerspoon 消费
  - 坐标算术: cell_w/cell_h + padding → f(row, col) → (window_x_pix, window_y_pix)
  - 十字标定调试模式 (由 Hammerspoon 画十字, python 负责算)

交付:
  - <本模块目录>/runtime/iterm_state.json  (python 每次 update 写入)
  - RPC `coord_lookup(row, col) → (x, y)` 给 Hammerspoon 调

注意:
  - python 侧拿不到 iTerm2 窗口像素 frame (那是 Hammerspoon 用 hs.window 的活)
  - 像素 frame 由 Hammerspoon 侧测量后回灌 state file 的 `window_frame` 字段
  - python 侧只算 grid + 公式, 像素几何依赖 HS 侧报告

依赖:
  - python3 + iterm2 库
  - WP0 (Hammerspoon 装好并 clickthrough 验证通过) 为 end-to-end 验证前提
  - 单独 python 侧可独立跑 (探索 grid API + 导出 JSON)

—— 2026-11-15 17:30 AEDT 开工 WP1 scaffold
"""
import iterm2
import json
import os
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
RUNTIME_DIR = ROOT / "runtime"
STATE_FILE = RUNTIME_DIR / "iterm_state.json"
LOG = ROOT / "coord_engine.log"


def _log(msg):
    with open(LOG, "a") as f:
        f.write(f"{time.strftime('%m-%d %H:%M:%S')} {msg}\n")


def _ensure_runtime_dir():
    RUNTIME_DIR.mkdir(parents=True, exist_ok=True)


def _read_hs_reported_frame():
    """HS 侧用 hs.window:frame() 读到的 iTerm2 窗口像素 frame 回灌本文件。
    python 侧读取用于算 cell_w/cell_h/padding。HS 未上线时返回 None。"""
    if not STATE_FILE.exists():
        return None
    try:
        with open(STATE_FILE) as f:
            state = json.load(f)
        return state.get("window_frame")  # {"x": ..., "y": ..., "w": ..., "h": ...}
    except Exception:
        return None


def _write_state(state):
    _ensure_runtime_dir()
    # 读入现有 state 保留 HS 侧写入的字段 (merge 不覆盖)
    existing = {}
    if STATE_FILE.exists():
        try:
            with open(STATE_FILE) as f:
                existing = json.load(f)
        except Exception:
            existing = {}
    existing.update(state)
    existing["updated_at"] = time.strftime("%Y-%m-%d %H:%M:%S")
    with open(STATE_FILE, "w") as f:
        json.dump(existing, f, indent=2, ensure_ascii=False)


# —— 坐标算术核心 ————————————————————————————————————————
#
# iTerm2 window 像素 frame: (win_x, win_y, win_w, win_h) by hs.window:frame()
# iTerm2 grid: session.grid_size → api_pb2.Size (.width=cols, .height=rows) · 不可下标 · 可能为 None
# iTerm2 内容区 padding: 顶部 title/tab bar + 左右边框 + 下边框 (由 iTerm2 theme 决定)
# cell_w = (win_w - pad_left - pad_right) / cols
# cell_h = (win_h - pad_top - pad_bottom) / rows
# f(row, col) → (x_pix, y_pix) screen 全局像素坐标:
#   x_pix = win_x + pad_left + col * cell_w
#   y_pix = win_y + pad_top + row * cell_h
#
# 2026-11-16 Bug#3 两点标定结果 (用户的 Claude Code iTerm profile):
# window_frame={x:0, y:37, w:1470, h:919}, grid=43×162。
# AXBoundsForRange 量到 row 0 顶端 screen_y=39、row 7 顶端 screen_y=186：
# pad_top=39-37=2pt，cell_h=(186-39)/7=21pt；43 行占 903pt，余下
# pad_bottom=919-2-903=14pt。若 profile/font/window chrome 改变，需重新标定。
DEFAULT_PADDING = {
    "pad_top": 2,
    "pad_bottom": 14,
    "pad_left": 2,     # 左右边框 iTerm2 几乎没, 留小数
    "pad_right": 2,
}


def calibrate_from_measurements(window_frame, measurements):
    """两点 (或多点) 标定: 解 pad_top 和 cell_h 两个未知数。

    输入:
      window_frame: {"x", "y", "w", "h"} — hs.window:frame()
      measurements: list of (row, observed_screen_y_pixel) 至少 2 个点
        row 是 iTerm2 可见屏相对行号 (0 = 屏顶) · observed_screen_y 是屏上实测 y 像素

    公式:
      observed_y = window_frame.y + pad_top + row * cell_h
      → 两点方程:
        y1 - window_y = pad_top + row1 * cell_h
        y2 - window_y = pad_top + row2 * cell_h

    输出 (两点 exact 解, >2 点走最小二乘):
      {"pad_top": float, "cell_h": float, "method": "exact" | "lsq", "n": int}

    用法:
      1. 在 overlay 画两条十字 at row=5 和 row=30 (样例)
      2. 截屏量两条十字的实际 y screen 像素
      3. 调 calibrate_from_measurements(window_frame, [(5, y_measured_1), (30, y_measured_2)])
      4. 返回 pad_top + cell_h, 回写三处: DEFAULT_PADDING / Lua cellGeometry / iterm_state.json
    """
    if len(measurements) < 2:
        raise ValueError("need at least 2 measurement points")
    win_y = window_frame["y"]
    if len(measurements) == 2:
        (r1, y1), (r2, y2) = measurements
        if r1 == r2:
            raise ValueError("two points must be at different rows")
        cell_h = ((y2 - win_y) - (y1 - win_y)) / (r2 - r1)
        pad_top = (y1 - win_y) - r1 * cell_h
        return {"pad_top": pad_top, "cell_h": cell_h, "method": "exact", "n": 2}
    # 最小二乘 (>2 点):
    # y_i - win_y = pad_top + row_i * cell_h
    # [1 row_i] [pad_top cell_h]' = y_i - win_y
    n = len(measurements)
    sum_r = sum(r for r, _ in measurements)
    sum_y = sum(y - win_y for _, y in measurements)
    sum_rr = sum(r * r for r, _ in measurements)
    sum_ry = sum(r * (y - win_y) for r, y in measurements)
    # 正规方程组:
    # n * pad_top + sum_r * cell_h = sum_y
    # sum_r * pad_top + sum_rr * cell_h = sum_ry
    det = n * sum_rr - sum_r * sum_r
    if det == 0:
        raise ValueError("measurements are colinear in row (all same row)")
    pad_top = (sum_y * sum_rr - sum_r * sum_ry) / det
    cell_h = (n * sum_ry - sum_r * sum_y) / det
    return {"pad_top": pad_top, "cell_h": cell_h, "method": "lsq", "n": n}


def calibrate_horizontal(window_frame, measurements_x):
    """横向标定 (可选 · Bug#3 主罚单只提纵向偏差, 此处备查)。

    输入 measurements_x: list of (col, observed_screen_x_pixel)
    返回: {"pad_left": float, "cell_w": float}

    如果以后发现 pad_left/cell_w 也不准, 同样走两点标定。
    """
    if len(measurements_x) < 2:
        raise ValueError("need at least 2 measurement points")
    win_x = window_frame["x"]
    if len(measurements_x) == 2:
        (c1, x1), (c2, x2) = measurements_x
        if c1 == c2:
            raise ValueError("two points must be at different cols")
        cell_w = ((x2 - win_x) - (x1 - win_x)) / (c2 - c1)
        pad_left = (x1 - win_x) - c1 * cell_w
        return {"pad_left": pad_left, "cell_w": cell_w, "method": "exact", "n": 2}
    n = len(measurements_x)
    sum_c = sum(c for c, _ in measurements_x)
    sum_x = sum(x - win_x for _, x in measurements_x)
    sum_cc = sum(c * c for c, _ in measurements_x)
    sum_cx = sum(c * (x - win_x) for c, x in measurements_x)
    det = n * sum_cc - sum_c * sum_c
    if det == 0:
        raise ValueError("measurements are colinear in col")
    pad_left = (sum_x * sum_cc - sum_c * sum_cx) / det
    cell_w = (n * sum_cx - sum_c * sum_x) / det
    return {"pad_left": pad_left, "cell_w": cell_w, "method": "lsq", "n": n}


def compute_cell_dimensions(window_frame, grid, padding=None):
    """从 window frame 像素 + grid 尺寸算出 cell_w/cell_h + padding。

    输入:
      window_frame: {"x": float, "y": float, "w": float, "h": float}
      grid: {"cols": int, "rows": int}
      padding: {"pad_top": ..., "pad_bottom": ..., "pad_left": ..., "pad_right": ...}
               (None → 使用 DEFAULT_PADDING)

    输出:
      {"cell_w": float, "cell_h": float, "pad_top": ..., ...}
    """
    pad = padding or DEFAULT_PADDING
    content_w = window_frame["w"] - pad["pad_left"] - pad["pad_right"]
    content_h = window_frame["h"] - pad["pad_top"] - pad["pad_bottom"]
    cell_w = content_w / grid["cols"] if grid["cols"] > 0 else 0
    cell_h = content_h / grid["rows"] if grid["rows"] > 0 else 0
    return {
        "cell_w": cell_w,
        "cell_h": cell_h,
        **pad,
    }


def coord_to_pixel(row, col, window_frame, cell_dims):
    """f(row, col) → (x_pix, y_pix) screen 全局像素。

    输入:
      row, col: iTerm2 grid 坐标 (0-indexed · col=0 最左 · row=0 最上)
      window_frame: {"x", "y", "w", "h"}
      cell_dims: {"cell_w", "cell_h", "pad_top", ..., "pad_left", ...} (compute_cell_dimensions 输出)

    输出:
      (x_pix, y_pix): macOS screen 全局像素 (左上角原点)
    """
    x_pix = window_frame["x"] + cell_dims["pad_left"] + col * cell_dims["cell_w"]
    y_pix = window_frame["y"] + cell_dims["pad_top"] + row * cell_dims["cell_h"]
    return x_pix, y_pix


# —— iTerm2 py API 侧: 导出 grid info —————————————————————————————————

async def main(connection):
    app = await iterm2.async_get_app(connection)
    _log("coord_engine started")

    @iterm2.RPC
    async def coord_export_state(session_id: str = iterm2.Reference("id")):
        """iTerm2 热键 or cron 触发: 导出当前活跃 session 的 grid info 到 state file。
        HS 侧随后补充 window_frame 像素字段。
        """
        session = app.get_session_by_id(session_id)
        if not session:
            _log(f"export FAIL (session {session_id[:8]} not found)")
            return
        grid = session.grid_size  # api_pb2.Size | None — 用 .width/.height, 不可下标 (11/16 评审终验修)
        if not grid:
            _log(f"export FAIL (grid_size is None for session {session_id[:8]})")
            return
        state = {
            "session_id": session_id,
            "grid": {"cols": grid.width, "rows": grid.height},
        }
        _write_state(state)
        _log(f"export OK cols={grid.width} rows={grid.height}")

    @iterm2.RPC
    async def coord_lookup(
        session_id: str = iterm2.Reference("id"),
        row: int = 0,
        col: int = 0,
    ):
        """RPC 给 HS 调: 返回 (row, col) 对应的 screen 像素坐标。
        依赖 HS 侧先把 window_frame 回灌到 state file。
        """
        window_frame = _read_hs_reported_frame()
        if not window_frame:
            _log(f"lookup FAIL (window_frame 未由 HS 回灌)")
            return None
        session = app.get_session_by_id(session_id)
        if not session:
            return None
        grid = session.grid_size  # api_pb2.Size | None (同 export)
        if not grid:
            _log(f"lookup FAIL (grid_size is None)")
            return None
        cell_dims = compute_cell_dimensions(window_frame, {"cols": grid.width, "rows": grid.height})
        x, y = coord_to_pixel(row, col, window_frame, cell_dims)
        _log(f"lookup ({row},{col}) → ({x:.1f}, {y:.1f})  cell=({cell_dims['cell_w']:.2f},{cell_dims['cell_h']:.2f})")
        return {"x": x, "y": y, "cell_w": cell_dims["cell_w"], "cell_h": cell_dims["cell_h"]}

    # 十字标定调试: HS 侧热键调这个 RPC + 自己画十字
    # python 只负责算, 画十字归 HS (WP0/WP4 的活)

    await coord_export_state.async_register(connection, timeout=60)
    await coord_lookup.async_register(connection, timeout=60)
    _log("RPC registered: coord_export_state, coord_lookup")


if __name__ == "__main__":
    iterm2.run_forever(main)
