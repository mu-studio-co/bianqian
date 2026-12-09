#!/usr/bin/env python3
"""Dependency-free helpers for install.command.

Keeping init.lua edits here makes them atomic and makes idempotence testable
without touching a user's real Hammerspoon configuration.
"""

from __future__ import annotations

import argparse
import json
import os
import py_compile
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


BEGIN = "-- BEGIN BIANQIAN MANAGED BLOCK"
END = "-- END BIANQIAN MANAGED BLOCK"
BLOCK = f"""{BEGIN}
pcall(require, "hs.ipc")
if bianqianOverlay and type(bianqianOverlay.stop) == "function" then
  pcall(function() bianqianOverlay.stop() end)
end
local bianqianOk, bianqianController = pcall(
  dofile,
  hs.configdir .. "/bianqian/overlay_controller.lua"
)
if bianqianOk then
  bianqianOverlay = bianqianController
  bianqianOverlay.start()
else
  pcall(hs.menuIcon, true) -- 便签没起来: 还原 HS 锤子, 菜单栏留一个入口
  hs.alert.show("便签回帖加载失败，请重跑 install.command（Hammerspoon 锤子图标已恢复）")
  print("bianqian load error: " .. tostring(bianqianController))
end
{END}
"""


def atomic_text_write(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(temp_name, path)
    finally:
        if os.path.exists(temp_name):
            os.unlink(temp_name)


def write_config(path: Path, python: str) -> dict:
    # Keep the venv entrypoint itself. resolve() would follow its symlink back
    # to the base interpreter and silently lose the venv's iterm2 package.
    payload = {"python": os.path.abspath(os.path.expanduser(python)), "schema": 1}
    atomic_text_write(path, json.dumps(payload, indent=2, ensure_ascii=False) + "\n")
    return {"ok": True, "path": str(path), **payload}


def inject_init(path: Path) -> dict:
    original = path.read_text(encoding="utf-8") if path.exists() else ""
    pattern = re.compile(
        rf"(?ms)^{re.escape(BEGIN)}\n.*?^{re.escape(END)}\n?"
    )
    without_old = pattern.sub("", original).rstrip()
    updated = (without_old + "\n\n" if without_old else "") + BLOCK
    if updated == original:
        return {"ok": True, "changed": False, "backup": None}

    backup = None
    if path.exists() and original:
        stamp = time.strftime("%Y%m%d-%H%M%S")
        backup_path = path.with_name(f"{path.name}.bianqian-backup-{stamp}")
        shutil.copy2(path, backup_path)
        backup = str(backup_path)
    atomic_text_write(path, updated)
    return {"ok": True, "changed": True, "backup": backup}


def probe_bridge(bridge: Path, timeout: int) -> dict:
    try:
        result = subprocess.run(
            [sys.executable, str(bridge), "probe"],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "probe-timeout", "timeout": timeout}

    payload = None
    for line in reversed(result.stdout.splitlines()):
        try:
            payload = json.loads(line)
            break
        except json.JSONDecodeError:
            continue
    if isinstance(payload, dict) and (
        payload.get("ok") is True
        or payload.get("error") in {"no-selection", "no-active-session"}
    ):
        return {"ok": True, "bridge": payload}
    return {
        "ok": False,
        "error": "probe-failed",
        "returncode": result.returncode,
        "bridge": payload,
        "stderr": result.stderr[-800:],
    }


def serve_handshake(root: Path, python: str | None = None) -> dict:
    """UX#11: 常驻 bridge 入口纳管——起 serve、ping、关 stdin, 必须 ready+pong+干净退出。
    不连真 iTerm(ANNOTATE_SERVE_NO_WARM=1), 也不碰 runtime。"""
    env = {**os.environ, "ANNOTATE_SERVE_NO_WARM": "1"}
    try:
        result = subprocess.run(
            [python or sys.executable, str(root / "overlay_bridge.py"), "serve"],
            input='{"id": 1, "cmd": "ping"}\n', capture_output=True, text=True,
            timeout=20, env=env, cwd=str(root),
        )
    except subprocess.TimeoutExpired:
        return {"ok": False, "error": "serve-timeout"}
    lines = []
    for raw in result.stdout.splitlines():
        try:
            lines.append(json.loads(raw))
        except json.JSONDecodeError:
            continue
    ready = any(item.get("event") == "ready" for item in lines)
    pong = any(item.get("id") == 1 and (item.get("result") or {}).get("pong") for item in lines)
    return {"ok": ready and pong and result.returncode == 0,
            "ready": ready, "pong": pong, "returncode": result.returncode}


def self_test(root: Path) -> dict:
    core = [
        root / "anchor_store.py",
        root / "orphan_gc.py",
        root / "overlay_bridge.py",
        root / "bianqian_c.py",
        root / "coord_engine.py",
    ]
    core.append(root / "capture_diag.py")
    for source in core:
        py_compile.compile(str(source), doraise=True)
    serve = serve_handshake(root)
    if not serve["ok"]:
        raise AssertionError(f"bridge serve handshake failed: {serve}")
    with tempfile.TemporaryDirectory(prefix="bianqian-installer-test-") as temp:
        init = Path(temp) / "init.lua"
        init.write_text("-- keep me\n", encoding="utf-8")
        first = inject_init(init)
        after_first = init.read_text(encoding="utf-8")
        second = inject_init(init)
        after_second = init.read_text(encoding="utf-8")
        if not first["changed"] or second["changed"] or after_first != after_second:
            raise AssertionError("init.lua injection is not idempotent")
        if after_second.count(BEGIN) != 1 or "-- keep me" not in after_second:
            raise AssertionError("managed block damaged existing init.lua content")
    return {"ok": True, "compiled": len(core), "init_idempotent": True,
            "serve_handshake": True}


def main() -> int:
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    write = sub.add_parser("write-config")
    write.add_argument("path", type=Path)
    write.add_argument("python")
    inject = sub.add_parser("inject-init")
    inject.add_argument("path", type=Path)
    probe = sub.add_parser("probe")
    probe.add_argument("bridge", type=Path)
    probe.add_argument("--timeout", type=int, default=15)
    test = sub.add_parser("self-test")
    test.add_argument("root", type=Path)
    args = parser.parse_args()

    if args.command == "write-config":
        result = write_config(args.path, args.python)
    elif args.command == "inject-init":
        result = inject_init(args.path)
    elif args.command == "probe":
        result = probe_bridge(args.bridge, args.timeout)
    else:
        result = self_test(args.root)
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result.get("ok") else 2


if __name__ == "__main__":
    raise SystemExit(main())
