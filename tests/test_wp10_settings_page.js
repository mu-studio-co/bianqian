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
// accent-palette(12/09): 点预设 → fill 用预设透明度, outline 保留手调; 发 preset 消息
const { pickPreset } = new Function(grab("pickPreset") + "return { pickPreset };")();
const blue = { id: "blue", hex: "#0A84FF", alpha: 0.2 };
assert.deepStrictEqual(pickPreset(blue, false, 0.5), { color: "#0A84FF", alpha: 0.2, msg: { action: "preset", id: "blue" } });
assert.deepStrictEqual(pickPreset(blue, true, 0.7), { color: "#0A84FF", alpha: 0.7, msg: { action: "preset", id: "blue" } });
// glass-ui 二期(12/09): 玻璃皮 tokens 在; 控件一律石墨/银白, 不再用 accent(焦糖)
const css = html.slice(0, html.indexOf("</style>"));
assert(css.includes("rgba(255,255,255,0.78)") && css.includes("rgba(40,40,52,0.72)"), "浅/深玻璃底");
assert(css.includes("inset 0 1px 0 var(--hi-top)"), "顶部高光");
// 深色 hi-top 与 controller 的 K.GLASS_DARK.hiTop(0.14, 用户 12/09 定值)同值
const darkBlock = css.slice(css.indexOf("prefers-color-scheme: dark"));
assert(darkBlock.includes("--hi-top:rgba(255,255,255,0.14)"), "设置页深色 hi-top 与共用表同值");
const ctl = fs.readFileSync(path.join(__dirname, "..", "overlay_controller.lua"), "utf8");
assert(/K\.GLASS_DARK = \{ hiTop = 0\.14,/.test(ctl), "共用表值变了, 设置页要跟");
assert(!/--accent/.test(css) && !/#B85C1E/i.test(css), "控件不跟 accent");
assert(/\.switch input:checked\+span\{background:var\(--ctl-on\)\}/.test(css), "开关石墨");
assert(/\.seg button\.on\{background:var\(--ctl-on\)/.test(css), "分段石墨");
assert(/accent-color:var\(--ctl-on\)/.test(css), "滑杆石墨");
assert(/\.swatch\.on\{[^}]*var\(--ring\)/.test(css), "色块选中光环");
// 页面骨架: BOOT 占位 + 不得用 aboveEverything 之类的字眼(层级在 Lua 侧钉)
assert(html.includes("/*__BOOT__*/"));
assert(html.includes("noteKeyAction(e, lastEnd, Date.now())"), "Esc 必须走 IME 守卫");
// 检查更新(12/10): 结论 → 文案/按钮; 查询中按钮置灰, 只有 newer 露"打开发布页"
{
  const STRS = { "page.update.checking": "C", "page.update.latest": "L", "page.update.newer": "N {v}",
    "page.update.not_found": "F", "page.update.rate_limited": "R", "page.update.network": "W" };
  const { updateText } = new Function("t", grab("updateText") + "return { updateText };")(k => STRS[k]);
  assert.deepStrictEqual(updateText(null), { msg: "C", open: false, busy: true });
  assert.deepStrictEqual(updateText({ kind: "latest" }), { msg: "L", open: false, busy: false });
  assert.deepStrictEqual(updateText({ kind: "newer", tag: "v1.2.0" }), { msg: "N v1.2.0", open: true, busy: false });
  assert.deepStrictEqual(updateText({ kind: "not-found" }), { msg: "F", open: false, busy: false });
  assert.deepStrictEqual(updateText({ kind: "rate-limited" }), { msg: "R", open: false, busy: false });
  assert.deepStrictEqual(updateText({ kind: "network" }), { msg: "W", open: false, busy: false });
  assert.deepStrictEqual(updateText({ kind: "???" }), { msg: "W", open: false, busy: false });
  assert(!/openRelease"[^}]*url/.test(html), "页面不往 Lua 传地址");
}
console.log("WP10 settings page contract ok");
