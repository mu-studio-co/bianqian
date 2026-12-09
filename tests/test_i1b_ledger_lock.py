"""I1b: 账本读改写跨进程互斥。—— 2026-11-30"""
import json
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import anchor_store
import orphan_gc

ROOT = Path(__file__).resolve().parent.parent
WORKER = """
import sys, pathlib
sys.path.insert(0, {root!r})
import anchor_store
anchor_store.ANCHORS_FILE = pathlib.Path({ledger!r})
for i in range({n}):
    anchor_store.add_anchor({sid!r}, {{}}, {{}}, "q", f"note-{{i}}", "row")
"""


class LedgerLockTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.ledger = self.tmp / "anchors.json"
        self.patch = mock.patch.object(anchor_store, "ANCHORS_FILE", self.ledger)
        self.patch.start()

    def tearDown(self):
        self.patch.stop()

    def test_concurrent_writers_lose_nothing(self):
        n, workers = 40, 4
        procs = [subprocess.Popen([sys.executable, "-c", WORKER.format(
            root=str(ROOT), ledger=str(self.ledger), n=n, sid=f"s{w}")])
            for w in range(workers)]
        for p in procs:
            self.assertEqual(p.wait(timeout=60), 0)
        data = json.loads(self.ledger.read_text())
        self.assertEqual(sum(len(v) for v in data.values()), n * workers)

    def test_lock_is_reentrant_in_process(self):
        with anchor_store.ledger_lock():
            anchor_store.add_anchor("s", {}, {}, "q", "n", "r")
            self.assertEqual(anchor_store.remove_sessions({"s": set()}), [])

    def test_busy_lock_times_out_and_leaves_ledger_alone(self):
        anchor_store._save({"s": [{"id": "keep"}]})
        holder = subprocess.Popen([sys.executable, "-c", (
            "import sys,time,pathlib; sys.path.insert(0,%r); import anchor_store;"
            "anchor_store.ANCHORS_FILE=pathlib.Path(%r)\n"
            "with anchor_store.ledger_lock():\n"
            "    print('held', flush=True); time.sleep(3)"
        ) % (str(ROOT), str(self.ledger))], stdout=subprocess.PIPE, text=True)
        self.assertEqual(holder.stdout.readline().strip(), "held")
        with mock.patch.object(anchor_store, "LOCK_TIMEOUT", 0.2):
            with self.assertRaises(TimeoutError):
                anchor_store.add_anchor("s", {}, {}, "q", "lost?", "r")
        holder.wait(timeout=10)
        self.assertEqual(json.loads(self.ledger.read_text()), {"s": [{"id": "keep"}]})

    def test_gc_holds_lock_across_whole_run(self):
        seen = []
        real = anchor_store.ledger_lock

        def spy():
            seen.append(getattr(anchor_store._lock_state, "depth", 0))
            return real()

        with mock.patch.object(orphan_gc, "MARKS_FILE", self.tmp / "m.json"), \
                mock.patch.object(anchor_store, "ledger_lock", spy):
            anchor_store._save({"e": []})
            orphan_gc.run_gc({"x"}, enumeration_ok=True, now=time.time())
        self.assertEqual(seen[0], 0)  # 外层获取
        self.assertTrue(all(d >= 1 for d in seen[1:]))  # 内层皆为重入


if __name__ == "__main__":
    unittest.main()
