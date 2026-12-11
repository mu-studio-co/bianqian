-- UX#6 输入框跟随选区: 定位数学全矩阵 + "无论如何都会弹"兜底链 + 生命周期。
-- 只在独立解释器跑(tests/run_lua.sh), 绝不进活 Hammerspoon。
-- —— 2026-11-30

local textPromptCalls = {}
local webviews = {}
local contents = {}
local webviewMode = "ok" -- ok / missing / throws / nil
local now = 1000
local timers = {}
placeholders = {}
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
  -- v1.1.2: 与真 HS 一样, webview:behavior 只收 number(传 table 抛原文错)
  function v:behavior(arg)
    if math.type(arg) ~= "integer" then error("ERROR: incorrect type '" .. type(arg) .. "' for argument 2 (expected number)") end
    self.calls.behavior = arg; return self
  end
  v.allowTextEntry = rec("allowTextEntry")
  v.shadow = rec("shadow")
  v.transparent = rec("transparent")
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
    encode = function(t)
      return '{"quote":"' .. tostring(t.quote):gsub('"', '\\"') .. '"'
        .. (t.hint and (',"hint":"' .. tostring(t.hint) .. '"') or "") .. '}'
    end,
  },
  alert = { show = function() end },
  eventtap = { event = {
    types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 4, keyUp = 5 },
    properties = { eventSourceUserData = 10, mouseEventClickState = 11, mouseEventWindowUnderMousePointer = 12 },
  } },
  window = { focusedWindow = function() return nil end },
  drawing = { windowLevels = { floating = 3, popUpMenu = 101, screenSaver = 1000 } },
  -- 三期: 健康宽限期的占位胶囊(只此一处用 canvas)
  canvas = { windowLevels = { floating = 3, overlay = 102 }, new = function(f)
    local c = { frame = f, deleted = false }
    function c:level(l) self.lvl = l; return self end
    function c:behavior(b) self.beh = b; return self end
    function c:appendElements(...) self.elements = { ... }; return self end
    function c:clickActivating() return self end
    function c:show() self.shown = true; return self end
    function c:delete() self.deleted = true end
    table.insert(placeholders, c)
    return c
  end },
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
-- glass-ui(12/09): 胶囊可见体 320×50, 选区下 12px 水平居中, 离屏边 ≥12px
local SIZE = { w = 320, h = 50 }
local function frame(sel, scr) return controller._testPromptFrameFor(sel, scr or SCREEN) end -- 全走默认参数

