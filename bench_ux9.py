#!/usr/bin/env python3
"""UX#9 CPU / latency bench — one command, safe to run on any install.

  python3 bench_ux9.py poll  [--seconds 10]
      Opens a throwaway iTerm2 window, fills some scrollback, then measures
      the tracker's per-tick work (line info + visible rows + hashing) at the
      idle cadence and at the fast cadence. Reports CPU of this process (the
      tracker's stand-in) and of iTerm2 itself, against an idle baseline.
      The window is closed afterwards.

  python3 bench_ux9.py watch [--seconds 10]
      Passive: samples Hammerspoon / iTerm2 / tracker CPU while *you* scroll
      a window that has notes, and (bench flag on) reads per-frame render
      timings written by the controller. Touches nothing else.

Prints one JSON summary. No terminal text is read or stored.
—— 2026-12-02
"""

from __future__ import annotations

import argparse
import asyncio
import json
import os
import re
import statistics
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(ROOT))
RUNTIME = ROOT / "runtime"
BENCH_FLAG = RUNTIME / "diag" / "bench"
RENDER_TIMING = RUNTIME / "diag" / "render_timing.jsonl"


def _parse_cputime(text: str) -> float:
    """ps cputime: [[dd-]hh:]mm:ss[.cc] → seconds."""
    text = text.strip()
    days = 0
    if "-" in text:
        d, text = text.split("-", 1)
        days = int(d)
    parts = [float(p) for p in text.split(":")]
    seconds = 0.0
    for p in parts:
        seconds = seconds * 60 + p
    return days * 86400 + seconds


def cpu_seconds(pids: list[int]) -> dict[int, float]:
    if not pids:
        return {}
    out = subprocess.run(["ps", "-o", "pid=,cputime=", "-p", ",".join(map(str, pids))],
                         capture_output=True, text=True).stdout
    result = {}
    for line in out.splitlines():
        m = re.match(r"\s*(\d+)\s+(\S+)", line)
        if m:
            result[int(m.group(1))] = _parse_cputime(m.group(2))
    return result


def pids_named(pattern: str, full=False) -> list[int]:
    args = ["pgrep", "-f" if full else "-x", pattern]
    out = subprocess.run(args, capture_output=True, text=True).stdout
    return [int(x) for x in out.split()]


def ncpu() -> int:
    return os.cpu_count() or 1


def _pct(cpu: float, wall: float) -> float:
    return round(cpu / wall * 100, 2) if wall > 0 else 0.0


# ---------------------------------------------------------------- poll mode
async def _poll_bench(connection, seconds: float, rounds: int = 3) -> dict:
    import iterm2
    import overlay_bridge as ob

    window = await iterm2.Window.async_create(connection)
    try:
        session = None
        for _ in range(40):  # 新窗的 tab/session 要等 app 模型刷新才看得见
            app = await iterm2.async_get_app(connection)
            fresh = app.get_window_by_id(window.window_id)
            tab = fresh.current_tab if fresh else None
            session = tab.current_session if tab else None
            if session:
                break
            await asyncio.sleep(0.1)
        if session is None:
            raise RuntimeError("bench window has no session")
        await session.async_send_text("seq 1 3000\n")
        await asyncio.sleep(1.5)
        iterm = pids_named("iTerm2")

        async def phase(interval):
            me0 = time.process_time()
            it0 = sum(cpu_seconds(iterm).values())
            t0 = time.monotonic()
            ticks = 0
            while time.monotonic() - t0 < seconds:
                if interval is not None:
                    await ob._poll_viewport(connection, session)
                    ticks += 1
                    await asyncio.sleep(interval)
                else:
                    await asyncio.sleep(0.25)
            wall = time.monotonic() - t0
            me = time.process_time() - me0
            it = sum(cpu_seconds(iterm).values()) - it0
            return {"interval": interval, "ticks": ticks, "wall_s": round(wall, 2),
                    "tracker_pct_core": _pct(me, wall), "iterm_pct_core": _pct(it, wall)}

        rounds_out = []
        for _ in range(rounds):  # 轮流测, 抵消 iTerm 背景噪声的漂移
            baseline = await phase(None)
            idle = await phase(ob.TRACK_INTERVAL)
            fast = await phase(ob.TRACK_FAST_INTERVAL)
            rounds_out.append((baseline, idle, fast))
    finally:
        try:
            await window.async_close(force=True)
        except Exception:
            pass

    def total(p):
        return p["tracker_pct_core"] + p["iterm_pct_core"]

    def med(values):
        return round(statistics.median(values), 2)

    idle_add = [total(i) - total(b) for b, i, _ in rounds_out]
    fast_add = [total(f) - total(b) for b, _, f in rounds_out]
    fast_over_idle = [total(f) - total(i) for _, i, f in rounds_out]
    return {
        "mode": "poll", "cpus": ncpu(), "seconds_per_phase": seconds,
        "rounds": rounds, "idle_interval": ob.TRACK_INTERVAL,
        "fast_interval": ob.TRACK_FAST_INTERVAL, "fast_hold_s": ob.TRACK_FAST_HOLD,
        "raw": [{"baseline": b, "idle": i, "fast": f} for b, i, f in rounds_out],
        "median_pct_core": {
            "idle_vs_baseline": med(idle_add),
            "fast_vs_baseline": med(fast_add),
            "fast_vs_idle": med(fast_over_idle),
            "tracker_fast_vs_idle": med([f["tracker_pct_core"] - i["tracker_pct_core"]
                                         for _, i, f in rounds_out]),
        },
        "median_pct_machine_fast_vs_idle": round(med(fast_over_idle) / ncpu(), 2),
    }


