-- UX#6 输入框跟随选区: 定位数学全矩阵 + "无论如何都会弹"兜底链 + 生命周期。
-- 只在独立解释器跑(tests/run_lua.sh), 绝不进活 Hammerspoon。
-- —— 2026-11-30

local textPromptCalls = {}
local webviews = {}
local contents = {}
local webviewMode = "ok" -- ok / missing / throws / nil
local now = 1000
local timers = {}
local jsResult = "function"

local function newContent(name)
  local c = { name = name }
  function c:setCallback(fn) self.callback = fn; return self end
  table.insert(contents, c)
  return c
end

local function newWebview(rect, prefs, content)
  if webviewMode == "throws" then error("boom") end
  if webviewMode == "nil" then return nil end
  local v = { rect = rect, content = content, calls = {} }
  local function rec(name) return function(self, arg) self.calls[name] = arg == nil and true or arg; return self end end
  v.windowStyle = rec("windowStyle")
  v.allowTextEntry = rec("allowTextEntry")
  v.shadow = rec("shadow")
  v.deleteOnClose = rec("deleteOnClose")
  v.show = rec("show")
  v.bringToFront = rec("bringToFront")
  v.level = rec("level")
  function v:html(text) self.htmlText = text; return self end
  function v:windowCallback(fn) self.winCallback = fn; return self end
  function v:hswindow() return { focus = function() v.focused = true end } end
  function v:delete() self.deleted = (self.deleted or 0) + 1 end
  function v:evaluateJavaScript(script, cb) self.evaluated = script; cb(jsResult) end
  table.insert(webviews, v)
  return v
end

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = {
    read = function() return nil end,
    encode = function(t) return '{"quote":"' .. tostring(t.quote):gsub('"', '\\"') .. '"}' end,
  },
  alert = { show = function() end },
  eventtap = { event = {
    types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 4, keyUp = 5 },
    properties = { eventSourceUserData = 10, mouseEventClickState = 11, mouseEventWindowUnderMousePointer = 12 },
  } },
  window = { focusedWindow = function() return nil end },
  drawing = { windowLevels = { floating = 3, popUpMenu = 101, screenSaver = 1000 } },
  timer = {
    doAfter = function(delay, fn)
      local t = { delay = delay, fn = fn, stop = function() end }
      table.insert(timers, t)
      return t
    end,
    secondsSinceEpoch = function() return now end,
  },
  screen = { mainScreen = function()
    return { frame = function() return { x = 0, y = 25, w = 1440, h = 800 } end }
  end },
  dialog = { textPrompt = function(...)
    -- 真 hs.dialog.textPrompt 返回被点按钮的显示文案(第 4 参 = 主按钮);
    -- controller 负责把本地化文案映射回协议常量 "记下"/"取消"(i18n 后)。
    local args = { ... }
    table.insert(textPromptCalls, args)
    return args[4], "fallback note"
  end },
  webview = setmetatable({ usercontent = { new = newContent } }, {
    __index = function(_, key)
      if key == "new" and webviewMode ~= "missing" then return newWebview end
      return nil
    end,
  }),
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")

local SCREEN = { x = 0, y = 25, w = 1440, h = 800 } -- 菜单栏 25, 底 825
local SIZE = { w = 380, h = 78 }
local function frame(sel, scr) return controller._testPromptFrameFor(sel, scr or SCREEN, SIZE, 6) end