-- ① 默认: 选区下方 12px, 中线对齐选区中线
local f = frame({ x = 100, y = 200, w = 300, h = 21 })
assert(f.placement == "below" and f.x == 90 and f.y == 233 and f.w == 320 and f.h == 50, f.x .. "," .. f.y)
-- ② 下方放不下(屏底留 12) → 翻上方, 同样隔 12
f = frame({ x = 100, y = 760, w = 300, h = 21 })
assert(f.placement == "above" and f.y == 760 - 12 - 50)
-- 恰好放得下的边界: 胶囊底 == 屏底 - 12
f = frame({ x = 100, y = 825 - 12 - 50 - 12 - 21, w = 10, h = 21 })
assert(f.placement == "below")
f = frame({ x = 100, y = 825 - 12 - 50 - 12 - 21 + 1, w = 10, h = 21 })
assert(f.placement == "above", "多 1px 就翻上")
-- ③ 左右出屏夹回到离边 12(副屏负坐标同理)
f = frame({ x = 1300, y = 200, w = 100, h = 21 })
assert(f.x == 1440 - 12 - 320)
f = frame({ x = -50, y = 200, w = 100, h = 21 })
assert(f.x == 12)
f = frame({ x = -1500, y = 200, w = 10, h = 21 }, { x = -1920, y = 0, w = 1920, h = 1080 })
assert(f.x == -1495 - 160 and f.placement == "below")
-- ④ 上下都放不下(选区比屏还高) → clamped, 仍离屏边 12
f = frame({ x = 100, y = 30, w = 300, h = 790 })
assert(f.placement == "clamped" and f.y >= 25 + 12 and f.y + f.h <= 825 - 12)
-- ⑤ 无选区坐标 → 居中(留边后的可用区居中)
f = frame(nil)
assert(f.placement == "center" and f.x == 12 + (1416 - 320) / 2 and f.y == 37 + (776 - 50) / 2)
f = frame({ x = "bad" })
assert(f.placement == "center")
-- 屏幕本身拿不到 → nil(由调用方走 textPrompt)
assert(controller._testPromptFrameFor({ x = 1, y = 1, w = 1, h = 1 }, nil) == nil)
assert(frame({ x = 1, y = 1, w = 1, h = 1 }, { x = 0, y = 0, w = 0, h = 0 }) == nil)
-- 小屏: 留不出边就贴边, 尺寸不超过屏幕
f = controller._testPromptFrameFor(nil, { x = 0, y = 0, w = 200, h = 50 })
assert(f.w == 200 and f.h == 50 and f.x == 0 and f.y == 0)
f = controller._testPromptFrameFor({ x = 0, y = 0, w = 10, h = 10 }, { x = 0, y = 0, w = 330, h = 400 })
assert(f.x == 5 and f.w == 320, "只够留 5 就留 5")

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
  assert(textPromptCalls[#textPromptCalls][2]:find("\nq$"), "开窗时已有的摘录照带(无 gate): " .. mode)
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
-- 窗 = 可见胶囊四周各扩 24(CSS 阴影位); 窗体透明, 系统阴影关掉
assert(view.rect.x == 90 - 24 and view.rect.y == 233 - 24 and view.rect.w == 368 and view.rect.h == 98)
assert(view.calls.transparent == true and view.calls.shadow == false)
local pf = controller._testUx6State().prompt and controller._testUx6State().prompt.frame
assert(view.htmlText:find("backdrop-filter", 1, true) and view.htmlText:find("rgba(255,255,255,0.78)", 1, true))
assert(view.htmlText:find("rgba(40,40,52,0.72)", 1, true), "深色降级底")
-- 深色高光与便签卡同源(共用表): 改表即两处同改
local GD = controller._testGlassDark()
assert(view.htmlText:find("--hi-top:rgba(255,255,255," .. GD.hiTop .. ")", 1, true), "胶囊深色 hi-top 取共用表")
assert(view.htmlText:find("rgba(255,255,255," .. GD.sheen .. ") 0%", 1, true), "胶囊深色 sheen 取共用表")
assert(GD.hiTop == 0.14 and GD.sheen == 0.07)
assert(view.htmlText:find("pointer-events:none}", 1, true), "回车小钮不可点")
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
-- 三期: 居中时页面带一行实话提示; 有坐标时不带
assert(webviews[#webviews].htmlText:find('"hint":"Couldn', 1, true) or webviews[#webviews].htmlText:find('"hint":"没量到', 1, true), "居中带提示")
controller._testShowNotePrompt("q", { x = 100, y = 200, w = 300, h = 21 }, nil, function() end)
assert(not webviews[#webviews].htmlText:find('"hint"', 1, true), "有坐标不带提示")
contents[#contents].callback({ body = { action = "cancel" } })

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
local ph0 = #placeholders
runLastTimer()
-- 三期: 首检不过先宽限: 不退原生, 画占位胶囊(floating 层, 摆在胶囊可见体上)
assert(#textPromptCalls == before and #got == 0, "首检不过先宽限")
local ph = placeholders[#placeholders]
assert(#placeholders == ph0 + 1 and ph.shown and ph.lvl == 3 and not ph.deleted, "宽限期画占位")
local pf = controller._testUx6State().prompt.frame
assert(ph.frame.x == pf.x and ph.frame.w == 320 and ph.frame.h == 50)
assert(timers[#timers].delay == 0.6, "宽限 0.6s")
runLastTimer()
assert(ph.deleted, "退原生前撤占位")
assert(#textPromptCalls == before + 1)
-- 原生框把话说清楚(锤子换不掉, 只能说实话)
local nativeMsg = textPromptCalls[#textPromptCalls][2]
assert(nativeMsg:find("Appearance still loading", 1, true) or nativeMsg:find("外观加载中，请先在此批注", 1, true), "原生框带说明(用户 12/10 终稿)")
assert(#got == 1 and got[1][1] == "记下" and got[1][2] == "fallback note")
assert(webviews[#webviews].deleted == 1)
assert(controller._testUx6State().last.reason == "js-health-failed")
assert(controller._testUx6State().prompt == nil)
-- 三期: 宽限期内页面活了(二检过) → 撤占位, 窗保持
got = {}
jsResult = "undefined"
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
runLastTimer()
ph = placeholders[#placeholders]
assert(ph.shown and not ph.deleted)
jsResult = "function"
runLastTimer()
assert(ph.deleted and #got == 0 and controller._testUx6State().prompt ~= nil, "二检过: 撤占位, 窗照常")
contents[#contents].callback({ body = { action = "cancel" } })
-- ready 先到也撤占位
got = {}
jsResult = "undefined"
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
runLastTimer()
ph = placeholders[#placeholders]
contents[#contents].callback({ body = { action = "ready", attempts = 0, focused = true } })
assert(ph.deleted, "ready 到即撤占位")
contents[#contents].callback({ body = { action = "cancel" } })
-- 宽限期里按 Esc 关窗 → 占位一并撤
controller._testShowNotePrompt("q", nil, nil, function(b, n) table.insert(got, { b, n }) end)
runLastTimer()
ph = placeholders[#placeholders]
contents[#contents].callback({ body = { action = "cancel" } })
assert(ph.deleted, "关窗撤占位")
jsResult = "function"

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
-- UX#18: 开窗即按已画位置收起被盖住的锚 canvas, 并按锚留记号(补画复用时据此还原)
local U18 = controller._testUx9()
local hid = {}
local function fakeCanvas(name) return { hide = function() hid[name] = true end } end
U18.seedHighlight("under", { fakeCanvas("under") }, { { rect = { x = 150, y = 250, w = 50, h = 21 } } })
U18.seedHighlight("above", { fakeCanvas("above") }, { { rect = { x = 100, y = 200, w = 300, h = 21 } } })
controller._testShowNotePrompt("q", { x = 100, y = 200, w = 300, h = 21 }, nil,
  function(b, n, r) table.insert(got, { b, n, r }) end)
assert(hid.under and not hid.above, "开窗: 只收被盖住的")
assert(U18.promptSwept().under == true and U18.promptSwept().above == nil, "UX#18 记号")
U18.seedHighlight("under", nil, nil); U18.seedHighlight("above", nil, nil)
-- 可见胶囊 = {90, 233, 320, 50}; 窗 = {66, 209, 368, 98}(四周 24 透明阴影位)
assert(controller._testHiddenByNotePrompt({ x = 150, y = 250, w = 50, h = 21 }) == true)
assert(controller._testHiddenByNotePrompt({ x = 80, y = 280, w = 20, h = 21 }) == true)  -- 擦边相交
assert(controller._testHiddenByNotePrompt({ x = 100, y = 200, w = 300, h = 21 }) == false) -- 选区行本身在胶囊上方
assert(controller._testHiddenByNotePrompt({ x = 410, y = 250, w = 50, h = 21 }) == false) -- 贴右边不相交
assert(controller._testHiddenByNotePrompt({ x = 60, y = 250, w = 20, h = 21 }) == false, "透明阴影位不遮锚")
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
-- glass-ui: 点在窗内的透明阴影位 = 点外(有字照样受保险丝保护)
assert(controller._testUx5HandleEvent(click(75, 250)) == false)
assert(#got == 0 and controller._testUx6State().last.outside == "kept-has-text")
-- 清空后点阴影位: 取消, reason=click-outside, 点击放行
promptContent.callback({ body = { action = "text", hasText = false } })
assert(controller._testUx5HandleEvent(click(75, 250)) == false)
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

-- 同源证明: 改共用表 → 新开的胶囊跟着变(不是各写各的字面量)
do
  local GD = controller._testGlassDark()
  local h0, s0 = GD.hiTop, GD.sheen
  GD.hiTop, GD.sheen = 0.2, 0.1
  controller._testShowNotePrompt("q", nil, nil, function() end)
  local html = webviews[#webviews].htmlText
  assert(html:find("--hi-top:rgba(255,255,255,0.2)", 1, true) and html:find("rgba(255,255,255,0.1) 0%", 1, true), "胶囊取共用表")
  contents[#contents].callback({ body = { action = "cancel" } })
  GD.hiTop, GD.sheen = h0, s0
end

local function spaceOk(b, pinned)
  -- v1.1.2: 必须是数值位掩码(真 HS 的 webview:behavior 只收 number); 1/16/256 = NSWindowCollectionBehavior
  if math.type(b) ~= "integer" then return false end
  return b & 1 ~= 0 and b & 256 ~= 0 and (not pinned or b & 16 ~= 0)
end
-- v1.1.1: 输入胶囊 webview / 占位胶囊 canvas 跟到全屏 Space; floating 红线不动(低于输入法候选窗)
local nWv = 0
for _, w in ipairs(webviews) do
  if w.calls.windowStyle then nWv = nWv + 1; assert(spaceOk(w.calls.behavior, false), "输入胶囊 Space 登记") end
end
assert(nWv > 0)
assert(#placeholders > 0)
for _, c in ipairs(placeholders) do assert(spaceOk(c.beh, false) and c.lvl == 3, "占位胶囊 Space 登记 + floating") end
print("UX#6 prompt placement & fallback contract ok")
