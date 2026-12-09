import unittest

import overlay_bridge


class QuoteNormalizationTests(unittest.TestCase):
    def test_unicode_spaces_become_ascii_and_runs_collapse(self):
        raw = "  Also\u00a0add\u2009one\u202f sentence\tplease.  "
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, "Also add one sentence please.")
        self.assertTrue(any(item["from"] == "U+00A0" for item in changes))
        self.assertTrue(any(item["from"] == "U+2009" for item in changes))
        self.assertTrue(any(item["from"] == "U+202F" for item in changes))

    def test_zero_width_boundary_and_presentation_marks(self):
        raw = "main\u200brun soft\u00adhyphen word\u2060join bom\ufeffend"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, "main run softhyphen wordjoin bomend")
        self.assertEqual(len(changes), 4)

    def test_real_letters_and_script_joiners_are_preserved(self):
        raw = "smør og brød 👩\u200d💻 नम\u200dस्ते"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, raw)
        self.assertEqual(changes, [])

    def test_oslash_is_never_guessed_to_be_whitespace(self):
        raw = "Alsoøaddøoneøsentence smørbrød"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, raw)
        self.assertEqual(changes, [])

    def test_nul_and_other_c0_c1_controls_are_dropped(self):
        raw = "line\n\x00◻\x01text\x7f\x85done"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, "line ◻text done")
        dropped = {item["from"] for item in changes
                   if item["action"] == "drop-control"}
        self.assertEqual(dropped, {"U+0001", "U+007F"})

    def test_nul_between_words_becomes_one_space(self):
        raw = "owns\x00\x00BIS parent\x00box"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        self.assertEqual(text, "owns BIS parent box")
        nul_changes = [item for item in changes if item["from"] == "U+0000"]
        self.assertEqual(len(nul_changes), 3)
        self.assertTrue(all(item["action"] == "space" for item in nul_changes))

    def test_format_notes_repairs_nul_in_old_anchor(self):
        result = overlay_bridge.format_notes([
            {"quote": "before\x00◻\x00after", "note": "clarify"},
        ])
        self.assertEqual(result, '1. "before ◻ after" - clarify')

    def test_format_notes_repairs_old_anchors_defensively(self):
        result = overlay_bridge.format_notes([
            {"quote": "A\u00a0main\u2009run", "note": "clarify"},
        ])
        self.assertEqual(result, '1. "A main run" - clarify')

    def test_diagnostic_exposes_unrecognized_non_ascii_codepoints(self):
        raw = "Alsoøadd"
        text, changes = overlay_bridge.normalize_quote_text(raw)
        diagnostic = overlay_bridge.quote_codepoint_diagnostic(raw, text, changes)
        self.assertEqual(text, raw)
        self.assertIn("U+00F8", diagnostic["raw_codepoints"])
        self.assertEqual(diagnostic["unusual_codepoints"][0]["code"], "U+00F8")
        self.assertEqual(diagnostic["replacement_count"], 0)


if __name__ == "__main__":
    unittest.main()