-- ① 默认贴下边缘
local f = frame({ x = 100, y = 200, w = 300, h = 21 })
assert(f.placement == "below" and f.x == 100 and f.y == 227 and f.w == 380 and f.h == 78)
-- ② 下方放不下 → 翻上方
f = frame({ x = 100, y = 760, w = 300, h = 21 })
assert(f.placement == "above" and f.y == 760 - 6 - 78)
-- 恰好放得下的边界: below + h == 屏底
f = frame({ x = 100, y = 825 - 78 - 6 - 21, w = 10, h = 21 })
assert(f.placement == "below")
-- ③ 右侧出屏夹回; 左侧出屏夹回(副屏负坐标同理)
f = frame({ x = 1300, y = 200, w = 100, h = 21 })
assert(f.x == 1440 - 380)
f = frame({ x = -50, y = 200, w = 100, h = 21 })
assert(f.x == 0)
f = frame({ x = -1500, y = 200, w = 10, h = 21 }, { x = -1920, y = 0, w = 1920, h = 1080 })
assert(f.x == -1500 and f.placement == "below")
-- ④ 上下都放不下(选区比屏还高) → clamped 仍在屏内
f = frame({ x = 100, y = 30, w = 300, h = 790 })
assert(f.placement == "clamped" and f.y >= 25 and f.y + f.h <= 825)
-- ⑤ 无选区坐标 → 居中
f = frame(nil)
assert(f.placement == "center" and f.x == (1440 - 380) / 2 and f.y == 25 + (800 - 78) / 2)
f = frame({ x = "bad" })
assert(f.placement == "center")
-- 屏幕本身拿不到 → nil(由调用方走 textPrompt)
assert(controller._testPromptFrameFor({ x = 1, y = 1, w = 1, h = 1 }, nil, SIZE, 6) == nil)
assert(frame({ x = 1, y = 1, w = 1, h = 1 }, { x = 0, y = 0, w = 0, h = 0 }) == nil)
-- 小屏: 窗口尺寸不超过屏幕
f = controller._testPromptFrameFor(nil, { x = 0, y = 0, w = 200, h = 50 }, SIZE, 6)
assert(f.w == 200 and f.h == 50)

-- 多行划拉: 两点包络(任意方向)+ 上下各扩半行
local env = controller._testDragEnvelope({ x = 500, y = 300 }, { x = 120, y = 150 })
assert(env.x == 120 and env.w == 380 and env.y == 140 and env.h == 170)

