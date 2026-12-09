"""把 UX#6 IME 红线 JS 契约挂进 py 主套件(本机无 node 则 skip)。—— 2026-11-30"""
import shutil
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


@unittest.skipUnless(shutil.which("node"), "node not installed")
class PromptKeysNodeTest(unittest.TestCase):
    def test_ime_contract(self):
        result = subprocess.run(["node", str(HERE / "test_ux6_prompt_keys.js")],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_wp10_settings_page(self):
        result = subprocess.run(["node", str(HERE / "test_wp10_settings_page.js")],
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
