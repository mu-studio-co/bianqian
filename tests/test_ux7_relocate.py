"""UX#7 落锚重定位契约: 命中(原位/真滚屏/原地重画)/失配/多行/兜底。

捕获→落锚之间屏幕被 Claude Code 推走, 落锚那一刻用 WP3 签名机器重定位一次。
唯一命中才认、整组平移保结构; 认不出宁 stale 不错位; 连不上 iTerm 照旧落锚。
—— 2026-12-01
"""
import asyncio
import contextlib
import io
import json
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import anchor_store
import overlay_bridge as ob

import sys as _sys
_sys.path.insert(0, str(Path(__file__).resolve().parent))
import diag_sandbox  # noqa: E402

# 诊断路径指进临时目录, 活目录跑测试也不污染用户 runtime/diag(12/09)
setUpModule = diag_sandbox.start
tearDownModule = diag_sandbox.stop

H = ob.terminal_row_hash


def make_pending(rows_text, first_abs, first_visible, col_start=4, col_end=20,
                 with_spans=True):
    """rows_text: 选中的各行文本, 从绝对行 first_abs 开始, 捕获时 first_visible。"""
    n = len(rows_text)
    start_row = first_abs - first_visible
    end_row = start_row + n - 1
    pending = {
        "session_id": "S",
        "coord": {"start": {"col": col_start, "visible_row": start_row},
                  "end": {"col": col_end, "visible_row": end_row}},
        "raw_abs_y": {"start": first_abs, "end": first_abs + n - 1},
        "snapshot": "\n".join(rows_text),
        "quote": " ".join(rows_text),
        "line_signatures": {
            "version": 1,
            "first_visible_at_capture": first_visible,
            "overflow_at_capture": 0,
            "rows": [{"absolute_line": first_abs + i,
                      "capture_visible_row": start_row + i,
                      "text_hash": H(t)} for i, t in enumerate(rows_text)],
        },
        "ts": time.time(),
    }
    if with_spans:
        spans = []
        for i in range(n):
            x = 40 if i == 0 else 2
            w = 300 if i < n - 1 else 120
            spans.append({"visible_row": start_row + i, "x": x, "w": w,
                          "source": "grid"})
        pending["selection_spans"] = {"version": 1,
                                      "window_size": {"w": 800, "h": 600},
                                      "rows": spans}
    return pending


def screen(first_visible, rows, placed):
    """placed: {absolute_line: text}; 其余行填各不相同的噪声。"""
    hashes = {first_visible + i: H(f"noise {first_visible + i}") for i in range(rows)}
    for absolute, text in placed.items():
        if first_visible <= absolute < first_visible + rows:
            hashes[absolute] = H(text)
    info = {"first_visible": first_visible, "overflow": 0, "rows": rows}
    return info, hashes


