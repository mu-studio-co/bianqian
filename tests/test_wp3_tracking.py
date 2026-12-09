import unittest

import overlay_bridge


def anchor_at(absolute, capture_row, text, anchor_id="a1"):
    return {
        "id": anchor_id,
        "line_signatures": {
            "version": 1,
            "first_visible_at_capture": absolute - capture_row,
            "overflow_at_capture": 0,
            "rows": [{
                "absolute_line": absolute,
                "capture_visible_row": capture_row,
                "text_hash": overlay_bridge.terminal_row_hash(text),
            }],
        },
    }


class TrackingEvaluationTests(unittest.TestCase):
    def test_scroll_moves_anchor_by_viewport_delta(self):
        anchor = anchor_at(110, 10, "keep me")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 105, "overflow": 0, "rows": 20},
            {110: overlay_bridge.terminal_row_hash("keep me")},
        )
        self.assertEqual(result["status"], "visible")
        self.assertEqual(result["visible_delta"], -5)

    def test_offscreen_anchor_is_hidden_and_can_return(self):
        anchor = anchor_at(110, 10, "return me")
        hidden = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 150, "overflow": 0, "rows": 20},
            {},
        )
        returned = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {110: overlay_bridge.terminal_row_hash("return me")},
        )
        self.assertEqual(hidden["status"], "hidden")
        self.assertEqual(returned["status"], "visible")
        self.assertEqual(returned["visible_delta"], 0)

    def test_signature_mismatch_is_stale_not_deleted(self):
        anchor = anchor_at(110, 10, "original")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {110: overlay_bridge.terminal_row_hash("redrawn")},
        )
        self.assertEqual(result["status"], "stale")
        self.assertEqual(anchor["id"], "a1")

    def test_unique_nearby_signature_rescues_reflow(self):
        anchor = anchor_at(110, 10, "wrapped text")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {112: overlay_bridge.terminal_row_hash("wrapped text")},
        )
        self.assertEqual(result["status"], "visible")
        self.assertEqual(result["rescue_delta"], 2)
        self.assertEqual(result["visible_delta"], 2)

    def test_alternate_screen_search_follows_full_viewport_redraw(self):
        anchor = anchor_at(110, 10, "logical TUI row")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {104: overlay_bridge.terminal_row_hash("logical TUI row")},
            allow_viewport_search=True,
        )
        self.assertEqual(result["status"], "visible")
        self.assertEqual(result["visible_delta"], -6)
        self.assertEqual(result["rescue_delta"], -6)
        self.assertTrue(result["viewport_rescued"])

    def test_alternate_screen_missing_signature_is_hidden_not_stale(self):
        anchor = anchor_at(110, 10, "scrolled away")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {},
            allow_viewport_search=True,
        )
        self.assertEqual(result["status"], "hidden")
        self.assertEqual(result["reason"], "viewport-signature-missing")

    def test_alternate_screen_can_return_to_original_row_after_rescue(self):
        anchor = anchor_at(110, 10, "comes back")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {110: overlay_bridge.terminal_row_hash("comes back")},
            prior_rescue=-6,
            allow_viewport_search=True,
        )
        self.assertEqual(result["status"], "visible")
        self.assertEqual(result["visible_delta"], 0)
        self.assertEqual(result["rescue_delta"], 0)

    def test_alternate_screen_ambiguous_signature_fails_closed(self):
        anchor = anchor_at(110, 10, "repeated")
        signature = overlay_bridge.terminal_row_hash("repeated")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {104: signature, 116: signature},
            allow_viewport_search=True,
        )
        self.assertEqual(result["status"], "hidden")
        self.assertEqual(result["reason"], "viewport-signature-ambiguous")

    def test_native_scrollback_never_uses_full_viewport_search(self):
        anchor = anchor_at(110, 10, "native history")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 105, "overflow": 0, "rows": 20},
            {120: overlay_bridge.terminal_row_hash("native history")},
            prior_rescue=10,
            allow_viewport_search=True,
        )
        self.assertEqual(result["status"], "stale")

    def test_rescue_offset_survives_partial_visibility(self):
        anchor = {
            "id": "multi",
            "line_signatures": {
                "version": 1,
                "rows": [
                    {"absolute_line": 110, "capture_visible_row": 10,
                     "text_hash": overlay_bridge.terminal_row_hash("one")},
                    {"absolute_line": 111, "capture_visible_row": 11,
                     "text_hash": overlay_bridge.terminal_row_hash("two")},
                ],
            },
        }
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 113, "overflow": 0, "rows": 20},
            {113: overlay_bridge.terminal_row_hash("two")},
            prior_rescue=2,
        )
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["rescue_delta"], 2)
        self.assertEqual(result["visible_delta"], -11)

    def test_ambiguous_rescue_fails_closed(self):
        anchor = anchor_at(110, 10, "same")
        signature = overlay_bridge.terminal_row_hash("same")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {109: signature, 111: signature},
        )
        self.assertEqual(result["status"], "stale")

    def test_scrollback_overflow_marks_dead(self):
        anchor = anchor_at(110, 10, "trimmed")
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 130, "overflow": 120, "rows": 20},
            {},
        )
        self.assertEqual(result["status"], "dead")

    def test_partial_multiline_anchor_uses_visible_rows(self):
        first = overlay_bridge.terminal_row_hash("one")
        second = overlay_bridge.terminal_row_hash("two")
        anchor = {
            "id": "multi",
            "line_signatures": {
                "version": 1,
                "rows": [
                    {"absolute_line": 99, "capture_visible_row": 9,
                     "text_hash": first},
                    {"absolute_line": 100, "capture_visible_row": 10,
                     "text_hash": second},
                ],
            },
        }
        result = overlay_bridge.evaluate_anchor_tracking(
            anchor,
            {"first_visible": 100, "overflow": 0, "rows": 20},
            {100: second},
        )
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["visible_delta"], -10)

    def test_old_anchor_remains_legacy(self):
        self.assertEqual(
            overlay_bridge.evaluate_anchor_tracking(
                {"id": "old"},
                {"first_visible": 0, "overflow": 0, "rows": 20},
                {},
            ),
            {"status": "legacy"},
        )


