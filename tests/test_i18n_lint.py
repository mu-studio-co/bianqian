"""i18n 反漏 lint: 用户可见代码里不许再有硬编码中日韩文案。

新文案必须进 strings.lua(两语言), 否则这里红。注释不算; 协议常量等必须保留的
行在同一行标 `i18n-ok` 豁免。—— 2026-12-01
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CJK = re.compile(r"[　-〿㐀-鿿＀-￯]")
LUA_STRING = re.compile(r'"(?:[^"\\\n]|\\.)*"|\'(?:[^\'\\\n]|\\.)*\'|\[\[.*?\]\]', re.S)


def strip_lua_comments(text: str) -> str:
    text = re.sub(r"--\[\[.*?\]\]", "", text, flags=re.S)
    out = []
    for line in text.splitlines():
        # 去掉不在字符串里的 -- 注释(粗略但对本仓库足够: 先把字符串挖空再找 --)
        hollow = LUA_STRING.sub(lambda m: '"' + "x" * (len(m.group(0)) - 2) + '"', line)
        cut = hollow.find("--")
        out.append(line if cut < 0 else line[:cut])
    return "\n".join(out)


class I18nLintTests(unittest.TestCase):
    def lua_offenders(self, name):
        offenders = []
        lines = (ROOT / name).read_text(encoding="utf-8").splitlines()
        stripped = strip_lua_comments("\n".join(lines)).splitlines()
        for number, (raw, code) in enumerate(zip(lines, stripped), 1):
            if "i18n-ok" in raw:
                continue
            for literal in LUA_STRING.findall(code):
                if CJK.search(literal):
                    offenders.append(f"{name}:{number}: {literal[:60]}")
        return offenders

    def test_lua_sources_have_no_hardcoded_cjk_strings(self):
        offenders = []
        for name in ("overlay_controller.lua", "menubar_panel.lua"):
            offenders += self.lua_offenders(name)
        self.assertFalse(offenders, "\n".join(offenders))

    def test_settings_page_has_no_hardcoded_cjk_text(self):
        page = (ROOT / "settings_panel.html").read_text(encoding="utf-8")
        page = re.sub(r"<!--.*?-->", "", page, flags=re.S)
        page = re.sub(r"(?m)^\s*//.*$|\s//\s.*$", "", page)
        hits = [line for line in page.splitlines() if CJK.search(line)]
        self.assertFalse(hits, "\n".join(hits))

    def test_lint_catches_a_planted_string(self):
        sample = 'notify("新文案没进表")\nlocal x = 1 -- 注释里的中文不算\n'
        stripped = strip_lua_comments(sample)
        found = [lit for lit in LUA_STRING.findall(stripped) if CJK.search(lit)]
        self.assertEqual(found, ['"新文案没进表"'])


if __name__ == "__main__":
    unittest.main()
