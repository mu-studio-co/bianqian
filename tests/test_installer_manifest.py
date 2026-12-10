"""安装清单回归: bridge 依赖的本地模块必须都在 install.command 的 required 里。

起因: I1 新增 orphan_gc.py 被 overlay_bridge import, 但没进安装清单——
新装的机器 bridge 会 ImportError。—— 2026-11-30
"""
import ast
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def required_files():
    text = (ROOT / "install.command").read_text(encoding="utf-8")
    block = re.search(r"^required=\((.*?)^\)", text, re.S | re.M).group(1)
    return {line.strip() for line in block.splitlines() if line.strip()}


def local_imports(path, seen=None):
    seen = set() if seen is None else seen
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in ast.walk(tree):
        names = []
        if isinstance(node, ast.Import):
            names = [a.name.split(".")[0] for a in node.names]
        elif isinstance(node, ast.ImportFrom) and node.module and node.level == 0:
            names = [node.module.split(".")[0]]
        for name in names:
            candidate = ROOT / f"{name}.py"
            if candidate.exists() and candidate.name not in seen:
                seen.add(candidate.name)
                local_imports(candidate, seen)
    return seen


class InstallerManifestTests(unittest.TestCase):
    def test_bridge_local_imports_are_installed(self):
        needed = local_imports(ROOT / "bianqian_c.py") | {"bianqian_c.py"}
        missing = needed - required_files()
        self.assertFalse(missing, f"install.command required 缺: {sorted(missing)}")

    def test_controller_runtime_sources_are_installed(self):
        """controller 用 ROOT .. "/x" 读的源码/页面/文档(.py/.js/.lua/.html/.md)也必须随装。

        WP10 起扩到 .html/.md: 设置页 settings_panel.html。(12/10 菜单「打开 README」撤为链公开库,
        controller 不再读本机 README; README 仍随装供本地翻阅——见 test_readme_still_installed)
        运行时才生成的(template.txt 等)不在仓库里, 自然被 exists() 滤掉。
        """
        text = (ROOT / "overlay_controller.lua").read_text(encoding="utf-8")
        refs = set(re.findall(r'ROOT \.\. "/([\w.]+\.(?:py|js|lua|html|md))"', text))
        refs = {name for name in refs if (ROOT / name).exists()}
        self.assertIn("note_prompt_keys.js", refs)
        self.assertTrue({"menubar_panel.lua", "settings_panel.html", "strings.lua"} <= refs)
        missing = refs - required_files()
        self.assertFalse(missing, f"install.command required 缺: {sorted(missing)}")

    def test_readme_still_installed(self):
        self.assertIn("README.md", required_files())

    def test_load_failure_restores_hammer_icon(self):
        """五期(12/10): 便签藏了锤子又没加载起来 → 托管块先还原锤子, 菜单栏留一个入口。"""
        import sys
        sys.path.insert(0, str(ROOT))
        import installer_helper
        block = installer_helper.BLOCK
        fail_branch = block[block.index("\nelse\n"):]
        self.assertIn("pcall(hs.menuIcon, true)", fail_branch)
        self.assertLess(fail_branch.index("pcall(hs.menuIcon, true)"), fail_branch.index("hs.alert.show"))
        self.assertIn("install.command", fail_branch)


    def test_running_hammerspoon_is_not_reopened(self):
        """v1.1.3(12/10): HS 已在跑时 `open -a` = reopen 事件 → HS 自弹 Console → 全屏用户被拽桌面。
        只许在没跑时 open; 在跑只 reload。"""
        text = (ROOT / "install.command").read_text(encoding="utf-8")
        opens = [m.start() for m in re.finditer(r"^\s*open -g -a Hammerspoon", text, re.M)]
        self.assertEqual(len(opens), 1, "只该有一处 open Hammerspoon")
        head = text[:opens[0]]
        guard = head.rindex('if [[ "$HS_WAS_RUNNING" == "0" ]]; then')
        self.assertNotIn("\nfi", head[guard:], "open 必须在'没在跑'分支里")
        self.assertIn("pgrep -x Hammerspoon", head[:guard], "先判在不在跑")
        self.assertIn("hs.reload()", text[opens[0]:], "在跑那条照旧 reload")

if __name__ == "__main__":
    unittest.main()