class SignatureCaptureTests(unittest.TestCase):
    def test_hangul_jamo_hashes_like_precomposed_syllable(self):
        # HANGUL CHOSEONG KIYEOK + JUNGSEONG A canonically composes to GA.
        decomposed = "\u1100\u1161"
        precomposed = "\uac00"
        self.assertNotEqual(decomposed, precomposed)
        self.assertEqual(
            overlay_bridge.terminal_row_hash(decomposed),
            overlay_bridge.terminal_row_hash(precomposed),
        )

    def test_cjk_combining_form_hashes_like_precomposed_glyph(self):
        # Japanese KATAKANA KA + COMBINING DAKUTEN and the precomposed GA
        # render identically; iTerm may expose either representation.
        decomposed = "カ\u3099フェ"
        precomposed = "ガフェ"
        self.assertNotEqual(decomposed, precomposed)
        self.assertEqual(
            overlay_bridge.terminal_row_hash(decomposed),
            overlay_bridge.terminal_row_hash(precomposed),
        )

    def test_eol_column_zero_excludes_empty_tail_row(self):
        class Point:
            def __init__(self, x, y):
                self.x, self.y = x, y

        class Range:
            start = Point(3, 101)
            end = Point(0, 103)

        class Line:
            def __init__(self, value):
                self.string = value

        class Screen:
            number_of_lines = 4
            values = ["zero", "one", "two", "three"]

            def line(self, row):
                return Line(self.values[row])

        result = overlay_bridge.selection_line_signatures(
            Range(), 100, 0, Screen()
        )
        self.assertEqual(
            [row["absolute_line"] for row in result["rows"]],
            [101, 102],
        )
        self.assertEqual(
            result["rows"][0]["text_hash"],
            overlay_bridge.terminal_row_hash("one"),
        )


class TrackingPayloadTests(unittest.TestCase):
    def test_alternate_screen_hides_without_deleting(self):
        anchor = anchor_at(110, 10, "keep")
        payload = overlay_bridge._tracking_payload(
            "s", [anchor], active=True, alternate=True
        )
        self.assertEqual(payload["anchors"]["a1"]["status"], "alternate")
        self.assertEqual(anchor["id"], "a1")


if __name__ == "__main__":
    unittest.main()