-- 兜底链: webview 缺失 / 抛错 / 返回 nil → 一律退回 textPrompt, done 照常回调
for _, mode in ipairs({ "missing", "throws", "nil" }) do
  webviewMode = mode
  local before = #textPromptCalls
  local got
  local carrier = controller._testShowNotePrompt("q", { x = 1, y = 1, w = 1, h = 1 }, nil,
    function(button, note) got = { button, note } end)
  assert(carrier == "textPrompt", mode)
  assert(#textPromptCalls == before + 1, mode)
  assert(got[1] == "记下" and got[2] == "fallback note", mode)
  assert(controller._testUx6State().prompt == nil, mode)
end

-- 正常路径: webview 出现在算好的位置, 可接收键盘, 提交回调一次
webviewMode = "ok"
local got = {}
local carrier = controller._testShowNotePrompt('say "hi" </script>', { x = 100, y = 200, w = 300, h = 21 }, nil,
  function(button, note) table.insert(got, { button, note }) end)
assert(carrier == "webview")
local view = webviews[#webviews]
assert(view.rect.x == 100 and view.rect.y == 227)
assert(view.calls.allowTextEntry == true and view.calls.show)
-- IME 候选窗不许被压: 不得 aboveEverything, 层级显式钉 floating(3)
assert(view.calls.bringToFront == false)
assert(view.calls.level == 3)
assert(view.focused)
assert(view.htmlText:find("noteKeyAction", 1, true), "IME 判定函数必须内联进页面")
assert(not view.htmlText:find("</script>\");", 1, true))
assert(controller._testUx6State().last.placement == "below")
local content = contents[#contents]
content.callback({ body = { action = "submit", note = "批注一句" } })
assert(#got == 1 and got[1][1] == "记下" and got[1][2] == "批注一句")
assert(view.deleted == 1)
-- 重复消息/关窗回调不会二次回调
content.callback({ body = { action = "cancel" } })
if view.winCallback then view.winCallback("closing") end
assert(#got == 1)
assert(controller._testUx6State().prompt == nil)

-- 取消路径 + 关窗路径
got = {}
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
contents[#contents].callback({ body = { action = "cancel" } })
assert(#got == 1 and got[1][1] == "取消")
got = {}
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
webviews[#webviews].winCallback("closing")
assert(#got == 1 and got[1][1] == "取消")
-- 坐标拿不到时仍是 webview, 居中
assert(controller._testUx6State().last.placement == "center")

-- JS 健康检查: 页面脚本正常 → 窗保持; 脚本没跑起来 → 关窗换原生 textPrompt
local function runLastTimer()
  local t = timers[#timers]; table.remove(timers); t.fn()
end
got = {}
jsResult = "function"
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
runLastTimer()
assert(#got == 0 and webviews[#webviews].deleted == nil)
contents[#contents].callback({ body = { action = "cancel" } })
got = {}
jsResult = "undefined"
local before = #textPromptCalls
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
runLastTimer()
assert(#textPromptCalls == before + 1)
assert(#got == 1 and got[1][1] == "记下" and got[1][2] == "fallback note")
assert(webviews[#webviews].deleted == 1)
assert(controller._testUx6State().last.reason == "js-health-failed")
assert(controller._testUx6State().prompt == nil)
-- 健康检查晚于用户提交 → 不再动作
got = {}
jsResult = "undefined"
before = #textPromptCalls
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
contents[#contents].callback({ body = { action = "submit", note = "快手" } })
runLastTimer()
assert(#got == 1 and got[1][2] == "快手" and #textPromptCalls == before)

-- ===== 层级案 A: 输入窗开着时, 与之相交的锚 canvas 不画 =====
webviewMode = "ok"
jsResult = "function"
got = {}
controller._testShowNotePrompt("q", { x = 100, y = 200, w = 300, h = 21 }, nil,
  function(b, n, r) table.insert(got, { b, n, r }) end)
-- 窗 = {100, 227, 380, 78}
assert(controller._testHiddenByNotePrompt({ x = 150, y = 250, w = 50, h = 21 }) == true)
assert(controller._testHiddenByNotePrompt({ x = 90, y = 300, w = 20, h = 21 }) == true)  -- 擦边相交
assert(controller._testHiddenByNotePrompt({ x = 100, y = 200, w = 300, h = 21 }) == false) -- 选区行本身在窗上方
assert(controller._testHiddenByNotePrompt({ x = 480, y = 250, w = 50, h = 21 }) == false) -- 贴右边不相交
local promptContent = contents[#contents]

-- ===== 点外取消矩阵 =====
local function click(x, y)
  return setmetatable({ point = { x = x, y = y }, props = { [10] = 0, [11] = 1, [12] = 0 } }, {
    __index = {
      location = function(self) return self.point end,
      getProperty = function(self, k) return self.props[k] or 0 end,
      getFlags = function() return {} end,
      getType = function() return 1 end,
    },
  })
end
-- 点窗内: 不取消, 放行
assert(controller._testUx5HandleEvent(click(200, 260)) == false)
assert(#got == 0 and controller._testUx6State().prompt ~= nil)
-- 有字点外: 不取消(保险丝), 点击放行
promptContent.callback({ body = { action = "text", hasText = true } })
assert(controller._testUx5HandleEvent(click(900, 700)) == false)
assert(#got == 0 and controller._testUx6State().last.outside == "kept-has-text")
-- 清空后点外: 取消, reason=click-outside, 点击放行
promptContent.callback({ body = { action = "text", hasText = false } })
assert(controller._testUx5HandleEvent(click(900, 700)) == false)
assert(#got == 1 and got[1][1] == "取消" and got[1][3] == "click-outside")
assert(controller._testUx6State().prompt == nil)
-- 窗关后: 相交判定失效, canvas 恢复
assert(controller._testHiddenByNotePrompt({ x = 150, y = 250, w = 50, h = 21 }) == false)
-- Esc/提交路径 reason 为 nil(不触发"不抢焦点"分支)
got = {}
controller._testShowNotePrompt("q", nil, nil, function(b, n, r) table.insert(got, { b, n, r }) end)
contents[#contents].callback({ body = { action = "cancel" } })
assert(#got == 1 and got[1][3] == nil)
-- tap 关闭的机器: 窗照常弹、照常 Esc(上面所有 webview 用例均未经 tap), 点外不生效属预期

print("UX#6 prompt placement & fallback contract ok")
