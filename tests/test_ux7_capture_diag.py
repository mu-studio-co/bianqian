"""UX#7 第二病因: 捕获原子化 + 诊断日志/导出契约。

案情: Claude Code(Ink) 原地重绘夹在"取选区"与"取屏幕"两段 RPC 之间时,
坐标是 t0 的, 签名 hash 却是 t1 同一绝对行上的别的字 → 錨自洽地指错行。
本文件用假 iTerm 复现这条夹缝(修前红, 修后绿), 并钉住诊断的预算与脱敏。
—— 2026-12-02
"""
import asyncio
import contextlib
import io
import json
import tempfile
import time
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest import mock

import capture_diag
import overlay_bridge as ob

H = ob.terminal_row_hash

# 用户现场的形状: 标题 + 空行 + 列表; 她划的是列表第 1、2 条
TITLE = "Recap of this session (secret-title-zq)"
ITEM1 = "1. first item about project-falcon-zq"
ITEM2 = "2. second item about budget-numbers-zq"
ROWS = 12
COLS = 60


class FakeLine:
    def __init__(self, text):
        self.string = text
        self.hard_eol = True

    def string_at(self, x):
        return self.string[x] if x < len(self.string) else ""


class FakeScreen:
    def __init__(self, lines):
        self._lines = [FakeLine(t) for t in lines]
        self.number_of_lines = len(lines)

    def line(self, i):
        return self._lines[i]


class World:
    """一块假 iTerm 屏: 绝对行 → 文字; first_visible 固定(原地重绘不滚屏)。"""

    def __init__(self, redraw_shift=2):
        self.first_visible = 100
        self.lines = {self.first_visible + i: f"noise row {i:02d} ~~~~"
                      for i in range(ROWS)}
        self.lines[104] = TITLE
        self.lines[105] = ""
        self.lines[106] = ITEM1
        self.lines[107] = ITEM2
        self.sel = (106, 0, 107, len(ITEM2))  # 她划的: 第 1、2 条
        self.redraw_shift = redraw_shift
        self.selection_read = False
        self.text_read = False
        self.redrawn = False
        self.in_txn = False
        self.calls = []  # (rpc, in_txn)

    def boundary(self):
        """RPC 之间的缝: 选区文字已取走、下一次读之前, Ink 原地重绘一次。"""
        if self.text_read and not self.redrawn and not self.in_txn:
            self.redrawn = True
            shifted = {}
            for absolute, text in self.lines.items():
                shifted[absolute + self.redraw_shift] = text
            self.lines = {a: shifted.get(a, "") for a in self.lines}

    def rpc(self, name):
        self.boundary()
        self.calls.append((name, self.in_txn))

    def screen(self):
        return FakeScreen([self.lines[self.first_visible + i] for i in range(ROWS)])

    def selection_text(self):
        y0, x0, y1, x1 = self.sel
        out = []
        for absolute in range(y0, y1 + 1):
            text = self.lines[absolute]
            a = x0 if absolute == y0 else 0
            b = x1 if absolute == y1 else len(text)
            out.append(text[a:b])
        return "\n".join(out)


class FakeTransaction:
    def __init__(self, world):
        self.world = world

    async def __aenter__(self):
        self.world.boundary()
        self.world.in_txn = True

    async def __aexit__(self, *exc):
        self.world.in_txn = False


def fake_session(world):
    y0, x0, y1, x1 = world.sel
    coord = NS(start=NS(x=x0, y=y0), end=NS(x=x1, y=y1))
    selection = NS(subSelections=[NS(windowedCoordRange=NS(coordRange=coord))])
    session = NS(session_id="S-test", grid_size=NS(width=COLS, height=ROWS))

    async def get_selection():
        world.rpc("selection")
        return selection

    async def get_selection_text(_sel):
        world.rpc("selection_text")
        text = world.selection_text()
        world.text_read = True
        return text

    async def get_screen_contents():
        world.rpc("screen")
        return world.screen()

    async def get_line_info():
        world.rpc("line_info")
        return NS(first_visible_line_number=world.first_visible, overflow=0)

    session.async_get_selection = get_selection
    session.async_get_selection_text = get_selection_text
    session.async_get_screen_contents = get_screen_contents
    session.async_get_line_info = get_line_info
    return session


