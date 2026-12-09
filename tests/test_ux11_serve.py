"""UX#11 常驻 bridge(serve)契约: 行协议 / 重连 / 不重放 commit / 与一次性路径逐字段一致。
—— 2026-12-02
"""
import asyncio
import contextlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import overlay_bridge as ob

import sys as _sys
_sys.path.insert(0, str(Path(__file__).resolve().parent))
import diag_sandbox  # noqa: E402

# 诊断路径指进临时目录, 活目录跑测试也不污染用户 runtime/diag(12/09)
setUpModule = diag_sandbox.start
tearDownModule = diag_sandbox.stop

ROOT = Path(__file__).resolve().parents[1]


def run_loop(requests, connect=None, patches=()):
    """把请求逐行喂给 serve_loop, 返回写出的全部消息。"""
    out = []

    async def main():
        q = asyncio.Queue()
        for item in requests:
            q.put_nowait(item if isinstance(item, str) else json.dumps(item))
        q.put_nowait(None)
        await ob.serve_loop(q, out.append, connect=connect)

    with contextlib.ExitStack() as stack:
        for p in patches:
            stack.enter_context(p)
        asyncio.run(main())
    return out


class FakeConn:
    pass


class ServeLoopTest(unittest.TestCase):
    def setUp(self):
        self.connects = 0

    async def _connect_ok(self):
        self.connects += 1
        return FakeConn()

    def test_ready_ping_bad_unknown_and_eof_exit(self):
        out = run_loop(['{"id": 1, "cmd": "ping"}', "not json", '[1,2]',
                        {"id": 2, "cmd": "nope"}], connect=self._connect_ok)
        self.assertEqual(out[0], {"event": "ready"}, "启动先报 ready")
        self.assertTrue(out[1]["result"]["pong"])
        self.assertEqual(out[2]["result"]["error"], "bad-request")
        self.assertEqual(out[3]["result"]["error"], "bad-request")
        self.assertEqual(out[4], {"id": 2, "result": {"ok": False, "error": "unknown-command"}})
        self.assertEqual(len(out), 5, "stdin EOF → 退出循环")

    def test_probe_reuses_one_warm_connection(self):
        seen = []

        async def fake_probe(conn, gesture=None):
            seen.append((conn, gesture))
            return {"ok": True, "quote": "q", "session_id": "S"}

        out = run_loop([{"id": i, "cmd": "probe", "gesture": '{"up_ago_ms": 3}'} for i in (1, 2, 3)],
                       connect=self._connect_ok,
                       patches=[mock.patch.object(ob, "probe_result", fake_probe)])
        self.assertEqual(self.connects, 1, "三次 probe 共用一次连接(闲时预热那次)")
        self.assertEqual([m["id"] for m in out[1:]], [1, 2, 3])
        self.assertEqual(seen[0][1], {"up_ago_ms": 3}, "gesture 透传")
        self.assertIs(seen[0][0], seen[2][0])

    def test_probe_reconnects_once_after_drop(self):
        state = {"probe_calls": 0}

        async def flaky_probe(conn, gesture=None):
            state["probe_calls"] += 1
            if state["probe_calls"] == 1:
                raise ConnectionError("socket closed")
            return {"ok": True}

        out = run_loop([{"id": 1, "cmd": "probe"}, {"id": 2, "cmd": "ping"}],
                       connect=self._connect_ok,
                       patches=[mock.patch.object(ob, "probe_result", flaky_probe)])
        self.assertEqual(out[1], {"id": 1, "result": {"ok": True}}, "断线 → 重连重试一次成功")
        self.assertEqual(self.connects, 2, "第二次请求前重建连接(不拿死连接干活)")
        self.assertEqual(out[2]["result"]["reconnects"], 1)

    def test_connect_failure_reports_class_name_only(self):
        async def refuse():
            raise OSError("Connection refused: secret-path-zq")

        out = run_loop([{"id": 1, "cmd": "probe"}], connect=refuse)
        self.assertEqual(out[1]["result"], {"ok": False, "error": "daemon-error", "detail": "OSError"})
        self.assertNotIn("secret-path", json.dumps(out), "错误只报类名, 不带细节文本")

    def test_commit_is_never_retried(self):
        calls = []

        async def failing_commit(note, geom, conn):
            calls.append(note)
            raise ConnectionError("drop")

        out = run_loop([{"id": 7, "cmd": "commit", "note": "n", "geom": '{"vsource":"ax"}'}],
                       connect=self._connect_ok,
                       patches=[mock.patch.object(ob, "commit_async", failing_commit)])
        self.assertEqual(calls, ["n"], "commit 只做一次, 绝不重放")
        self.assertEqual(out[1]["result"]["error"], "daemon-error")

    def test_gc_extra_rides_once_then_clears(self):
        async def gc_probe(conn, gesture=None):
            if not ob._GC_EXTRA:
                ob._GC_EXTRA["archived"] = 2
            return {"ok": True}

        async def plain_probe(conn, gesture=None):
            return {"ok": True}

        out = run_loop([{"id": 1, "cmd": "probe"}], connect=self._connect_ok,
                       patches=[mock.patch.object(ob, "probe_result", gc_probe)])
        self.assertEqual(out[1]["result"]["archived"], 2)
        out = run_loop([{"id": 2, "cmd": "probe"}], connect=self._connect_ok,
                       patches=[mock.patch.object(ob, "probe_result", plain_probe)])
        self.assertNotIn("archived", out[1]["result"], "常驻进程逐请求清 GC 摘要")


