// 便签回帖 · UX#6 输入窗按键判定(纯函数, Lua 侧原样内联进 webview;
// tests/test_ux6_prompt_keys.js 用 node 直接测这份文件)。
//
// IME 红线(评审 2026-11-30 裁定): 输入法选字状态的 Enter/Esc 只属于输入法,
// 绝不提交/取消。三重守卫:
//   1. e.isComposing —— 标准信号;
//   2. e.keyCode === 229 —— WebKit 在确认选字那一下常报 229 且 isComposing
//      已为 false(compositionend 先于 keydown 触发);
//   3. compositionend 之后 COMPOSITION_GRACE_MS 内的 Enter/Esc 一律忽略
//      —— 兜住上两条都漏掉的实现。
// —— 2026-11-30
var COMPOSITION_GRACE_MS = 80;

function noteKeyAction(e, lastCompositionEndAt, now) {
  if (!e) return "none";
  if (e.isComposing || e.keyCode === 229) return "none";
  var key = e.key;
  var isEnter = key === "Enter" || e.keyCode === 13;
  var isEscape = key === "Escape" || e.keyCode === 27;
  if (!isEnter && !isEscape) return "none";
  if (typeof lastCompositionEndAt === "number"
      && now - lastCompositionEndAt < COMPOSITION_GRACE_MS) {
    return "none";
  }
  if (isEscape) return "cancel";
  if (e.shiftKey || e.altKey || e.metaKey || e.ctrlKey) return "none";
  return "submit";
}

if (typeof module !== "undefined") {
  module.exports = { noteKeyAction: noteKeyAction, COMPOSITION_GRACE_MS: COMPOSITION_GRACE_MS };
}