class DiagSandbox(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.patches = [
            mock.patch.object(capture_diag, "DIAG_DIR", self.tmp / "diag"),
            mock.patch.object(capture_diag, "LOG", self.tmp / "diag" / "capture.jsonl"),
            mock.patch.object(ob, "PENDING", self.tmp / "pending.json"),
        ]
        for p in self.patches:
            p.start()

    def tearDown(self):
        for p in reversed(self.patches):
            p.stop()

    def log_text(self):
        path = self.tmp / "diag" / "capture.jsonl"
        return path.read_text(encoding="utf-8") if path.exists() else ""

    def run_probe(self, world, gesture=None):
        session = fake_session(world)
        app = NS(current_terminal_window=NS(current_tab=NS(current_session=session)))

        async def get_app(_conn):
            return app

        async def no_metrics(*_a, **_k):
            return None

        out = io.StringIO()
        with mock.patch.object(ob.iterm2, "async_get_app", get_app), \
                mock.patch.object(ob.iterm2, "Transaction", lambda _c: FakeTransaction(world)), \
                mock.patch.object(ob, "_gc_quietly", lambda _app: None), \
                mock.patch.object(ob, "runtime_metrics", no_metrics), \
                mock.patch.object(ob, "merge_state", lambda _u: None), \
                contextlib.redirect_stdout(out):
            asyncio.run(ob.probe_selection(object(), gesture))
        return json.loads(out.getvalue()), json.loads(ob.PENDING.read_text())


class CaptureRaceTest(DiagSandbox):
    def test_redraw_between_rpcs_does_not_desync_signatures(self):
        """红转绿主用例: 修前签名 hash 落在"标题+空行"上(错两行), 修后与选中的两条一致。"""
        world = World(redraw_shift=2)
        result, pending = self.run_probe(world)
        self.assertTrue(result["ok"])
        hashes = [row["text_hash"] for row in pending["line_signatures"]["rows"]]
        rows_text = [world.lines[r["absolute_line"]]
                     for r in pending["line_signatures"]["rows"]]
        # 签名必须是"选中文字所在行"的 hash: quote 与签名同源
        for text, digest in zip(rows_text, hashes):
            self.assertEqual(digest, H(text))
            self.assertIn(text[:10], pending["quote"])
        self.assertNotIn(H(TITLE), hashes, "签名指到了标题行 = 捕获即偏")

    def test_all_reads_inside_one_transaction_and_no_extra_rpc(self):
        world = World()
        self.run_probe(world)
        names = [name for name, _ in world.calls]
        self.assertEqual(sorted(names),
                         ["line_info", "screen", "selection", "selection_text"],
                         "诊断不许加 RPC")
        self.assertTrue(all(in_txn for _, in_txn in world.calls),
                        "选区/文字/屏幕/行号必须同一个 Transaction")

    def test_probe_record_has_audit_and_no_text(self):
        world = World()
        self.run_probe(world, gesture={"up_ago_ms": 420, "down_row": 6,
                                       "evil": "leak-me-zq", "flag": True})
        log = self.log_text()
        records = [json.loads(line) for line in log.splitlines()]
        self.assertEqual(len(records), 1)
        rec = records[0]
        self.assertEqual(rec["kind"], "probe")
        self.assertTrue(rec["atomic"])
        self.assertEqual(rec["audit"]["verdict"], "match")
        self.assertEqual(rec["gesture"], {"up_ago_ms": 420, "down_row": 6},
                         "拖拽证据只收数字")
        self.assertEqual(rec["raw_abs_y"], {"start": 106, "end": 107})
        for secret in ("secret-title", "project-falcon", "budget-numbers",
                       "leak-me", "noise row"):
            self.assertNotIn(secret, log)
        pending = json.loads(ob.PENDING.read_text())
        self.assertEqual(rec["diag_id"], pending["diag_id"])


class AuditTest(unittest.TestCase):
    def coord(self, y0, x0, y1, x1):
        return NS(start=NS(x=x0, y=y0), end=NS(x=x1, y=y1))

    def test_match(self):
        screen = FakeScreen(["head", ITEM1, ITEM2, "tail"])
        quote = ITEM1 + "\n" + ITEM2
        out = capture_diag.audit_selection(quote, self.coord(11, 0, 12, len(ITEM2)),
                                           10, screen, COLS)
        self.assertEqual(out["verdict"], "match")

    def test_mismatch_reports_offset_the_race_would_leave(self):
        """修前的错账形状: quote 是第 1、2 条, 签名行却是标题+空行 → offset=+2。"""
        screen = FakeScreen(["x0", TITLE, "", ITEM1, ITEM2, "x5"])
        quote = ITEM1 + "\n" + ITEM2
        out = capture_diag.audit_selection(quote, self.coord(11, 0, 12, len(ITEM2)),
                                           10, screen, COLS)
        self.assertEqual(out["verdict"], "mismatch")
        self.assertEqual(out["offsets"][0], 2)
        self.assertNotIn("x0", json.dumps(out))

    def test_blank_only_is_unknown_and_eol_rule(self):
        screen = FakeScreen(["", "", "z"])
        out = capture_diag.audit_selection("", self.coord(10, 0, 12, 0), 10, screen, COLS)
        self.assertEqual(out["verdict"], "unknown")
        self.assertEqual(len(out["rows"]), 2, "止于下一行第 0 列: 那行不算选中")

    def test_partial_first_and_last_rows(self):
        screen = FakeScreen(["abcdef", "ghijkl"])
        out = capture_diag.audit_selection("def\nghi", self.coord(0, 3, 1, 3), 0, screen, COLS)
        self.assertEqual(out["verdict"], "match")


class ExportTest(DiagSandbox):
    def test_export_resalts_hashes_but_keeps_equality(self):
        raw = H("1.")  # 短行: 字典一撞就回
        capture_diag.record("probe", diag_id="d1", session="S", row_hashes=[raw, H("")])
        capture_diag.record("commit", diag_id="d1", anchor_id="a1", session="S",
                            row_hashes=[raw], relocation={"status": "unchanged"})
        one = capture_diag.build_export()
        two = capture_diag.build_export()
        text = json.dumps(one)
        self.assertNotIn(raw, text)
        p, c = one["records"]
        self.assertEqual(p["row_hashes"][0], c["row_hashes"][0], "导出内相等关系保留")
        self.assertEqual(p["session"], c["session"])
        self.assertNotEqual(p["session"], "S", "session 也重哈希")
        self.assertNotEqual(one["records"][0]["row_hashes"],
                            two["records"][0]["row_hashes"], "每次导出换盐")
        self.assertEqual(c["relocation"], {"status": "unchanged"})

    def test_export_includes_prompt_timing_numbers_only(self):
        """UX#10: 建签时序随导出走, 只放行数字/null/短枚举。"""
        path = self.tmp / "diag" / "prompt_timing.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(
            '{"v":1,"trigger":1.5,"probe_ms":270,"focus_ms":null,"ready_ms":90,'
            '"buffered":3,"outcome":"saved","carrier":"webview",'
            '"leak":"secret text here","flag":true}\n'
            "not json\n", encoding="utf-8")
        with mock.patch.object(capture_diag, "PROMPT_TIMING", path):
            data = capture_diag.build_export()
        self.assertEqual(data["prompt_timing"], [{
            "v": 1, "trigger": 1.5, "probe_ms": 270, "focus_ms": None, "ready_ms": 90,
            "buffered": 3, "outcome": "saved", "carrier": "webview"}])

    def test_export_includes_focus_clear_numbers_only(self):
        """UX#14: 焦点清屏记录随导出走, 只放行数字/null/短枚举。—— 2026-12-03"""
        path = self.tmp / "diag" / "focus_clear.jsonl"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(
            '{"v":1,"t":1000,"path":"unfocus","front":"other","since_click_ms":null}\n'
            '{"v":1,"t":1001,"path":"refresh","front":"hammerspoon","since_click_ms":812,'
            '"app":"com.apple.Safari"}\n', encoding="utf-8")
        with mock.patch.object(capture_diag, "FOCUS_CLEAR", path):
            data = capture_diag.build_export()
        self.assertEqual(data["focus_clear"], [
            {"v": 1, "t": 1000, "path": "unfocus", "front": "other", "since_click_ms": None},
            {"v": 1, "t": 1001, "path": "refresh", "front": "hammerspoon", "since_click_ms": 812}])

    def test_export_includes_predict_stats_numbers_only(self):
        path = self.tmp / "diag" / "predict_stats.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({
            "v": 1, "wheel": 40, "moved": 0, "gain_sign": 1, "tap_running": 1,
            "blocked": {"viewport-search": 38, "zero-units": 2, "bad key!": 1, "x": "text"},
            "note": "secret", "flag": True}), encoding="utf-8")
        with mock.patch.object(capture_diag, "PREDICT_STATS", path):
            data = capture_diag.build_export()
        self.assertEqual(data["predict_stats"], {
            "v": 1, "wheel": 40, "moved": 0, "gain_sign": 1, "tap_running": 1,
            "blocked": {"viewport-search": 38, "zero-units": 2}})

    def test_export_includes_ux15_counts_numbers_only(self):
        # UX#15 (12/03): 空划拉分桶计数, 只放行 枚举→数字
        path = self.tmp / "diag" / "ux15.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({
            "v": 1, "updated": 1000,
            "counts": {"fired": 3, "not-empty-ax": 2, "Bad Key": 1, "outside-zone": "x"},
            "draft": "secret note text"}), encoding="utf-8")
        with mock.patch.object(capture_diag, "UX15", path):
            data = capture_diag.build_export()
        self.assertEqual(data["ux15"], {"v": 1, "updated": 1000,
                                        "counts": {"fired": 3, "not-empty-ax": 2}})
        self.assertNotIn("secret", json.dumps(data))

    def test_export_includes_ux5_ring_enums_only(self):
        # UX#15b (12/03): 划拉阶段环, 只 stage/detail/zone 枚举 + t
        path = self.tmp / "diag" / "ux5_ring.json"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"v": 1, "ring": [
            {"stage": "mouse-down-rejected", "detail": "modifier-present", "t": 1000.5,
             "ev": "fai-fwn-pwi-inn-np0-cd0-g001"},
            {"stage": "verify-failed", "detail": "attempts", "zone": "no-input-row", "t": 1001},
            {"stage": "confirm-armed", "detail": "window-id-mismatch event=42 x=1,2", "t": 1002,
             "quote": "secret text", "ev": "x=1,2 secret"},
            {"detail": "no-stage", "t": 1003}, "junk"]}), encoding="utf-8")
        with mock.patch.object(capture_diag, "UX5_RING", path):
            data = capture_diag.build_export()
        self.assertEqual(data["ux5_ring"], [
            {"stage": "mouse-down-rejected", "detail": "modifier-present", "t": 1000.5,
             "ev": "fai-fwn-pwi-inn-np0-cd0-g001"},
            {"stage": "verify-failed", "detail": "attempts", "zone": "no-input-row", "t": 1001},
            {"stage": "confirm-armed", "t": 1002}])
        self.assertNotIn("secret", json.dumps(data))

    def _transitions(self):
        path = self.tmp / "diag" / "anchor_transitions.json"
        return path, mock.patch.object(capture_diag, "TRANSITIONS", path)

    def test_ux17_transition_lamp_keeps_last_change_per_anchor(self):
        # UX#17 (12/11): 每锚只留最近一次迁移; 没变不写; 来回翻累计 n
        path, patch = self._transitions()
        with patch:
            self.assertTrue(capture_diag.note_transitions(
                None, {"a1": {"status": "visible", "visible_delta": 0}}, now=10))
            book = json.loads(path.read_text())["anchors"]
            self.assertEqual(book["a1"], {"from": "none", "to": "visible", "t": 10, "n": 1})
            same = {"a1": {"status": "visible", "visible_delta": 3}}
            self.assertFalse(capture_diag.note_transitions(
                {"a1": {"status": "visible"}}, same, now=11), "只有 delta 变: 不算迁移不写")
            self.assertEqual(json.loads(path.read_text())["anchors"]["a1"]["t"], 10)
            capture_diag.note_transitions(
                same, {"a1": {"status": "hidden", "reason": "viewport-signature-ambiguous"}}, now=12)
            capture_diag.note_transitions(
                {"a1": {"status": "hidden", "reason": "viewport-signature-ambiguous"}},
                {"a1": {"status": "hidden", "reason": "offscreen"}}, now=13)
            item = json.loads(path.read_text())["anchors"]["a1"]
            self.assertEqual(item, {"from": "hidden", "to": "hidden", "reason": "offscreen", "t": 13, "n": 3},
                             "reason 变也算迁移; n 累计")

    def test_ux17_transition_lamp_caps_and_scrubs(self):
        path, patch = self._transitions()
        with patch:
            prev = {}
            for i in range(25):
                cur = {f"a{i:02d}": {"status": "stale", "reason": "signature-mismatch"}}
                capture_diag.note_transitions(prev, cur, now=100 + i)
            book = json.loads(path.read_text())["anchors"]
            self.assertEqual(len(book), capture_diag.TRANSITIONS_KEEP, "最多 20 锚")
            self.assertNotIn("a00", book, "最旧的被挤掉")
            self.assertIn("a24", book)
            # 非枚举 reason / 怪 id / 非 dict 判决一律不进
            capture_diag.note_transitions({}, {"b1": {"status": "hidden", "reason": "secret text here"},
                                              "bad id!": {"status": "hidden"}, "b2": "junk"}, now=200)
            book = json.loads(path.read_text())["anchors"]
            self.assertEqual(book["b1"], {"from": "none", "to": "hidden", "t": 200, "n": 1})
            self.assertNotIn("bad id!", book)
            self.assertNotIn("b2", book)
            # 导出白名单: 手工塞进去的文字字段/坏值不出门
            raw = json.loads(path.read_text())
            raw["anchors"]["b1"]["quote"] = "secret"
            raw["anchors"]["b1"]["reason"] = "has spaces in it"
            raw["anchors"]["evil id"] = {"to": "visible"}
            path.write_text(json.dumps(raw))
            data = capture_diag.build_export()
            self.assertEqual(data["anchor_transitions"]["b1"], {"from": "none", "to": "hidden", "t": 200, "n": 1})
            self.assertNotIn("evil id", data["anchor_transitions"])
            self.assertNotIn("secret", json.dumps(data))
            self.assertLessEqual(len(data["anchor_transitions"]), capture_diag.TRANSITIONS_KEEP)

    def test_ux17_export_rejects_odd_anchor_ids(self):
        path, patch = self._transitions()
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps({"v": 1, "anchors": {
            "evil id": {"to": "visible", "t": 1, "n": 1}, "ok1": {"to": "hidden", "t": 2, "n": 1}}}))
        with patch:
            self.assertEqual(capture_diag.read_anchor_transitions(), {"ok1": {"to": "hidden", "t": 2, "n": 1}})

    def test_ux17_transition_lamp_never_raises(self):
        path, patch = self._transitions()
        with patch, mock.patch.object(capture_diag.os, "replace", side_effect=OSError("disk")):
            self.assertFalse(capture_diag.note_transitions({}, {"a1": {"status": "visible"}}, now=1))

    def test_ux17_bridge_publish_feeds_lamp_only_on_change(self):
        path, patch = self._transitions()
        state = self.tmp / "state.json"
        def payload(status, reason=None):
            entry = {"status": status, **({"reason": reason} if reason else {})}
            return {**ob._tracking_payload("S", [], active=True, line_info={
                "first_visible": 1, "overflow": 0, "rows": 2, "cols": 3}), "anchors": {"a1": entry}}
        with patch, mock.patch.object(ob, "STATE", state):
            self.assertTrue(ob._publish_tracking_if_changed(payload("visible"), 1.0))
            self.assertTrue(ob._publish_tracking_if_changed(
                payload("hidden", "viewport-signature-ambiguous"), 2.0))
            item = json.loads(path.read_text())["anchors"]["a1"]
            self.assertEqual((item["from"], item["to"], item["reason"], item["n"]),
                             ("visible", "hidden", "viewport-signature-ambiguous", 2))
            before = path.stat().st_mtime_ns
            self.assertFalse(ob._publish_tracking_if_changed(
                payload("hidden", "viewport-signature-ambiguous"), 3.0))
            self.assertEqual(path.stat().st_mtime_ns, before, "判决没变: 小灯不写")

    def test_export_file_and_cli(self):
        capture_diag.record("probe", diag_id="d1", row_hashes=[])
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = ob.diag_export(out_dir=str(self.tmp / "desk"))
        result = json.loads(out.getvalue())
        self.assertEqual(code, 0)
        self.assertTrue(result["ok"])
        self.assertEqual(result["records"], 1)
        data = json.loads(Path(result["path"]).read_text())
        self.assertEqual(data["records"][0]["diag_id"], "d1")
        self.assertTrue(Path(result["path"]).name.startswith("annotate-diagnostics-"))

    def test_ring_trim_and_never_raises(self):
        with mock.patch.object(capture_diag, "KEEP", 5):
            for i in range(40):
                capture_diag.record("probe", diag_id=f"d{i}", pad="x" * 3000)
        lines = self.log_text().splitlines()
        self.assertLessEqual(len(lines), 10)
        self.assertEqual(json.loads(lines[-1])["diag_id"], "d39")
        # 写不进去也不能炸主流程
        blocker = self.tmp / "file"
        blocker.write_text("x")
        with mock.patch.object(capture_diag, "DIAG_DIR", blocker), \
                mock.patch.object(capture_diag, "LOG", blocker / "capture.jsonl"):
            capture_diag.record("probe", diag_id="nope")
        capture_diag.record("bogus-kind", text="should not land")
        self.assertNotIn("bogus", self.log_text())


