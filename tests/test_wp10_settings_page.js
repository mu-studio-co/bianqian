// WP10 设置页: 页面内模版预检/预览与 Lua P.checkTemplate 同一口径。
// node tests/test_wp10_settings_page.js —— 2026-12-01
const assert = require("assert");
const fs = require("fs");
const path = require("path");
const html = fs.readFileSync(path.join(__dirname, "..", "settings_panel.html"), "utf8");
function grab(name) {
  const m = html.match(new RegExp("function " + name + "\\([\\s\\S]*?\\n}\\n"));
  assert(m, name + " missing from settings_panel.html");
  return m[0];
}
const { checkTemplate, render } = new Function(grab("checkTemplate") + grab("render") +
  "return { checkTemplate, render };")();

// 与 tests/test_wp10_panel.lua 同一组用例
assert.strictEqual(checkTemplate(""), "default");
assert.strictEqual(checkTemplate("  "), "default");
assert.strictEqual(checkTemplate('{i}. "{quote}" - {note}'), "custom");
assert.strictEqual(checkTemplate("{quote!r} {note:>10}"), "custom");
assert.strictEqual(checkTemplate("{{literal}} {note}"), "custom");
assert.strictEqual(checkTemplate("{who}"), "unknown-field");
assert.strictEqual(checkTemplate("{}"), "unknown-field");
assert.strictEqual(checkTemplate("{note"), "unbalanced");
assert.strictEqual(checkTemplate("note}"), "unbalanced");
// 预览渲染: 与 python str.format 的结果一致(简单字段 + 花括号转义)
assert.strictEqual(render('{i}. "{quote}" - {note}', 1, "选中的话", "批注"), '1. "选中的话" - 批注');
assert.strictEqual(render("{{x}} {note}", 2, "q", "n"), "{x} n");
// 页面骨架: BOOT 占位 + 不得用 aboveEverything 之类的字眼(层级在 Lua 侧钉)
assert(html.includes("/*__BOOT__*/"));
assert(html.includes("noteKeyAction(e, lastEnd, Date.now())"), "Esc 必须走 IME 守卫");
console.log("WP10 settings page contract ok");
