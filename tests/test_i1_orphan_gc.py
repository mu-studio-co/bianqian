"""I1 残锚清理: plan_gc 纯函数矩阵 + run_gc 写序/幂等/fail-closed。
—— 2026-11-30
"""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import anchor_store
import orphan_gc

DAY = 24 * 3600
NOTE = [{"id": "a1", "quote": "用户的字", "note": "一个不删", "ts": 1.0}]


class PlanGcTests(unittest.TestCase):
    def plan(self, ledger, live, marks, now, ok=True):
        return orphan_gc.plan_gc(ledger, set(live), marks, now, enumeration_ok=ok)

    def test_live_session_untouched(self):
        p = self.plan({"s": NOTE}, {"s"}, {}, 100)
        self.assertEqual((p["archive"], p["prune_empty"], p["marks"]), ([], [], {}))

    def test_first_miss_only_marks(self):
        p = self.plan({"s": NOTE}, set(), {}, 100)
        self.assertEqual(p["archive"], [])
        self.assertEqual(p["marks"], {"s": {"missing_since": 100, "misses": 1}})

    def test_revival_clears_mark(self):
        p = self.plan({"s": NOTE}, {"s"}, {"s": {"missing_since": 0, "misses": 5}}, 2 * DAY)
        self.assertEqual((p["archive"], p["marks"]), ([], {}))

    def test_under_age_keeps_waiting(self):
        p = self.plan({"s": NOTE}, set(), {"s": {"missing_since": 0, "misses": 9}}, DAY - 1)
        self.assertEqual(p["archive"], [])
        self.assertEqual(p["marks"]["s"]["misses"], 10)

    def test_aged_but_too_few_misses_waits(self):
        p = orphan_gc.plan_gc({"s": NOTE}, set(), {"s": {"missing_since": 0, "misses": 0}},
                              2 * DAY, min_misses=2)
        self.assertEqual(p["archive"], [])

    def test_aged_and_two_misses_archives_and_drops_mark(self):
        p = self.plan({"s": NOTE}, set(), {"s": {"missing_since": 0, "misses": 1}}, DAY)
        self.assertEqual(p["archive"], ["s"])
        self.assertNotIn("s", p["marks"])

    def test_empty_key_pruned_when_absent(self):
        p = self.plan({"s": []}, set(), {}, 100)
        self.assertEqual(p["prune_empty"], ["s"])

    def test_empty_key_of_live_session_kept(self):
        p = self.plan({"s": []}, {"s"}, {}, 100)
        self.assertEqual(p["prune_empty"], [])

    def test_enumeration_failure_is_noop(self):
        marks = {"s": {"missing_since": 0, "misses": 1}}
        p = self.plan({"s": NOTE, "e": []}, set(), marks, 9 * DAY, ok=False)
        self.assertEqual((p["archive"], p["prune_empty"], p["marks"]), ([], [], marks))

    def test_clock_rollback_restarts_timer(self):
        p = self.plan({"s": NOTE}, set(), {"s": {"missing_since": 5 * DAY, "misses": 3}}, DAY)
        self.assertEqual(p["archive"], [])
        self.assertEqual(p["marks"]["s"]["missing_since"], DAY)

    def test_mark_for_sid_gone_from_ledger_is_dropped(self):
        p = self.plan({}, set(), {"ghost": {"missing_since": 0, "misses": 1}}, 100)
        self.assertEqual(p["marks"], {})


class RunGcTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.patches = [
            mock.patch.object(anchor_store, "ANCHORS_FILE", self.tmp / "anchors.json"),
            mock.patch.object(orphan_gc, "MARKS_FILE", self.tmp / "gc_marks.json"),
            mock.patch.object(orphan_gc, "ORPHANS_FILE", self.tmp / "orphans.json"),
        ]
        for p in self.patches:
            p.start()
        # archive_sessions 的默认参数在定义时绑定, 测试里显式走 ORPHANS_FILE
        self._orig_archive = orphan_gc.archive_sessions
        orphan_gc.archive_sessions = lambda *a, **k: self._orig_archive(
            *a, path=orphan_gc.ORPHANS_FILE, **k)
        anchor_store._save({"dead": list(NOTE), "live": [{"id": "b1"}], "empty": []})

    def tearDown(self):
        orphan_gc.archive_sessions = self._orig_archive
        for p in self.patches:
            p.stop()

    def ledger(self):
        return json.loads((self.tmp / "anchors.json").read_text())

    def orphans(self):
        return json.loads((self.tmp / "orphans.json").read_text())

    def test_two_phase_end_to_end(self):
        s1 = orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0)
        self.assertEqual(s1["pruned"], ["empty"])
        self.assertIn("dead", self.ledger())
        self.assertFalse((self.tmp / "orphans.json").exists())
        s2 = orphan_gc.run_gc({"live"}, enumeration_ok=True, now=DAY)
        self.assertEqual((s2["archived"], s2["archived_sessions"]), (1, ["dead"]))
        self.assertEqual(set(self.ledger()), {"live"})
        rec = self.orphans()[0]
        self.assertEqual(rec["anchor"], NOTE[0])  # 一字不改
        self.assertEqual((rec["session_id"], rec["missing_since"]), ("dead", 0))
        self.assertEqual(json.loads((self.tmp / "gc_marks.json").read_text()), {})

    def test_archive_failure_keeps_ledger(self):
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0)
        with mock.patch.object(orphan_gc, "_atomic_write", side_effect=OSError("disk")):
            with self.assertRaises(OSError):
                orphan_gc.run_gc({"live"}, enumeration_ok=True, now=DAY)
        self.assertEqual(self.ledger()["dead"], NOTE)

    def test_rerun_after_partial_failure_does_not_duplicate(self):
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0)
        with mock.patch.object(anchor_store, "remove_sessions", side_effect=OSError("x")):
            with self.assertRaises(OSError):
                orphan_gc.run_gc({"live"}, enumeration_ok=True, now=DAY)
        self.assertEqual(len(self.orphans()), 1)
        self.assertIn("dead", self.ledger())  # 归档了但账本没清
        anchor_store._save({**self.ledger()})
        # marks 也没写成, 下一轮会重新记标; 两轮后再归档, 去重不翻倍
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=2 * DAY)
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=3 * DAY)
        self.assertEqual(len(self.orphans()), 1)
        self.assertNotIn("dead", self.ledger())

    def test_new_anchor_in_race_window_is_not_lost(self):
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0)
        real_remove = anchor_store.remove_sessions

        def sneak_in_then_remove(expected):
            data = anchor_store._load()
            data["dead"].append({"id": "late", "note": "缝里写进来的"})
            anchor_store._save(data)
            return real_remove(expected)

        with mock.patch.object(anchor_store, "remove_sessions", sneak_in_then_remove):
            orphan_gc.run_gc({"live"}, enumeration_ok=True, now=DAY)
        self.assertEqual([a["id"] for a in self.ledger()["dead"]], ["a1", "late"])

    def test_corrupt_marks_restart_timer_without_touching_ledger(self):
        (self.tmp / "gc_marks.json").write_text("{not json")
        s = orphan_gc.run_gc({"live"}, enumeration_ok=True, now=9 * DAY)
        self.assertEqual(s["archived"], 0)
        self.assertEqual(self.ledger()["dead"], NOTE)
        self.assertEqual(json.loads((self.tmp / "gc_marks.json").read_text())["dead"]["missing_since"], 9 * DAY)

    def test_corrupt_orphans_file_keeps_ledger(self):
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0)
        (self.tmp / "orphans.json").write_text("{broken")
        with self.assertRaises(ValueError):
            orphan_gc.run_gc({"live"}, enumeration_ok=True, now=DAY)
        self.assertEqual(self.ledger()["dead"], NOTE)
        self.assertEqual((self.tmp / "orphans.json").read_text(), "{broken")

    def test_enumeration_failure_writes_nothing(self):
        before = self.ledger()
        orphan_gc.run_gc(set(), enumeration_ok=False, now=9 * DAY)
        self.assertEqual(self.ledger(), before)
        self.assertFalse((self.tmp / "gc_marks.json").exists())

    def test_dry_run_writes_nothing(self):
        orphan_gc.run_gc({"live"}, enumeration_ok=True, now=0, dry_run=True)
        self.assertIn("empty", self.ledger())
        self.assertFalse((self.tmp / "gc_marks.json").exists())


class LiveIdsTests(unittest.TestCase):
    def test_zero_sessions_is_untrusted(self):
        app = mock.Mock(terminal_windows=[])
        self.assertEqual(orphan_gc.live_ids_from_app(app, ["s"]), (set(), False))

    def test_lookup_uses_get_session_by_id(self):
        tab = mock.Mock(all_sessions=[object()])
        app = mock.Mock(terminal_windows=[mock.Mock(tabs=[tab])])
        app.get_session_by_id.side_effect = lambda sid: object() if sid == "buried" else None
        self.assertEqual(orphan_gc.live_ids_from_app(app, ["buried", "gone"]), ({"buried"}, True))


if __name__ == "__main__":
    unittest.main()