class CommitAndVerdictTest(DiagSandbox):
    def test_commit_record_links_diag_id_and_relocation(self):
        pending = {"diag_id": "dz", "session_id": "S", "coord": {},
                   "raw_abs_y": {"start": 1, "end": 1}, "quote": "secret-quote-zq",
                   "snapshot": "secret-snap-zq", "ts": time.time() - 2,
                   "line_signatures": {"rows": [{"text_hash": "abc"}]}}
        ob.PENDING.write_text(json.dumps(pending))
        relocation = {"status": "moved", "delta": -2, "rescue_delta": 0, "ms": 31}
        with mock.patch.object(ob, "relocate_for_commit", lambda p: (p, relocation)), \
                mock.patch.object(ob.anchor_store, "add_anchor", lambda *a, **k: "A1"), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(ob.commit("secret-note-zq"), 0)
        log = self.log_text()
        rec = json.loads(log.splitlines()[-1])
        self.assertEqual((rec["kind"], rec["diag_id"], rec["anchor_id"]), ("commit", "dz", "A1"))
        self.assertEqual(rec["relocation"]["delta"], -2)
        self.assertGreaterEqual(rec["pending_age_ms"], 1500)
        for secret in ("secret-quote", "secret-snap", "secret-note"):
            self.assertNotIn(secret, log)

    def test_commit_cli_geometry_evidence_and_dash_note(self):
        """--geom 落进 commit 记录(只收数字/短枚举); 常数路命中记 warn; "--" 后批注可以 "-" 开头。"""
        pending = {"diag_id": "dg", "session_id": "S", "coord": {}, "quote": "q", "raw_abs_y": {},
                   "snapshot": "s", "ts": time.time(), "line_signatures": {"rows": []}}
        ob.PENDING.write_text(json.dumps(pending))
        geom = {"vsource": "default", "top": 2, "cell_h": 22.6, "ax_capture": "no-ax-bounds",
                "metrics_reject": "window-size", "evil": "Some Secret Text", "flag": True}
        seen = {}

        def fake_add(*args, **_kw):
            seen["note"] = args[4]
            return "A9"

        argv = ["overlay_bridge.py", "commit", "--geom", json.dumps(geom), "--", "- leading dash"]
        with mock.patch.object(ob.sys, "argv", argv), \
                mock.patch.object(ob, "relocate_for_commit", lambda p: (p, {"status": "unchanged"})), \
                mock.patch.object(ob.anchor_store, "add_anchor", fake_add), \
                contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(ob.main(), 0)
        self.assertEqual(seen["note"], "- leading dash")
        rec = json.loads(self.log_text().splitlines()[-1])
        self.assertEqual(rec["geometry"], {"vsource": "default", "top": 2, "cell_h": 22.6,
                                           "ax_capture": "no-ax-bounds",
                                           "metrics_reject": "window-size"})
        self.assertEqual(rec["warn"], "default-geometry")
        self.assertNotIn("Secret", self.log_text())

    def test_first_verdict_once_per_new_anchor(self):
        seen = set()
        now = time.time()
        anchors = [{"id": "new", "ts": now - 1, "quote": "secret-q-zq"},
                   {"id": "old", "ts": now - 3600}]
        payload = {"session_id": "S", "first_visible": 100, "viewport_search": False,
                   "anchors": {"new": {"status": "visible", "visible_delta": 0,
                                       "rescue_delta": 0}}}
        ob._diag_first_verdicts(seen, anchors, payload)
        ob._diag_first_verdicts(seen, anchors, payload)
        records = [json.loads(x) for x in self.log_text().splitlines()]
        self.assertEqual([r["anchor_id"] for r in records], ["new"], "只记新錨, 只记一次")
        self.assertEqual(records[0]["status"], "visible")
        self.assertNotIn("secret-q", self.log_text())


if __name__ == "__main__":
    unittest.main()
