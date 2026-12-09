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

        WP10 起扩到 .html/.md: 设置页 settings_panel.html、菜单"打开 README"。
        运行时才生成的(template.txt 等)不在仓库里, 自然被 exists() 滤掉。
        """
        text = (ROOT / "overlay_controller.lua").read_text(encoding="utf-8")
        refs = set(re.findall(r'ROOT \.\. "/([\w.]+\.(?:py|js|lua|html|md))"', text))
        refs = {name for name in refs if (ROOT / name).exists()}
        self.assertIn("note_prompt_keys.js", refs)
        self.assertTrue({"menubar_panel.lua", "settings_panel.html", "README.md", "strings.lua"} <= refs)
        missing = refs - required_files()
        self.assertFalse(missing, f"install.command required 缺: {sorted(missing)}")


if __name__ == "__main__":
    unittest.main()
