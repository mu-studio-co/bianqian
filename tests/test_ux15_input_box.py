"""UX#15: tracker 定位 CC 输入框(只回报框线行号, 不回报文本)。
—— 2026-12-03
"""
import asyncio
import json
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import overlay_bridge as ob  # noqa: E402

RULE = "─" * 60
BOXTOP = "╭" + "─" * 58 + "╮"
BOXBOT = "╰" + "─" * 58 + "╯"


def screen(tail, rows=30):
    return ["some output line"] * (rows - len(tail)) + tail


class InputBox(unittest.TestCase):
    def test_rule_style_chevron(self):
        lines = screen([RULE, "› ", RULE, "  ? for shortcuts"])
        self.assertEqual(ob.find_input_box(lines), (26, 28))

    def test_box_style_gt_with_text(self):
        lines = screen([BOXTOP, "│ > fix the bug                                            │", BOXBOT, ""])
        self.assertEqual(ob.find_input_box(lines), (26, 28))

    def test_multiline_input(self):
        lines = screen([RULE, "> first line", "  second line", "  third", RULE, "  status"])
        self.assertEqual(ob.find_input_box(lines), (24, 28))

    def test_plain_shell_none(self):
        lines = screen(["$ ls", "a b c", "$ "])
        self.assertIsNone(ob.find_input_box(lines))

    def test_quoted_gt_without_rules_none(self):
        lines = screen(["> quoted email line", "> more", "$ "])
        self.assertIsNone(ob.find_input_box(lines))

    def test_box_above_scan_window_none(self):
        lines = screen([RULE, "› ", RULE] + ["output"] * 14)
        self.assertIsNone(ob.find_input_box(lines), "只扫底部 12 行")

    def test_missing_bottom_rule_none(self):
        lines = screen([RULE, "› typing"])
        self.assertIsNone(ob.find_input_box(lines))

    def test_missing_top_rule_none(self):
        # 变异 P1 首轮漏网后补: 引文 "> x" 下面恰好跟一条横线, 不许认成输入框
        lines = screen(["output", "> quoted reply", RULE, "  status"])
        self.assertIsNone(ob.find_input_box(lines))

    def test_prompt_needs_space_after_marker(self):
        # 变异 P5 首轮漏网后补: `>>>` / `->` 一类不是 CC 提示符
        lines = screen([RULE, ">>> import os", RULE])
        self.assertIsNone(ob.find_input_box(lines))
        lines = screen([RULE, "›x", RULE])
        self.assertIsNone(ob.find_input_box(lines))

    def test_short_dashes_not_a_rule(self):
        lines = screen(["---", "> x", "---"])
        self.assertIsNone(ob.find_input_box(lines))

    def test_lowest_box_wins(self):
        lines = screen([RULE, "› old", RULE, "out", RULE, "› ", RULE])
        self.assertEqual(ob.find_input_box(lines), (27, 29))

    # —— UX#15b: 真屏实测形状(本机三个活 CC 会话, 打码取样)—— 2026-12-03 ——
    def test_real_cc_chevron_nbsp(self):
        lines = screen([RULE, "\u276f\u00a0", RULE, "\x00\x00status | 12%", "\x00\x00\u23f5\u23f5 mode"])
        self.assertEqual(ob.find_input_box(lines), (25, 27))
        self.assertTrue(ob.input_box_empty(lines, 25, 27))

    def test_real_cc_labelled_top_rule(self):
        labelled = "─" * 74 + " name "
        lines = screen([labelled, "\u276f\u00a0", RULE, "  status"])
        self.assertTrue(ob._is_rule(labelled), "上框线右端嵌会话标签照样是横线")
        self.assertEqual(ob.find_input_box(lines), (26, 28))

    def test_text_starting_with_rule_is_not_rule(self):
        self.assertFalse(ob._is_rule("─" * 8 + " a long sentence of real output text here"),
                         "横线不占六成又无收口不算框线")

    # —— UX#15c: 长会话标题(协作者真机取样 12/07)——标题长度不进判定 ——
    def test_long_session_title_top_rule(self):
        # 真屏形状: 横线 + " <title> " + 单横线收口; 长标题横线占比仅 ~40%
        labelled = "─" * 34 + " detect duplicates in input for simulation pipelines ─"
        rules = sum(ch in ob._RULE_CHARS for ch in labelled)
        self.assertLess(rules, 0.6 * len(labelled), "用例须构成占比阈值下的长标题")
        self.assertTrue(ob._is_rule(labelled), "标题是自由文本, 不得进占比判定")
        lines = screen([labelled, "❯ ", RULE, "  status"])
        self.assertEqual(ob.find_input_box(lines), (26, 28))

    def test_long_title_nul_padded(self):
        labelled = "\x00" + "─" * 20 + " a very long renamed session title here ─" + "\x00\x00"
        self.assertTrue(ob._is_rule(labelled))

    def test_long_title_without_closing_dash_not_rule(self):
        # 无收口横线 → 回到占比判定; 长标题占比不足即拒——收口横线是结构判定的硬门
        self.assertFalse(ob._is_rule(
            "─" * 20 + " a very long renamed session title with no closing dash"))

    def test_short_leading_run_with_closing_dash_not_rule(self):
        # 收口横线不豁免"开头 8 横线"硬门
        self.assertFalse(ob._is_rule("──── short run then text ─"))

    def test_nul_padded_rule(self):
        self.assertTrue(ob._is_rule("\x00\x00" + "─" * 40 + "\x00"))

    def test_input_empty_with_draft(self):
        lines = screen([RULE, "\u276f fix the overlay", RULE])
        self.assertEqual(ob.find_input_box(lines), (27, 29))
        self.assertFalse(ob.input_box_empty(lines, 27, 29))

    def test_input_empty_continuation_has_text(self):
        lines = screen([RULE, "\u276f\u00a0", "  second line", RULE])
        self.assertFalse(ob.input_box_empty(lines, 26, 29), "续行有字不算空")
        lines = screen([RULE, "\u276f\u00a0", "\x00\x00", RULE])
        self.assertTrue(ob.input_box_empty(lines, 26, 29))

    def test_input_empty_box_style(self):
        lines = screen([BOXTOP, "│ > " + " " * 54 + "│", BOXBOT])
        self.assertEqual(ob.find_input_box(lines), (27, 29))
        self.assertTrue(ob.input_box_empty(lines, 27, 29), "右框 │ 不算字")

    def test_payload_numbers_only(self):
        info = {"first_visible": 0, "overflow": 0, "rows": 30, "cols": 80,
                "input_top": 26, "input_bottom": 28}
        p = ob._tracking_payload("S", [], active=True, line_info=info)
        self.assertEqual((p["input_top"], p["input_bottom"]), (26, 28))
        self.assertIsNone(p["input_empty"])
        p2 = ob._tracking_payload("S", [], active=True, line_info=dict(info, input_empty=True))
        self.assertIs(p2["input_empty"], True)
        idle = ob._tracking_payload("S", [], active=False)
        self.assertIsNone(idle["input_top"])
        self.assertIsNone(idle["input_bottom"])
        self.assertNotIn("›", json.dumps(p, ensure_ascii=False))

    def test_poll_viewport_reports_box(self):
        rows = screen([RULE, "› secret draft text", RULE, "  ? for shortcuts"], rows=40)
        line = NS(first_visible_line_number=5, overflow=0,
                  scrollback_buffer_height=0, mutable_area_height=40)

        async def get_line_info():
            return line

        async def get_contents(first, n):
            return [NS(string=s) for s in rows]

        session = NS(grid_size=NS(width=80, height=40),
                     async_get_line_info=get_line_info, async_get_contents=get_contents)

        class Txn:
            async def __aenter__(self): pass
            async def __aexit__(self, *a): pass

        with mock.patch.object(ob.iterm2, "Transaction", lambda _c: Txn()):
            info, _ = asyncio.run(ob._poll_viewport(object(), session))
        self.assertEqual((info["input_top"], info["input_bottom"]), (36, 38))
        self.assertIs(info["input_empty"], False, "框里有字")
        self.assertNotIn("secret", json.dumps(info), "不回报任何文本")


if __name__ == "__main__":
    unittest.main()
