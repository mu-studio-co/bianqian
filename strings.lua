-- Bianqian · user-visible strings (i18n).
-- One dictionary per language; English is the default and the fallback.
-- Lookup order: chosen language → en → the key itself (never crashes).
-- Placeholders are string.format specs and must match across languages
-- (tests/test_i18n.lua enforces identical key sets and placeholder counts).
-- Count-dependent English uses { one = "...", other = "..." }; the first
-- argument picks the form (1 → one, anything else → other). Chinese has no
-- plural forms and stays a plain string.
-- —— 2026-12-01

local S = {}

S.DEFAULT = "en"
S.LANGUAGES = { "en", "zh" }

S.en = {
  ["app.name"] = "Bianqian",

  -- note prompt
  ["prompt.placeholder"] = "Add a note… ↵ Save · Esc Cancel",
  ["prompt.fallback_message"] = "Note on this selection:\n%s",
  ["prompt.unlocated_hint"] = "Couldn't locate the selection on screen, so the box opened here. The note still attaches to the text you selected.",
  ["prompt.native_hint"] = "Appearance still loading — write your note here",
  ["prompt.save"] = "Save",
  ["prompt.cancel"] = "Cancel",
  ["prompt.kept_in_clipboard"] = "Your note wasn't saved, so it was copied to the clipboard.",
  ["commit.uncertain"] = "Couldn't confirm the note was saved, so it was copied to the clipboard.",
  ["prompt.keys_lost"] = { one = "%d keystroke didn't reach the note box. Please retype it.", other = "%d keystrokes didn't reach the note box. Please retype them." },

  -- bridge / runtime
  ["bridge.no_python"] = "Bianqian can't find its Python runtime. Run install.command again.",
  ["bridge.busy"] = "Still working on the previous action…",
  ["bridge.start_failed"] = "Couldn't start the Bianqian bridge.",
  ["bridge.auth_timeout"] = "Timed out waiting for iTerm2 permission. Try again and click Allow.",
  ["bridge.archived"] = {
    one = "📦 Archived %d note from a closed session. Run `overlay_bridge.py orphans copy` to copy it to the clipboard.",
    other = "📦 Archived %d notes from closed sessions. Run `overlay_bridge.py orphans copy` to copy them to the clipboard.",
  },
  ["error.no-selection"] = "No selection found. Hold ⌥ Option while dragging, then press ⌘⇧A.",
  ["error.selection-offscreen"] = "The selection is no longer on screen. Select it again.",
  ["error.no-active-session"] = "No active iTerm2 session found.",
  ["error.empty-ledger"] = "No notes to send.",
  ["error.stale-selection"] = "The selection has expired. Select it again.",
  ["error.no-pending-selection"] = "The selection was lost. Select it again.",
  ["error.generic"] = "Bianqian error: %s",

  -- results
  ["note.saved_unanchored"] = "Note saved. The text has scrolled away, so it isn't highlighted for now.",
  ["send.done"] = { one = "Sent %d note", other = "Sent %d notes" },
  ["clear.done"] = { one = "Discarded %d note", other = "Discarded %d notes" },
  ["clear.confirm_title"] = "Clear all notes in this session?",
  ["clear.confirm_body"] = "This can't be undone.",
  ["clear.confirm_button"] = "Clear",

  -- settings / config writes
  ["config.write_failed_ux5"] = "Couldn't save the Drag to Annotate setting: %s",
  ["config.write_failed_hs_icon"] = "Couldn't save the Hammerspoon icon setting: %s",
  ["config.write_failed_marker"] = "Couldn't save the highlight style: %s",
  ["config.write_failed_template"] = "Couldn't save the template: %s",
  ["config.write_failed_language"] = "Couldn't save the language: %s",
  ["config.backed_up"] = "appearance.json was damaged; the original was saved as %s",
  ["settings.unavailable"] = "The settings panel couldn't be loaded.",
  ["settings.open_failed"] = "Couldn't open Settings: %s",
  ["settings.blocked_by_prompt"] = "Finish the note you're writing before opening Settings.",
  ["settings.title"] = "Bianqian Settings",

  -- diagnostics export (UX#7 second cause)
  ["diag.exported"] = { one = "Saved diagnostics (%d record) to the Desktop: %s", other = "Saved diagnostics (%d records) to the Desktop: %s" },
  ["diag.export_failed"] = "Couldn't export diagnostics: %s",

  -- menu bar
  ["menu.status"] = { one = "%d note · Drag to Annotate %s", other = "%d notes · Drag to Annotate %s" },
  ["menu.status_no_session"] = "No iTerm session · Drag to Annotate %s",
  ["menu.on"] = "On",
  ["menu.off"] = "Off",
  ["menu.notes"] = "Notes",
  ["menu.no_notes"] = "No notes yet",
  ["menu.send"] = "Send Notes  ⌘⇧S",
  ["menu.clear"] = "Clear Notes…  ⌘⇧X",
  ["menu.focus_iterm"] = "Switch to iTerm to send or clear",
  ["menu.drag_toggle"] = "Drag to Annotate",
  ["menu.settings"] = "Settings…",
  ["menu.reload"] = "Reload Engine",
  ["menu.console"] = "Hammerspoon Console…",
  ["menu.hint"] = "Select text, then ⌘⇧A to add a note",
  ["menu.guide"] = "Full Guide…",
  ["menu.export_diag"] = "Export Diagnostics…",
  ["menu.build_failed"] = "Menu failed to build: %s",
  ["menu.icon_fallback"] = "✎",
  ["menu.tooltip"] = "Bianqian",

  -- note card buttons (UX#13)
  ["card.minimize_hint"] = "Collapse (the note stays)",
  ["card.delete_hint"] = "Delete this note",
  ["card.delete_confirm"] = "Delete?",
  ["card.delete_again"] = "Click again to delete",
  ["status.hidden"] = " (scrolled away)",
  ["status.stale"] = " (text changed)",
  ["status.dead"] = " (gone)",
  ["status.unavailable"] = " (not visible)",

  -- highlight presets
  ["color.caramel"] = "Caramel",
  ["color.blue"] = "Blue",
  ["color.violet"] = "Violet",
  ["color.coral"] = "Coral",
  ["color.teal"] = "Teal",

  -- settings page
  ["page.language"] = "Language",
  ["page.template.title"] = "Note line template",
  ["page.template.hint"] = "One line per note. Placeholders: {i} number · {quote} quoted text · {note} your note. Leave empty for the default.",
  ["page.template.warn_unknown"] = "Unknown placeholder — sending will fall back to the default format.",
  ["page.template.warn_unbalanced"] = "Unmatched brace (write {{ }} for a literal one) — sending will fall back to the default format.",
  ["page.sample.quote1"] = "the selected text",
  ["page.sample.note1"] = "your note",
  ["page.sample.quote2"] = "another quote",
  ["page.sample.note2"] = "one more note",
  ["page.drag.title"] = "Drag to Annotate",
  ["page.drag.hint"] = "Drag-select text in iTerm, then press ↵ to add a note (⌥⌘⇧A still works). An empty drag across Claude Code's input box pastes your notes there, like ⌘⇧S; turning this off turns that off too.",
  ["page.hsicon.title"] = "Hide Hammerspoon Icon",
  ["page.hsicon.hint"] = "Keep only the note icon in the menu bar. Turn off to bring the hammer back.",
  ["page.update.title"] = "Version",
  ["page.update.button"] = "Check for Updates",
  ["page.update.checking"] = "Checking…",
  ["page.update.latest"] = "You're up to date ✓",
  ["page.update.newer"] = "Version {v} is available",
  ["page.update.open"] = "Open Release Page",
  ["page.update.not_found"] = "No release info yet. Try again later.",
  ["page.update.rate_limited"] = "GitHub is busy right now. Try again in a few minutes.",
  ["page.update.network"] = "Couldn't reach GitHub. Check your connection and try again.",
  ["page.highlight.title"] = "Highlight",
  ["page.highlight.strength"] = "Strength",
  ["page.highlight.sample_before"] = "Notes are ",
  ["page.highlight.sample_mark"] = "marked like this",
  ["page.highlight.sample_after"] = " — pick any shade.",
  ["page.footer"] = "Changes save automatically · Esc to close",
}

S.zh = {
  ["app.name"] = "便签",

  ["prompt.placeholder"] = "批注… ↵ 记下 · Esc 取消",
  ["prompt.fallback_message"] = "批注这段：\n%s",
  ["prompt.unlocated_hint"] = "没量到选中位置，输入框先放这儿；便签照常挂在选中的那段字上。",
  ["prompt.native_hint"] = "外观加载中，请先在此批注",
  ["prompt.save"] = "记下",
  ["prompt.cancel"] = "取消",
  ["prompt.kept_in_clipboard"] = "批注没能记下，原文已复制到剪贴板",
  ["commit.uncertain"] = "没能确认批注是否记下，原文已复制到剪贴板",
  ["prompt.keys_lost"] = "有 %d 个按键没送进输入框，请补打一下",

  ["bridge.no_python"] = "找不到便签 Python：请重新运行 install.command",
  ["bridge.busy"] = "便签动作还在处理中…",
  ["bridge.start_failed"] = "启动便签桥失败",
  ["bridge.auth_timeout"] = "iTerm2 授权等待超时，请重试并点允许",
  ["bridge.archived"] = "📦 %d 条便签来自已关闭的会话，已归档。终端跑 overlay_bridge.py orphans copy 可取回剪贴板",
  ["error.no-selection"] = "没取到选区：请按住 ⌥Option 拖选后再按 ⌘⇧A",
  ["error.selection-offscreen"] = "选区已离开当前屏幕，请重新选择",
  ["error.no-active-session"] = "没有找到当前 iTerm2 会话",
  ["error.empty-ledger"] = "现在没有待发送的便签",
  ["error.stale-selection"] = "选区已过期，请重新选择",
  ["error.no-pending-selection"] = "选区已丢失，请重新选择",
  ["error.generic"] = "便签失败：%s",

  ["note.saved_unanchored"] = "便签已记下 · 原文已被推走，暂不标高亮",
  ["send.done"] = "已回灌 %d 条批注",
  ["clear.done"] = "已丢弃 %d 条便签",
  ["clear.confirm_title"] = "清空这个会话的全部便签？",
  ["clear.confirm_body"] = "清空后不能恢复。",
  ["clear.confirm_button"] = "清空",

  ["config.write_failed_ux5"] = "划拉开关没写进去：%s",
  ["config.write_failed_hs_icon"] = "锤子图标开关没写进去：%s",
  ["config.write_failed_marker"] = "高亮外观没写进去：%s",
  ["config.write_failed_template"] = "模版没写进去：%s",
  ["config.write_failed_language"] = "语言设置没写进去：%s",
  ["config.backed_up"] = "appearance.json 原文有损，已另存为 %s",
  ["settings.unavailable"] = "设置面板没加载上",
  ["settings.open_failed"] = "设置窗没打开：%s",
  ["settings.blocked_by_prompt"] = "先写完手上这条批注，再开设置",
  ["settings.title"] = "便签设置",

  ["diag.exported"] = "诊断已导出到桌面（%d 条记录）：%s",
  ["diag.export_failed"] = "诊断导出失败：%s",

  ["menu.status"] = "便签 %d 条 · 划拉建签%s",
  ["menu.status_no_session"] = "未连上 iTerm 会话 · 划拉建签%s",
  ["menu.on"] = "开",
  ["menu.off"] = "关",
  ["menu.notes"] = "批注清单",
  ["menu.no_notes"] = "（还没有批注）",
  ["menu.send"] = "发射回灌  ⌘⇧S",
  ["menu.clear"] = "清空便签…  ⌘⇧X",
  ["menu.focus_iterm"] = "先切回 iTerm 再发射/清空",
  ["menu.drag_toggle"] = "划拉建签",
  ["menu.settings"] = "设置…",
  ["menu.reload"] = "重载引擎",
  ["menu.console"] = "Hammerspoon 控制台…",
  ["menu.hint"] = "选中文字 ⌘⇧A 建签",
  ["menu.guide"] = "完整说明…",
  ["menu.export_diag"] = "导出诊断…",
  ["menu.build_failed"] = "菜单构建失败：%s",
  ["menu.icon_fallback"] = "签",
  ["menu.tooltip"] = "便签",

  ["card.minimize_hint"] = "收起（便签还在）",
  ["card.delete_hint"] = "删除这条便签",
  ["card.delete_confirm"] = "删除？",
  ["card.delete_again"] = "再点一次删除",
  ["status.hidden"] = "（已滚出）",
  ["status.stale"] = "（已失配）",
  ["status.dead"] = "（失效）",
  ["status.unavailable"] = "（暂不可见）",

  ["color.caramel"] = "焦糖",
  ["color.blue"] = "苹果蓝",
  ["color.violet"] = "堇紫",
  ["color.coral"] = "珊瑚",
  ["color.teal"] = "青碧",

  ["page.language"] = "语言",
  ["page.template.title"] = "回灌行模版",
  ["page.template.hint"] = "每条批注一行。占位符 {i} 序号 · {quote} 引文 · {note} 批注；留空即默认格式。",
  ["page.template.warn_unknown"] = "有不认识的占位符，回灌时会退回默认格式",
  ["page.template.warn_unbalanced"] = "花括号没配对（字面量请写 {{ }}），回灌时会退回默认格式",
  ["page.sample.quote1"] = "选中的话",
  ["page.sample.note1"] = "批注",
  ["page.sample.quote2"] = "第二段引文",
  ["page.sample.note2"] = "再写一句",
  ["page.drag.title"] = "划拉建签",
  ["page.drag.hint"] = "在 iTerm 里拖选文字，按 ↵ 直接建签（⌥⌘⇧A 不受影响）。在 Claude Code 输入框里空划拉一下＝⌘⇧S 贴入便签；关掉划拉建签，空划拉贴入也随之关闭",
  ["page.hsicon.title"] = "隐藏 Hammerspoon 图标",
  ["page.hsicon.hint"] = "菜单栏只留一枚便签；关掉即恢复锤子",
  ["page.update.title"] = "版本",
  ["page.update.button"] = "检查更新",
  ["page.update.checking"] = "正在检查…",
  ["page.update.latest"] = "已是最新版本 ✓",
  ["page.update.newer"] = "有新版 {v}",
  ["page.update.open"] = "打开发布页",
  ["page.update.not_found"] = "暂时查不到发布信息，稍后再试",
  ["page.update.rate_limited"] = "GitHub 暂时忙不过来，过几分钟再试",
  ["page.update.network"] = "连不上 GitHub，检查一下网络再试",
  ["page.highlight.title"] = "高亮外观",
  ["page.highlight.strength"] = "浓度",
  ["page.highlight.sample_before"] = "便签会",
  ["page.highlight.sample_mark"] = "像这样标出选中的话",
  ["page.highlight.sample_after"] = "，请拖动浓度调节深浅。",
  ["page.footer"] = "改动自动保存，即时生效 · Esc 关闭",
}

function S.normalize(language)
  if language == "zh" or language == "en" then return language end
  return S.DEFAULT
end

-- Plural pick: plain strings pass through; { one, other } chooses by count.
function S.pick(value, count)
  if type(value) ~= "table" then return value end
  if tonumber(count) == 1 and value.one then return value.one end
  return value.other or value.one
end

-- Raw lookup: language → en → key. Never formats. May return a plural table.
function S.raw(language, key)
  local lang = S.normalize(language)
  local value = S[lang][key]
  if value == nil then value = S.en[key] end
  if value == nil then return key end
  return value
end

function S.text(language, key, ...)
  local count = (...)
  local template = S.pick(S.raw(language, key), count)
  if type(template) ~= "string" then template = key end
  if select("#", ...) == 0 then return template end
  local ok, formatted = pcall(string.format, template, ...)
  if ok then return formatted end
  -- A broken translation must not hide the message: fall back to English.
  local okEn, english = pcall(string.format, S.pick(S.raw("en", key), count), ...)
  return okEn and english or template
end

-- The subset a page needs, for injection into the settings webview.
function S.page(language)
  local out = {}
  for key in pairs(S.en) do
    if key:sub(1, 5) == "page." or key:sub(1, 6) == "color." then
      out[key] = S.raw(language, key)
    end
  end
  return out
end

return S
