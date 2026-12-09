"""测试卫生: 把 capture_diag 的诊断路径整体指进临时目录。

背景(2026-12-09 自查): test_anchor_spans / test_ux11_serve / test_ux7_relocate 走
bridge 的 commit/probe 路径会调 capture_diag.record, 而 DIAG_DIR 默认是**所在仓库**的
runtime/diag——在用户活目录跑 pytest 就把测试行写进她的真诊断。

用法(模块级): setUpModule = diag_sandbox.start; tearDownModule = diag_sandbox.stop
stop 时顺带核账: 仓库真诊断目录下的文件在本模块运行期间一个字节都不许变, 否则报错。
—— 2026-12-09
"""

import tempfile
from pathlib import Path
from unittest import mock

import capture_diag

_state = {}


def _fingerprint(directory: Path) -> dict:
    if not directory.exists():
        return {}
    return {p.name: (p.stat().st_size, p.stat().st_mtime_ns)
            for p in directory.iterdir() if p.is_file()}


def start():
    real = capture_diag.DIAG_DIR
    tmp = tempfile.TemporaryDirectory()
    fake = Path(tmp.name) / "diag"
    patches = []
    # 所有挂在 DIAG_DIR 下的路径常量一并改指(含以后新增的), 不靠逐个点名
    for name, value in list(vars(capture_diag).items()):
        if isinstance(value, Path) and (value == real or real in value.parents):
            patches.append(mock.patch.object(capture_diag, name, fake / value.relative_to(real)))
    for p in patches:
        p.start()
    _state.update(tmp=tmp, patches=patches, real=real, before=_fingerprint(real))


def stop():
    for p in reversed(_state.get("patches", [])):
        p.stop()
    _state["tmp"].cleanup()
    before, after = _state["before"], _fingerprint(_state["real"])
    changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))
    if changed:
        raise AssertionError(f"测试写进了仓库真诊断目录 {_state['real']}: {changed}")
