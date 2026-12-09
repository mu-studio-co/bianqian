// UX#6 IME 红线契约: node tests/test_ux6_prompt_keys.js —— 2026-11-30
const assert = require("assert");
const path = require("path");
const { noteKeyAction, COMPOSITION_GRACE_MS } = require(path.join(__dirname, "..", "note_prompt_keys.js"));

const T = 10000;
// 普通 Enter / Esc
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 13 }, null, T), "submit");
assert.strictEqual(noteKeyAction({ key: "Escape", keyCode: 27 }, null, T), "cancel");
// 选字中的 Enter: isComposing
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 13, isComposing: true }, null, T), "none");
// WebKit 确认选字: keyCode 229, isComposing 已 false
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 229, isComposing: false }, null, T), "none");
// 选字中的 Esc 只属于输入法
assert.strictEqual(noteKeyAction({ key: "Escape", keyCode: 229, isComposing: true }, null, T), "none");
// compositionend 刚发生(宽限内)的 Enter/Esc 忽略
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 13 }, T - 10, T), "none");
assert.strictEqual(noteKeyAction({ key: "Escape", keyCode: 27 }, T - 10, T), "none");
// 宽限过后恢复
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 13 }, T - COMPOSITION_GRACE_MS, T), "submit");
// 带修饰键的 Enter 不提交; 其他键无动作
assert.strictEqual(noteKeyAction({ key: "Enter", keyCode: 13, shiftKey: true }, null, T), "none");
assert.strictEqual(noteKeyAction({ key: "a", keyCode: 65 }, null, T), "none");
assert.strictEqual(noteKeyAction(null, null, T), "none");
console.log("UX#6 prompt key contract ok");
