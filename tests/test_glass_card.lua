-- glass-ui 一期 ②: 展开便签玻璃卡(webview 单窗复用)。纯内存 mock, 不进活 HS。
-- 钉: 单窗复用+同时只开一张(用户 批) / 8px 阴影位 / 不抢焦点(nonactivating+不收键盘+touch 记本方点击)
-- / 两步删除(UX#13) / 高度自适应 / 收起只藏不删 / 被输入窗盖住不画 / webview 不可用退回纸卡。
-- —— 2026-12-09

local T = 1000.0
local timers, tasks, created, webviews, contents = {}, {}, {}, {}, {}
local subs = {}
local itermFocused, front = true, "com.googlecode.iterm2"
local webviewMode = "ok"
TAPS = {}

local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating", "show", "hide", "alpha" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:behavior(b) self.beh = b; return self end -- v1.1.1 记 Space 登记
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:mouseCallback(cb) self.cb = cb; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:topLeft(p) self.canvasFrame = { x = p.x, y = p.y, w = self.canvasFrame.w, h = self.canvasFrame.h }; return self end
function Canvas:elementAttribute(i, key, value) self.elements[i][key] = value; return self end
function Canvas:el(id) for _, e in ipairs(self.elements) do if e.id == id then return e end end end

local function runTimers(untilT)
  while true do
    table.sort(timers, function(a, b) return a.at < b.at end)
    local nextTimer
    for _, t in ipairs(timers) do
      if not t.ran and not t.stopped and t.at <= untilT then nextTimer = t; break end
    end
    if not nextTimer then break end
    T = math.max(T, nextTimer.at)
    nextTimer.ran = true
    nextTimer.fn()
  end
  T = untilT
end

local function newWebview(rect, prefs, content)
  if webviewMode == "throws" then error("boom") end
  local v = { rect = rect, content = content, calls = {}, js = {}, shows = 0, hides = 0 }
  local function rec(name) return function(self, arg) self.calls[name] = arg == nil and true or arg; return self end end
  for _, n in ipairs({ "windowStyle", "allowTextEntry", "transparent", "shadow", "deleteOnClose", "behavior", "level" }) do
    v[n] = rec(n)
  end
  -- v1.1.2: 与真 HS 一样, webview:behavior 只收 number(传 table 抛原文错)
  function v:behavior(arg)
    if math.type(arg) ~= "integer" then error("ERROR: incorrect type '" .. type(arg) .. "' for argument 2 (expected number)") end
    self.calls.behavior = arg; return self
  end
  function v:html(text) self.htmlText = text; self.loads = (self.loads or 0) + 1; return self end
  function v:frame(f) if f then self.rect = f; return self end; return self.rect end
  function v:topLeft(p) self.rect = { x = p.x, y = p.y, w = self.rect.w, h = self.rect.h }; return self end
  function v:show() self.shows = self.shows + 1; self.visible = true; return self end
  function v:hide() self.hides = self.hides + 1; self.visible = false; return self end
  function v:delete() self.deleted = true end
  function v:windowCallback(fn) self.winCallback = fn; return self end
  function v:bringToFront() return self end
  function v:hswindow() return { focus = function() end } end
  function v:evaluateJavaScript(script) table.insert(self.js, script) end
  table.insert(webviews, v)
  return v
end

local itermApp = { bundleID = function() return "com.googlecode.iterm2" end, activate = function() end }
local itermWindow = {
  id = function() return 42 end,
  application = function() return itermApp end,
  frame = function() return { x = 100, y = 200, w = 720, h = 420 } end,
  focus = function() itermFocused = true; front = "com.googlecode.iterm2" end,
}

local jsonFiles = {}
hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  canvas = {
    windowLevels = { overlay = 102 },
    new = function(frame)
      local c = setmetatable({ canvasFrame = frame, elements = {} }, Canvas)
      table.insert(created, c)
      return c
    end,
  },
  webview = {
    new = newWebview,
    usercontent = { new = function(name)
      local c = { name = name }
      function c:setCallback(fn) self.callback = fn; return self end
      table.insert(contents, c)
      return c
    end },
  },
  timer = {
    secondsSinceEpoch = function() return T end,
    doAfter = function(delay, fn)
      local t = { at = T + delay, fn = fn }
      function t:stop() self.stopped = true end
      table.insert(timers, t)
      return t
    end,
  },
  task = { new = function(path, cb, a3, a4)
    local t = { args = type(a3) == "function" and a4 or a3, cb = cb }
    function t:start() return self end
    function t:isRunning() return false end
    function t:setInput() end
    function t:terminate() end
    table.insert(tasks, t)
    return t
  end },
  hotkey = { new = function() return { enable = function() end, disable = function() end, delete = function() end } end },
  eventtap = {
    new = function(types, fn)
      local t = { types = types, fn = fn, running = false }
      function t:start() self.running = true; return self end
      function t:stop() self.running = false; return self end
      table.insert(TAPS, t)
      return t
    end,
    event = { types = { leftMouseDown = 1 }, properties = {} },
  },
  window = {
    focusedWindow = function() return itermFocused and itermWindow or nil end,
    filter = {
      new = function() return { subscribe = function(_, ev, fn) subs[ev] = fn end, unsubscribeAll = function() end } end,
      windowFocused = "focused", windowUnfocused = "unfocused",
    },
  },
  application = {
    get = function() return nil end,
    frontmostApplication = function() return front and { bundleID = function() return front end } or nil end,
  },
  pathwatcher = { new = function() return { start = function(self) return self end, stop = function() end } end },
  alert = { show = function() end },
  screen = { mainScreen = function() return { frame = function() return { x = 0, y = 0, w = 1440, h = 900 } end } end },
  json = {
    read = function(p) return jsonFiles[p] end, write = function() return true end,
    decode = function(text) return text:find('"ok": true', 1, true) and { ok = true } or nil end,
    encode = function(t)
      local function ser(v)
        if type(v) == "table" then
          local parts = {}
          for k, x in pairs(v) do table.insert(parts, string.format("%q", tostring(k)) .. ":" .. ser(x)) end
          table.sort(parts)
          return "{" .. table.concat(parts, ",") .. "}"
        elseif type(v) == "string" then return string.format("%q", v)
        else return tostring(v) end
      end
      return ser(t)
    end,
  },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
controller._testGlassPin(false) -- 钉另由 test_glass_ui 管; 这里只数卡片
controller._testUx14SetDiagPath(os.tmpname())
local STATE_PATH = root .. "/runtime/iterm_state.json"
local ANCHORS_PATH = root .. "/runtime/anchors.json"
jsonFiles[STATE_PATH] = { session_id = "S", grid = { cols = 80, rows = 20 } }
local function A(id, row, quote, note)
  return { id = id, quote = quote, note = note,
    coord = { start = { col = 8, visible_row = row }, ["end"] = { col = 24, visible_row = row } },
    selection_spans = { version = 1, window_size = { w = 720, h = 420 },
      rows = { { visible_row = row, x = 100, w = 144, source = "AXBoundsForRange" } } } }
end
jsonFiles[ANCHORS_PATH] = { S = { A("a1", 5, "引文一 <b>", "批注一\n第二行"), A("a2", 9, "引文二", "批注二") } }

local function settle(dt) runTimers(T + (dt or 0.2)) end
local function hl(id)
  for i = #created, 1, -1 do
    local c = created[i]
    if not c.deleted and c.cb and c.elements[1] and c.elements[1].id:match("^hit%-" .. id .. "%-") then return c end
  end
end
local function paperCards()
  local n = 0
  for _, c in ipairs(created) do if not c.deleted and c:el("minimize") then n = n + 1 end end
  return n
end
local function deletes() local n = 0; for _, t in ipairs(tasks) do if t.args and t.args[2] == "delete" then n = n + 1 end end; return n end

assert(controller.start())
settle()
assert(#webviews == 0, "没展开不建 webview")

-- ① 点高亮 → 玻璃卡出现; 窗体参数: 透明/无系统阴影/不收键盘/nonactivating/overlay 层
local _c = hl("a1"); _c.cb(_c, "mouseDown")
settle()
assert(#webviews == 1 and paperCards() == 0, "走玻璃卡不走纸卡")
local v = webviews[1]
assert(v.visible and v.calls.transparent == true and v.calls.shadow == false and v.calls.allowTextEntry == false)
assert(v.calls.windowStyle[1] == "borderless" and v.calls.windowStyle[2] == "nonactivating")
assert(v.calls.level == 102)
-- 尺寸: 290 卡 + 四周 8px; 首帧高度用估计值 96
assert(v.rect.w == 306 and v.rect.h == 96 + 16, v.rect.w .. "x" .. v.rect.h)
-- 内容: 引文「」+ 正文; 注入安全(</ 不得原样出现在脚本里)
assert(v.htmlText:find("\\u300c", 1, true) and v.htmlText:find("bianqianCard", 1, true))
assert(not v.htmlText:find("<b>", 1, true), "引文里的尖括号必须被转义")
assert(v.htmlText:find("rgba(255,255,255,0.78)", 1, true) and v.htmlText:find("rgba(40,40,52,0.72)", 1, true))
assert(v.htmlText:find("left:8px;top:8px", 1, true), "卡片落在 8px 阴影位里")
-- 用户 12/10 真机: 点卡身不收卡——只有 − 钮发 collapse; 卡身/正文上不许挂 collapse
do
  local js = v.htmlText:match("<script>(.-)</script>") or ""
  local n = select(2, js:gsub('post%(%{action: "collapse"%}%)', ""))
  assert(n == 1, "collapse 只能有 − 钮一处, 实得 " .. n)
  assert(js:find('getElementById("min").addEventListener("click"', 1, true), "− 钮收卡")
  assert(not js:find('card.addEventListener("click"', 1, true), "卡身点击不收卡")
end
-- 深色高光(用户 12/09 定值, 减半档)取自共用表
local GD = controller._testGlassDark()
assert(GD.hiTop == 0.14 and GD.sheen == 0.07, "用户 定值")
assert(v.htmlText:find("--hi-top:rgba(255,255,255,0.14)", 1, true), "卡片深色 hi-top")
assert(v.htmlText:find("rgba(255,255,255,0.07) 0%", 1, true), "卡片深色 sheen")
assert(not v.htmlText:find("rgba(255,255,255,0.28)", 1, true) and not v.htmlText:find("rgba(255,255,255,.14) 0%", 1, true), "旧值清零")
local msg = contents[1].callback
local function send(body) msg({ body = body }) end

-- ② 高度自适应: 页面回报真高 → 重排, 窗高 = 真高 + 16; 同值不再刷
send({ action = "size", h = 140 })
settle()
assert(v.rect.h == 156, "按真高重排 " .. v.rect.h)
local loads = v.loads
send({ action = "size", h = 140 })
settle()
assert(v.loads == loads, "内容没变不重载页面")
send({ action = "size", h = 9999 })
settle()
assert(v.rect.h == 360 + 16, "封顶 360")
send({ action = "size", h = 140 })
settle()

-- ③ 两步删除: 第一下变"删除？"(JS setArmed(true)), 不删; 3s 不点复原; 再点两下才删
send({ action = "touch" })
send({ action = "delete" })
assert(deletes() == 0 and v.js[#v.js]:find("setArmed((true)", 1, true) or v.js[#v.js]:find("setArmed", 1, true))
assert(v.js[#v.js]:find("true", 1, true), "武装")
runTimers(T + 3.1)
assert(v.js[#v.js]:find("setArmed", 1, true) and v.js[#v.js]:find("false", 1, true), "3s 超时复原")
send({ action = "delete" })
send({ action = "delete" })
assert(deletes() == 1, "两下才删")
-- 删除成功 → 收起; 卡只藏不删
tasks[#tasks].cb(0, '{"ok": true}', "")
settle()
assert(not v.visible and not v.deleted, "收起=藏, webview 复用")

-- ④ 单窗复用 + 同时只开一张: 开 a1 再开 a2 → a1 自动收起, 仍是同一个 webview, 页面换内容
local _c = hl("a1"); _c.cb(_c, "mouseDown")
settle()
assert(v.visible and (controller._testExpanded().a1 == true))
local loadsBefore = v.loads
-- 同源证明: 改共用表 → 换内容重载的卡片跟着变
local GD2 = controller._testGlassDark()
local h0, s0 = GD2.hiTop, GD2.sheen
GD2.hiTop, GD2.sheen = 0.2, 0.1
local _c = hl("a2"); _c.cb(_c, "mouseDown")
settle()
assert(#webviews == 1 and v.visible, "同一个 webview")
assert((controller._testExpanded().a2 == true) and not (controller._testExpanded().a1 == true), "开新的收旧的")
assert(v.loads == loadsBefore + 1 and v.htmlText:find("引文二", 1, true), "换内容")
assert(v.htmlText:find("--hi-top:rgba(255,255,255,0.2)", 1, true) and v.htmlText:find("rgba(255,255,255,0.1) 0%", 1, true), "卡片取共用表")
GD2.hiTop, GD2.sheen = h0, s0

-- ⑤ 收起钮 / 点卡片 → 收起; 消息带 touch 记本方点击(焦点抖动不清屏)
send({ action = "touch" })
itermFocused, front = false, "org.hammerspoon.Hammerspoon"
subs.unfocused()
send({ action = "collapse" })
settle()
assert(not v.visible, "收起")
assert(hl("a1") and hl("a2"), "本方点击引起的焦点抖动不清高亮")
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()

-- ⑤b 单独的 touch(没有后续 collapse/delete)也要记本方点击: 抖动不清屏
hl("a1").cb(hl("a1"), "mouseDown")
settle()
assert(v.visible)
runTimers(T + 2) -- 拉开与"点高亮展开"那次本方点击的距离, 只让 touch 起作用
send({ action = "touch" })
itermFocused, front = false, "org.hammerspoon.Hammerspoon"
subs.unfocused()
settle(0.6) -- 超过 UX#14 两拍缓冲, 不是本方点击的话此时早清了
assert(v.visible and hl("a1"), "touch 即本方点击: 卡与高亮都在")
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()
send({ action = "collapse" })
settle()

-- ⑥ 收起后迟到的消息不生效(卡没人认领)
local nd = deletes()
send({ action = "delete" }); send({ action = "delete" })
assert(deletes() == nd, "藏起来的卡不接删除")

-- ⑦ 菜单展开同样只开一张
controller._testToggleHighlight("a1")
settle()
assert((controller._testExpanded().a1 == true))
controller._testToggleHighlight("a2")
settle()
assert((controller._testExpanded().a2 == true) and not (controller._testExpanded().a1 == true))
controller._testToggleHighlight("a2")
settle()

-- ⑨ 输入窗开着时与之相交的卡/钉不画(层级案 A 同口径)
hl("a1").cb(hl("a1"), "mouseDown")
settle()
assert(v.visible)
local cv = { x = v.rect.x + 8, y = v.rect.y + 8, w = 290 }
local promptDone = {}
controller._testShowNotePrompt("q", { x = cv.x, y = cv.y - 13, w = 290, h = 1 }, nil, function(b) table.insert(promptDone, b) end)
controller.refresh()
settle()
assert(not v.visible, "被输入窗盖住的玻璃卡不画")
contents[#contents].callback({ body = { action = "cancel" } })
controller.refresh()
settle()
assert(v.visible, "输入窗关了卡回来")
send({ action = "collapse" })
settle()
-- 钉
controller._testGlassPin(true)
controller.refresh()
settle()
local pinC
for i = #created, 1, -1 do local c = created[i]; if not c.deleted and c.elements[1] and c.elements[1].id == "pin-a1" then pinC = c; break end end
assert(pinC, "钉画出来了")
local pr = pinC.canvasFrame
local rowF = hl("a1").canvasFrame
local rowBottom = rowF.y + rowF.h
assert(pr.y + pr.h > rowBottom, "钉比行高, 下沿探出行外")
-- 胶囊顶 = 行底: 只压钉的下沿, 不压高亮行(行被压整条锚就不画, 测不出钉自己的避让)
controller._testShowNotePrompt("q", { x = pr.x + 15 - 1, y = rowBottom - 13, w = 2, h = 1 }, nil, function() end)
assert(controller._testHiddenByNotePrompt(rowF) == false and controller._testHiddenByNotePrompt(pr) == true)
controller.refresh()
settle()
local pinAlive = false
for _, c in ipairs(created) do if not c.deleted and c.elements[1] and c.elements[1].id == "pin-a1" then pinAlive = true end end
assert(not pinAlive, "被输入窗盖住的钉不画")
assert(hl("a1"), "高亮行照画")
contents[#contents].callback({ body = { action = "cancel" } })
settle()
controller._testGlassPin(false)
controller.refresh()
settle()

-- ⑩ 四期: 点卡外任意处收卡, 点击放行不吞; 卡/高亮/钉是豁免区; 卡收起即拆监听
assert(controller._testCardDismissTap() == nil, "没卡不挂监听")
hl("a1").cb(hl("a1"), "mouseDown")
settle()
local dtap = controller._testCardDismissTap()
assert(dtap and dtap.running and dtap.types[1] == 1, "卡开着: 只听 leftMouseDown")
local function clickAt(x, y) return dtap.fn({ location = function() return { x = x, y = y } end }) end
-- 豁免区: 卡片窗内(含 8px 阴影位) / 高亮行
assert(clickAt(v.rect.x + 2, v.rect.y + 2) == false and (controller._testExpanded().a1 == true), "点卡阴影位不收")
local hf = hl("a1").canvasFrame
assert(clickAt(hf.x + 1, hf.y + 1) == false and (controller._testExpanded().a1 == true), "点高亮交给高亮自己")
-- 卡外: 收卡, 点击放行
assert(clickAt(5, 5) == false, "放行不吞")
settle()
assert(not (controller._testExpanded().a1 == true) and not v.visible, "点卡外收起")
assert(controller._testCardDismissTap() == nil and not dtap.running, "卡收起即拆监听")
-- 输入窗开着时让给输入窗
hl("a1").cb(hl("a1"), "mouseDown")
settle()
dtap = controller._testCardDismissTap()
controller._testShowNotePrompt("q", { x = 900, y = 600, w = 10, h = 10 }, nil, function() end)
assert(dtap.fn({ location = function() return { x = 5, y = 5 } end }) == false and (controller._testExpanded().a1 == true),
  "输入窗开着: 不抢点外")
contents[#contents].callback({ body = { action = "cancel" } })
controller.refresh()
settle()
send({ action = "collapse" })
settle()

-- ⑧ webview 不可用 → 退回 canvas 纸卡(新起一个 controller 实例)
webviewMode = "throws"
package.loaded = package.loaded or {}
local c2 = dofile(root .. "/overlay_controller.lua")
c2._testGlassPin(false)
assert(c2.start())
settle()
local function hl2() for i = #created, 1, -1 do local c = created[i]; if not c.deleted and c.cb and c.elements[1] and c.elements[1].id:match("^hit%-a1%-") then return c end end end
local pc0 = paperCards()
local _c2 = hl2(); _c2.cb(_c2, "mouseDown")
settle()
assert(paperCards() == pc0 + 1, "退回纸卡")
c2.stop()

local function spaceOk(b, pinned)
  -- v1.1.2: 必须是数值位掩码(真 HS 的 webview:behavior 只收 number); 1/16/256 = NSWindowCollectionBehavior
  if math.type(b) ~= "integer" then return false end
  return b & 1 ~= 0 and b & 256 ~= 0 and (not pinned or b & 16 ~= 0)
end
-- v1.1.1 Space 滑屏案: 玻璃卡跟到每个 Space(含全屏), 贴字不随 Space 切换飘; level 不动
for _, w in ipairs(webviews) do
  local card = w.calls.windowStyle and w.calls.windowStyle[2] == "nonactivating"
  assert(spaceOk(w.calls.behavior, card), card and "玻璃卡 Space 登记(含 stationary)" or "输入胶囊 Space 登记")
end
for _, c in ipairs(created) do assert(spaceOk(c.beh, true), "高亮/钉 canvas Space 登记") end
print("glass-ui note card ok")