class ParityTest(unittest.TestCase):
    """守护进程与一次性路径共用同一套函数, 结果逐字段一致。"""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.patches = [mock.patch.object(ob, "PENDING", self.tmp / "pending.json")]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in self.patches:
            p.stop()

    def write_pending(self):
        ob.PENDING.write_text(json.dumps({
            "diag_id": "d", "session_id": "S", "coord": {}, "raw_abs_y": {},
            "quote": "q", "snapshot": "s", "ts": time.time(),
            "line_signatures": {"rows": []}}))

    def test_commit_async_matches_oneshot(self):
        relocation = {"status": "unchanged"}
        ids = iter(["A1", "A1"])
        with mock.patch.object(ob.anchor_store, "add_anchor", lambda *a, **k: next(ids)), \
                mock.patch.object(ob, "relocate_for_commit", lambda p: (p, dict(relocation))):
            self.write_pending()
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                self.assertEqual(ob.commit("note", {"vsource": "ax"}), 0)
            oneshot = json.loads(buf.getvalue())

        async def fake_relocate(pending, conn):
            return pending, dict(relocation, ms=0)

        with mock.patch.object(ob.anchor_store, "add_anchor", lambda *a, **k: "A1"), \
                mock.patch.object(ob, "relocate_for_commit_async", fake_relocate):
            self.write_pending()
            daemon = asyncio.run(ob.commit_async("note", {"vsource": "ax"}, object()))
        oneshot["relocation"].pop("ms", None)
        daemon["relocation"].pop("ms", None)
        self.assertEqual(daemon, oneshot)

    def test_commit_async_missing_pending(self):
        self.assertEqual(asyncio.run(ob.commit_async("n", None, object())),
                         {"ok": False, "error": "no-pending-selection"})

    def test_relocate_async_timeout_is_skipped(self):
        async def slow(conn, pending):
            await asyncio.sleep(5)

        with mock.patch.object(ob, "_relocate_live", slow), \
                mock.patch.object(ob, "RELOCATE_TIMEOUT", 0.05):
            out, rel = asyncio.run(ob.relocate_for_commit_async({"x": 1}, object()))
        self.assertEqual(out, {"x": 1})
        self.assertEqual(rel["status"], "skipped")
        self.assertEqual(rel["reason"], "TimeoutError")


class ServeProcessTest(unittest.TestCase):
    def test_real_process_handshake_and_clean_exit(self):
        env = {**os.environ, "ANNOTATE_SERVE_NO_WARM": "1"}
        started = time.monotonic()
        result = subprocess.run([sys.executable, str(ROOT / "overlay_bridge.py"), "serve"],
                                input='{"id": 1, "cmd": "ping"}\n', capture_output=True,
                                text=True, timeout=20, env=env, cwd=str(ROOT))
        lines = [json.loads(x) for x in result.stdout.splitlines()]
        self.assertEqual(lines[0], {"event": "ready"})
        self.assertTrue(lines[1]["result"]["pong"])
        self.assertEqual(result.returncode, 0, "stdin 关闭即干净退出, 不留孤儿")
        self.assertLess(time.monotonic() - started, 10)


if __name__ == "__main__":
    unittest.main()
