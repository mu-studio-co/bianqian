"""UX#9 自适应轮询契约: 快慢档状态机 / 滚轮先导 / 写盘不因采样时刻抖动 / 顶底余量。
—— 2026-12-02
"""
import asyncio
import json
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace as NS
from unittest import mock

import overlay_bridge as ob


class CadenceTest(unittest.TestCase):
    def test_idle_cadence_unchanged(self):
        c = ob.AdaptiveCadence()
        self.assertEqual(c.observe(0.0, False, None), ob.TRACK_INTERVAL)
        self.assertEqual(ob.TRACK_INTERVAL, 0.16, "闲时与改前持平")
        for t in range(1, 50):
            self.assertEqual(c.observe(t * 0.16, False, None), ob.TRACK_INTERVAL)

    def test_change_enters_fast_then_decays_after_hold(self):
        c = ob.AdaptiveCadence()
        self.assertEqual(c.observe(10.0, True, None), ob.TRACK_FAST_INTERVAL)
        self.assertEqual(c.observe(11.4, False, None), ob.TRACK_FAST_INTERVAL)
        self.assertEqual(c.observe(11.6, False, None), ob.TRACK_INTERVAL)
        self.assertLessEqual(ob.TRACK_FAST_HOLD, 2.0, "快档持续 ≤2s(军令状)")
        self.assertGreaterEqual(1 / ob.TRACK_FAST_INTERVAL, 8, "快档 ≥8Hz(10Hz 实测超 CPU 预算)")
        self.assertGreater(ob.TRACK_INTERVAL / ob.TRACK_FAST_INTERVAL, 1.2)

    def test_scroll_hint_leads_but_stale_hint_at_start_does_not(self):
        c = ob.AdaptiveCadence()
        self.assertEqual(c.observe(0.0, False, 111), ob.TRACK_INTERVAL,
                         "启动时已有的旧 hint 不算滚动")
        self.assertEqual(c.observe(0.2, False, 111), ob.TRACK_INTERVAL)
        self.assertEqual(c.observe(0.4, False, 222), ob.TRACK_FAST_INTERVAL,
                         "新 hint: 画面还没变就先提频")
        self.assertEqual(c.observe(2.0, False, 222), ob.TRACK_INTERVAL)

    def test_hint_mtime_missing_file(self):
        with mock.patch.object(ob, "SCROLL_HINT", Path(tempfile.mkdtemp()) / "nope"):
            self.assertIsNone(ob._scroll_hint_mtime())

    def test_only_on_screen_anchors_justify_fast_mode(self):
        self.assertTrue(ob._any_anchor_on_screen(
            {"anchors": {"a": {"status": "partial"}}}))
        self.assertFalse(ob._any_anchor_on_screen(
            {"anchors": {"a": {"status": "hidden"}, "b": {"status": "stale"}}}))


class PayloadTest(unittest.TestCase):
    def test_room_capped_to_one_screen(self):
        payload = ob._tracking_payload(
            "S", [], active=True, line_info={"first_visible": 500, "overflow": 0,
                                            "rows": 40, "cols": 80,
                                            "room_up": 500, "room_down": 3})
        self.assertEqual((payload["room_up"], payload["room_down"]), (40, 3))
        idle = ob._tracking_payload("S", [], active=False)
        self.assertIsNone(idle["room_up"])

    def test_sampled_at_rides_along_but_never_forces_a_write(self):
        tmp = Path(tempfile.mkdtemp()) / "state.json"
        payload = ob._tracking_payload("S", [], active=True, line_info={
            "first_visible": 1, "overflow": 0, "rows": 2, "cols": 3})
        with mock.patch.object(ob, "STATE", tmp):
            self.assertTrue(ob._publish_tracking_if_changed(payload, 100.0))
            written = json.loads(tmp.read_text())["scroll_tracking"]
            self.assertEqual(written["sampled_at"], 100.0)
            self.assertFalse(ob._publish_tracking_if_changed(dict(payload), 101.0),
                             "只有采样时刻不同: 不写盘")
            changed = dict(payload, first_visible=2)
            self.assertTrue(ob._publish_tracking_if_changed(changed, 102.0))

    def test_poll_viewport_room_from_line_info(self):
        line = NS(first_visible_line_number=150, overflow=10,
                  scrollback_buffer_height=200, mutable_area_height=40)
        contents = [NS(string=f"row {i}") for i in range(40)]

        async def get_line_info():
            return line

        async def get_contents(first, rows):
            self.assertEqual((first, rows), (150, 40))
            return contents

        session = NS(grid_size=NS(width=80, height=40),
                     async_get_line_info=get_line_info,
                     async_get_contents=get_contents)

        class Txn:
            async def __aenter__(self): pass
            async def __aexit__(self, *a): pass

        with mock.patch.object(ob.iterm2, "Transaction", lambda _c: Txn()):
            info, hashes = asyncio.run(ob._poll_viewport(object(), session))
        self.assertEqual(info["room_up"], 140)       # 150 - overflow 10
        self.assertEqual(info["room_down"], 60)      # 10 + 200 - 150
        self.assertEqual(len(hashes), 40)
        self.assertIn(150, hashes)


if __name__ == "__main__":
    unittest.main()