def poll_mode(seconds: float, rounds: int = 3) -> dict:
    import iterm2
    box = {}

    async def main(connection):
        box["result"] = await _poll_bench(connection, seconds, rounds)

    iterm2.run_until_complete(main)
    return box["result"]


# --------------------------------------------------------------- watch mode
def watch_mode(seconds: float, step: float = 0.5) -> dict:
    groups = {
        "hammerspoon": pids_named("Hammerspoon"),
        "iterm2": pids_named("iTerm2"),
        "tracker": [p for p in pids_named(r"(bianqian_c|overlay_bridge)\.py watch", full=True)],
    }
    BENCH_FLAG.parent.mkdir(parents=True, exist_ok=True)
    RENDER_TIMING.unlink(missing_ok=True)
    BENCH_FLAG.write_text("on\n")
    samples = {name: [] for name in groups}
    try:
        prev = {name: sum(cpu_seconds(p).values()) for name, p in groups.items()}
        t_prev = time.monotonic()
        end = t_prev + seconds
        while time.monotonic() < end:
            time.sleep(step)
            now = time.monotonic()
            for name, p in groups.items():
                cur = sum(cpu_seconds(p).values())
                samples[name].append(_pct(cur - prev[name], now - t_prev))
                prev[name] = cur
            t_prev = now
    finally:
        BENCH_FLAG.unlink(missing_ok=True)
    frames = []
    try:
        for line in RENDER_TIMING.read_text().splitlines():
            frames.append(json.loads(line))
    except (OSError, json.JSONDecodeError):
        pass
    lat = [f["render_end"] - f["sampled_at"] for f in frames
           if isinstance(f.get("sampled_at"), (int, float))]
    cost = [f["render_end"] - f["render_start"] for f in frames]

    def summary(values):
        if not values:
            return None
        values = sorted(values)
        return {"mean": round(statistics.mean(values), 2), "max": round(values[-1], 2),
                "p95": round(values[int(0.95 * (len(values) - 1))], 2)}

    def ms(values):
        if not values:
            return None
        values = sorted(v * 1000 for v in values)
        return {"p50": round(values[len(values) // 2], 1),
                "p95": round(values[int(0.95 * (len(values) - 1))], 1),
                "max": round(values[-1], 1), "n": len(values)}

    return {
        "mode": "watch", "cpus": ncpu(), "seconds": seconds, "step_s": step,
        "pids": {k: len(v) for k, v in groups.items()},
        "cpu_pct_core": {name: summary(v) for name, v in samples.items()},
        "frames": len(frames),
        "reused_canvases": sum(f.get("reused", 0) for f in frames),
        "created_canvases": sum(f.get("created", 0) for f in frames),
        "sample_to_drawn_ms": ms(lat),
        "render_cost_ms": ms(cost),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("mode", choices=["poll", "watch"])
    parser.add_argument("--seconds", type=float, default=10.0)
    parser.add_argument("--rounds", type=int, default=3)
    args = parser.parse_args()
    result = (poll_mode(args.seconds, args.rounds) if args.mode == "poll"
              else watch_mode(args.seconds))
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
