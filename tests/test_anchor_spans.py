import tempfile
import json
import time
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from unittest import mock

import anchor_store
import overlay_bridge

import sys as _sys
_sys.path.insert(0, str(Path(__file__).resolve().parent))
import diag_sandbox  # noqa: E402

# 诊断路径指进临时目录, 活目录跑测试也不污染用户 runtime/diag(12/09)
setUpModule = diag_sandbox.start
tearDownModule = diag_sandbox.stop


class AnchorSpanPersistenceTests(unittest.TestCase):
    def test_new_anchor_persists_selection_spans(self):
        spans = {
            "version": 1,
            "window_size": {"w": 720, "h": 420},
            "rows": [
                {
                    "visible_row": 5,
                    "x": 100,
                    "w": 144,
                    "source": "AXBoundsForRange",
                }
            ],
        }
        with tempfile.TemporaryDirectory() as tmp:
            ledger = Path(tmp) / "anchors.json"
            with mock.patch.object(anchor_store, "ANCHORS_FILE", ledger):
                anchor_store.add_anchor(
                    "session", {
                        "start": {"col": 8, "visible_row": 5},
                        "end": {"col": 24, "visible_row": 5},
                    },
                    {"start": 105, "end": 105},
                    "selected text", "note", "row snapshot", spans,
                )
                stored = anchor_store.list_anchors("session")[0]
        self.assertEqual(stored["selection_spans"], spans)

    def test_legacy_caller_remains_compatible(self):
        with tempfile.TemporaryDirectory() as tmp:
            ledger = Path(tmp) / "anchors.json"
            with mock.patch.object(anchor_store, "ANCHORS_FILE", ledger):
                anchor_store.add_anchor(
                    "session", {
                        "start": {"col": 1, "visible_row": 2},
                        "end": {"col": 3, "visible_row": 2},
                    },
                    {"start": 2, "end": 2},
                    "old", "note", "row",
                )
                stored = anchor_store.list_anchors("session")[0]
        self.assertNotIn("selection_spans", stored)

    def test_commit_forwards_pending_spans_to_ledger(self):
        spans = {
            "version": 1,
            "window_size": {"w": 720, "h": 420},
            "rows": [{"visible_row": 5, "x": 100, "w": 144}],
        }
        pending = {
            "session_id": "session",
            "coord": {
                "start": {"col": 8, "visible_row": 5},
                "end": {"col": 24, "visible_row": 5},
            },
            "raw_abs_y": {"start": 105, "end": 105},
            "quote": "selected text",
            "snapshot": "row snapshot",
            "selection_spans": spans,
            "ts": time.time(),
        }
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "pending.json"
            path.write_text(json.dumps(pending), encoding="utf-8")
            with mock.patch.object(overlay_bridge, "PENDING", path), \
                    mock.patch.object(
                        overlay_bridge.anchor_store, "add_anchor",
                        return_value="anchor01") as add:
                with redirect_stdout(StringIO()):
                    result = overlay_bridge.commit("note")
        self.assertEqual(result, 0)
        self.assertEqual(add.call_args.args[-2], spans)
        self.assertIsNone(add.call_args.args[-1])

    def test_commit_and_store_preserve_wp3_line_signatures(self):
        signatures = {
            "version": 1,
            "first_visible_at_capture": 100,
            "overflow_at_capture": 0,
            "rows": [{
                "absolute_line": 105,
                "capture_visible_row": 5,
                "text_hash": "abc123",
            }],
        }
        pending = {
            "session_id": "session",
            "coord": {
                "start": {"col": 8, "visible_row": 5},
                "end": {"col": 24, "visible_row": 5},
            },
            "raw_abs_y": {"start": 105, "end": 105},
            "quote": "selected text",
            "snapshot": "row snapshot",
            "line_signatures": signatures,
            "ts": time.time(),
        }
        with tempfile.TemporaryDirectory() as tmp:
            pending_path = Path(tmp) / "pending.json"
            ledger = Path(tmp) / "anchors.json"
            pending_path.write_text(json.dumps(pending), encoding="utf-8")
            with mock.patch.object(overlay_bridge, "PENDING", pending_path), \
                    mock.patch.object(anchor_store, "ANCHORS_FILE", ledger), \
                    mock.patch.object(
                        overlay_bridge.anchor_store, "ANCHORS_FILE", ledger):
                with redirect_stdout(StringIO()):
                    result = overlay_bridge.commit("note")
                stored = anchor_store.list_anchors("session")[0]
        self.assertEqual(result, 0)
        self.assertEqual(stored["line_signatures"], signatures)


if __name__ == "__main__":
    unittest.main()