class RelocatePendingTests(unittest.TestCase):
    def test_unchanged_is_zero_rewrite_fast_path(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(100, 20, {110: "kafka-automation"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "unchanged")

    def test_native_scroll_moves_whole_group(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(105, 20, {110: "kafka-automation"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=False)
        self.assertEqual(rel, {"status": "moved", "delta": -5, "rescue_delta": 0,
                               "coverage": "visible"})
        self.assertEqual(out["coord"]["start"]["visible_row"], 5)
        self.assertEqual(out["coord"]["start"]["col"], 4)
        self.assertEqual(out["raw_abs_y"], pending["raw_abs_y"])  # 文字本身没换绝对行
        self.assertEqual(out["selection_spans"]["rows"][0]["visible_row"], 5)
        self.assertEqual(out["selection_spans"]["rows"][0]["x"], 40)
        self.assertEqual(out["line_signatures"]["first_visible_at_capture"], 105)
        self.assertEqual(out["line_signatures"]["rows"][0]["capture_visible_row"], 5)
        # 原 pending 不被改写
        self.assertEqual(pending["coord"]["start"]["visible_row"], 10)
        self.assert_tracker_agrees(out, info, hashes, viewport_search=False)

    def test_in_place_redraw_moves_via_viewport_search(self):
        # tmux/Claude Code: first_visible 不动, 文字被重画到上方 4 行
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(100, 20, {106: "kafka-automation",
                                        110: "────────────"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertEqual(rel["status"], "moved")
        self.assertEqual((rel["delta"], rel["rescue_delta"]), (-4, -4))
        self.assertEqual(out["coord"]["start"]["visible_row"], 6)
        self.assertEqual(out["raw_abs_y"], {"start": 106, "end": 106})
        self.assertEqual(out["line_signatures"]["rows"][0]["absolute_line"], 106)
        self.assert_tracker_agrees(out, info, hashes, viewport_search=True)

    def test_far_redraw_without_viewport_search_is_stale_not_misplaced(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(100, 20, {102: "kafka-automation",
                                        110: "────────────"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=False)
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "stale")

    def test_pushed_off_screen_is_hidden(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(140, 20, {})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=False)
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "hidden")

    def test_viewport_text_gone_is_hidden(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        info, hashes = screen(100, 20, {110: "something else"})
        _, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertEqual(rel["status"], "hidden")
        self.assertEqual(rel["reason"], "viewport-signature-missing")

    def test_ambiguous_match_fails_closed(self):
        pending = make_pending(["same line"], 110, 100)
        info, hashes = screen(100, 20, {103: "same line", 107: "same line",
                                        110: "other"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertIs(out, pending)
        self.assertEqual(rel["reason"], "viewport-signature-ambiguous")

    def test_multiline_group_shifts_together_keeping_span_shape(self):
        texts = ["first line of quote", "middle line", "last line"]
        pending = make_pending(texts, 110, 100)
        info, hashes = screen(100, 20, {108: texts[0], 109: texts[1],
                                        110: texts[2]})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertEqual((rel["status"], rel["delta"]), ("moved", -2))
        rows = out["selection_spans"]["rows"]
        self.assertEqual([r["visible_row"] for r in rows], [8, 9, 10])
        self.assertEqual([(r["x"], r["w"]) for r in rows],
                         [(40, 300), (2, 300), (2, 120)])
        self.assertEqual(out["coord"]["start"]["visible_row"], 8)
        self.assertEqual(out["coord"]["end"]["visible_row"], 10)
        self.assertEqual(out["coord"]["end"]["col"], 20)
        self.assert_tracker_agrees(out, info, hashes, viewport_search=True)

    def test_multiline_partial_match_is_rejected(self):
        texts = ["first line of quote", "middle line", "last line"]
        pending = make_pending(texts, 110, 100)
        # 只有两行挪过去, 第三行被改写 → 整组不认
        info, hashes = screen(100, 20, {108: texts[0], 109: texts[1],
                                        110: "rewritten"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=True)
        self.assertIs(out, pending)
        self.assertIn(rel["status"], {"hidden", "stale"})

    def test_scroll_leaving_top_row_offscreen_is_partial_move(self):
        texts = ["row a", "row b", "row c"]
        pending = make_pending(texts, 110, 100)
        info, hashes = screen(111, 20, {111: "row b", 112: "row c"})
        out, rel = ob.relocate_pending(pending, info, hashes, viewport_search=False)
        self.assertEqual((rel["status"], rel["coverage"]), ("moved", "partial"))
        self.assertEqual([r["visible_row"] for r in out["selection_spans"]["rows"]],
                         [-1, 0, 1])

    def test_without_signatures_is_legacy(self):
        pending = make_pending(["x"], 110, 100)
        del pending["line_signatures"]
        out, rel = ob.relocate_pending(pending, *screen(100, 20, {}), True)
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "legacy")

    def assert_tracker_agrees(self, anchor, info, hashes, viewport_search):
        """tracker 接手后首判: 原位可见、delta=0 —— 与落锚结论不打架。"""
        verdict = ob.evaluate_anchor_tracking(
            anchor, info, hashes, 0, allow_viewport_search=viewport_search)
        self.assertEqual(verdict["status"], "visible")
        self.assertEqual(verdict["visible_delta"], 0)


class RelocateForCommitFallbackTests(unittest.TestCase):
    def test_connection_refused_falls_back_to_capture_coords(self):
        pending = make_pending(["x"], 110, 100)

        def refused(job):
            raise SystemExit(1)  # iterm2.run_until_complete 的拒连行为
        out, rel = ob.relocate_for_commit(pending, runner=refused)
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "skipped")
        self.assertEqual(rel["reason"], "SystemExit")
        self.assertIsInstance(rel["ms"], int)

    def test_timeout_falls_back(self):
        pending = make_pending(["x"], 110, 100)

        async def slow(connection, p):
            await asyncio.sleep(5)

        with mock.patch.object(ob, "_relocate_live", slow), \
                mock.patch.object(ob, "RELOCATE_TIMEOUT", 0.05):
            out, rel = ob.relocate_for_commit(
                pending, runner=lambda job: asyncio.run(job(None)))
        self.assertIs(out, pending)
        self.assertEqual(rel["status"], "skipped")
        self.assertLess(rel["ms"], 2000)

    def test_runner_returning_nothing_falls_back(self):
        out, rel = ob.relocate_for_commit(make_pending(["x"], 1, 0),
                                          runner=lambda job: None)
        self.assertEqual(rel["status"], "skipped")


class CommitIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.patches = [
            mock.patch.object(ob, "PENDING", root / "pending.json"),
            mock.patch.object(anchor_store, "ANCHORS_FILE", root / "anchors.json"),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in self.patches:
            p.stop()
        self.tmp.cleanup()

    def commit(self, note):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = ob.commit(note)
        return code, json.loads(out.getvalue())

    def test_commit_writes_relocated_coords(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        ob.PENDING.write_text(json.dumps(pending), encoding="utf-8")
        info, hashes = screen(100, 20, {106: "kafka-automation"})

        async def live(connection, p):
            return ob.relocate_pending(p, info, hashes, True)

        with mock.patch.object(ob, "_relocate_live", live), \
                mock.patch.object(ob.iterm2, "run_until_complete",
                                  lambda job: asyncio.run(job(None))):
            code, payload = self.commit("批注一句")
        self.assertEqual(code, 0)
        self.assertEqual(payload["relocation"]["status"], "moved")
        anchor = anchor_store.list_anchors("S")[0]
        self.assertEqual(anchor["note"], "批注一句")
        self.assertEqual(anchor["coord"]["start"]["visible_row"], 6)
        self.assertEqual(anchor["capture_relocation"]["status"], "moved")
        self.assertIn("ms", anchor["capture_relocation"])
        self.assertFalse(ob.PENDING.exists())

    def test_commit_survives_iterm_unreachable(self):
        pending = make_pending(["kafka-automation"], 110, 100)
        ob.PENDING.write_text(json.dumps(pending), encoding="utf-8")

        def refused(job):
            raise SystemExit(1)
        with mock.patch.object(ob.iterm2, "run_until_complete", refused):
            code, payload = self.commit("字一个不丢")
        self.assertEqual(code, 0)
        anchor = anchor_store.list_anchors("S")[0]
        self.assertEqual(anchor["note"], "字一个不丢")
        self.assertEqual(anchor["coord"], pending["coord"])
        self.assertEqual(anchor["capture_relocation"]["status"], "skipped")


if __name__ == "__main__":
    unittest.main()
