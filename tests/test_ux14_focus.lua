-- UX#14 点击焦点弹跳: 点本方 canvas 引起的焦点抖动不许清屏; 真点外面照清;
-- 建签流程里不还焦点(零 AX); 清屏诊断只有枚举和数字。
-- 纯内存 mock, 不进活 HS。
-- —— 2026-12-03

local T = 1000.0
local timers, tasks, created = {}, {}, {}
local subs = {}
local itermFocused = true
local front = "com.googlecode.iterm2"
local ax = { focus = 0, frame = 0 }
local hotkeysOn = 0

local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating", "show", "hide", "alpha" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:mouseCallback(cb) self.cb = cb; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:topLeft(p) self.canvasFrame = { x = p.x, y = p.y, w = self.canvasFrame.w, h = self.canvasFrame.h }; return self end
function Canvas:elementAttribute(i, key, value) self.elements[i][key] = value; return self end
function Canvas:click(id) self.cb(self, "mouseDown", id) end
function Canvas:el(id)
  for _, e in ipairs(self.elements) do if e.id == id then return e end end
end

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

local itermApp = { bundleID = function() return "com.googlecode.iterm2" end, activate = function() end }
local itermWindow = {
  id = function() return 42 end,
  application = function() return itermApp end,
  frame = function() ax.frame = ax.frame + 1; return { x = 100, y = 200, w = 720, h = 420 } end,
  focus = function() ax.focus = ax.focus + 1; itermFocused = true; front = "com.googlecode.iterm2" end,
}

local jsonFiles = {}
hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  canvas = {
    windowLevels = { overlay = 1 },
    new = function(frame)
      local c = setmetatable({ canvasFrame = frame, elements = {} }, Canvas)
      table.insert(created, c)
      return c
    end,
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
  hotkey = { new = function()
    return { enable = function() hotkeysOn = hotkeysOn + 1 end,
             disable = function() hotkeysOn = hotkeysOn - 1 end, delete = function() end }
  end },
  eventtap = {
    new = function() return { start = function(self) return self end, stop = function(self) return self end } end,
    event = { types = {}, properties = {} },
  },
  window = {
    focusedWindow = function() return itermFocused and itermWindow or nil end,
    filter = {
      new = function()
        return { subscribe = function(_, ev, fn) subs[ev] = fn end, unsubscribeAll = function() end }
      end,
      windowFocused = "focused", windowUnfocused = "unfocused",
    },
  },
  application = {
    get = function() return nil end,
    frontmostApplication = function()
      return front and { bundleID = function() return front end } or nil
    end,
  },
  pathwatcher = { new = function() return { start = function(self) return self end, stop = function() end } end },
  alert = { show = function() end },
  json = { read = function(p) return jsonFiles[p] end, write = function() return true end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
controller._testGlassPin(false) -- glass-ui 便签钉另由 test_glass_ui.lua 管, 这里保持一行一画布口径
local STATE_PATH = root .. "/runtime/iterm_state.json"
local ANCHORS_PATH = root .. "/runtime/anchors.json"
jsonFiles[STATE_PATH] = { session_id = "S", grid = { cols = 80, rows = 20 } }
jsonFiles[ANCHORS_PATH] = { S = { {
  id = "a1", quote = "引文", note = "批注内容",
  coord = { start = { col = 8, visible_row = 5 }, ["end"] = { col = 24, visible_row = 5 } },
  selection_spans = { version = 1, window_size = { w = 720, h = 420 },
    rows = { { visible_row = 5, x = 100, w = 144, source = "AXBoundsForRange" } } },
} } }

-- 诊断写到临时文件, 仓库 runtime 一个字节不碰
local diagPath = os.tmpname()
local function diagLines()
  local out = {}
  local f = io.open(diagPath, "r")
  if not f then return out end
  for l in f:lines() do if l ~= "" then table.insert(out, l) end end
  f:close()
  return out
end
controller._testUx14SetDiagPath(diagPath)

local function live(kind)
  local n = 0
  for _, c in ipairs(created) do
    if not c.deleted and ((kind == "card" and c:el("minimize")) or (kind == "hl" and not c:el("minimize"))) then n = n + 1 end
  end
  return n
end
local function card()
  for i = #created, 1, -1 do
    local c = created[i]
    if not c.deleted and c:el("minimize") then return c end
  end
end
local function highlight()
  for i = #created, 1, -1 do
    local c = created[i]
    if not c.deleted and not c:el("minimize") and c.cb then return c end
  end
end
local function deletes()
  local n = 0
  for _, t in ipairs(tasks) do if t.args and t.args[2] == "delete" then n = n + 1 end end
  return n
end
-- 本方 canvas 被点 → 焦点抖动: 前台变 HS、iTerm 不再是焦点窗, windowUnfocused 0.05s 后落定
local function jitter()
  itermFocused = false
  front = "org.hammerspoon.Hammerspoon"
  subs.unfocused()
end
local function settle(dt) runTimers(T + (dt or 0.2)) end

assert(controller.start())
settle()
assert(live("hl") == 1 and live("card") == 0, "起步: 一条高亮")

-- ① 单击高亮一次即开卡: 点击引起焦点抖动 + refresh 时 focusedWindow=nil, 不清, 照原窗画
local axFocus0 = ax.focus
highlight():click()
jitter()
settle()
assert(live("card") == 1 and live("hl") == 1, "一次点击即开卡, 高亮没蒸发")
assert(ax.focus == axFocus0 + 1 and itermFocused, "HS 抢了前台 → 焦点还给 iTerm")
assert(#diagLines() == 0, "本方点击不算清屏")

-- ② 两步删除: 第一下变胶囊不蒸发, 第二下删
T = T + 1
card():click("delete")
jitter()
settle()
assert(live("card") == 1 and card():el("deleteLabel").text ~= "🗑", "胶囊态不蒸发")
card():click("delete")
assert(deletes() == 1, "两次点击完成删除")

-- ③ 胶囊 3s 超时复原不受焦点抖动影响
T = T + 1
card():click("delete")
jitter()
settle(0.3)
itermFocused, front = false, "org.hammerspoon.Hammerspoon"
subs.unfocused() -- 超出 0.6s 之前又抖一下
settle(0.2)
runTimers(T + 3)
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()
assert(card() and card():el("deleteLabel").text == "🗑", "3s 超时照常复原")

-- ④ 真点外面: 前台换成别的 app → 照清, 记诊断
T = T + 5
itermFocused, front = false, "com.apple.Safari"
subs.unfocused()
settle()
assert(live("card") == 0 and live("hl") == 0, "点别的 app 照清")
local lines = diagLines()
assert(#lines == 1 and lines[1]:find('"path":"unfocus"', 1, true) and lines[1]:find('"front":"other"', 1, true), lines[1])
assert(not lines[1]:find("Safari", 1, true) and not lines[1]:find("引文", 1, true), "诊断只有枚举和数字")
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()
assert(live("card") == 1, "回来照原样")

-- ⑤ 点了 canvas 但 0.6s 内她切去别的 app: 照清(不是本方焦点抖动)
highlight():click()
itermFocused, front = false, "com.apple.Safari"
subs.unfocused()
settle()
assert(live("card") == 0 and live("hl") == 0, "点 canvas 后去了别的 app 照清")
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()

-- ⑥ 超过 0.6s 的抖动不再算本方点击: refresh 找不到焦点窗照清
highlight():click()
settle(1.0)
itermFocused, front = false, "org.hammerspoon.Hammerspoon"
local nDiag = #diagLines()
controller.refresh()
assert(live("hl") == 1, "前台过户中: 先缓一拍, 不立刻清")
settle(0.5) -- 两拍(0.15s×2)后仍无焦点窗 → 清
assert(live("hl") == 0, "超时不护")
assert(#diagLines() == nDiag + 1, "缓拍期间不记, 最终清屏记一笔")
assert(diagLines()[#diagLines()]:find('"path":"refresh"', 1, true) and diagLines()[#diagLines()]:find('"front":"hammerspoon"', 1, true))
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()

-- ⑥b 10e-fuse 旁证: 输入窗刚关, 前台已是 iTerm 但 focusedWindow 晚到一拍 → 不清不闪不记
T = T + 2
nDiag = #diagLines()
local hl0 = highlight()
itermFocused, front = false, "com.googlecode.iterm2"
controller.refresh()
T = T + 0.1
itermFocused = true -- 0.1s 后 AX 焦点窗就位
settle(0.3)
assert(live("hl") == 1 and not hl0.deleted, "缓一拍后照常画, 中途没清")
assert(#diagLines() == nDiag, "没清屏就不记")
-- 缓拍计数在找到窗后清零: 下一次过户照样有两拍
itermFocused = false
controller.refresh()
settle(0.2) -- 已过第一拍(0.15s)仍无窗: 第二拍还在, 说明计数清零过
assert(live("hl") == 1, "计数已清零, 新一轮仍有两拍")
itermFocused = true
settle(0.3)
-- 前台已是别的 app: 不缓拍, 当场清
nDiag = #diagLines()
itermFocused, front = false, "com.apple.Safari"
controller.refresh()
assert(live("hl") == 0 and #diagLines() == nDiag + 1, "别的 app 在前台: 当场清")
itermFocused, front = true, "com.googlecode.iterm2"
subs.focused()
settle()

-- ⑦ 建签流程里(hold/输入窗)点 canvas: 只保住画面, 不还焦点 → 对 iTerm 零 AX
local U = controller._testUx14()
-- 逐项钉: hold 单独 / dialogGuard 单独 / 两者同在(addHotkey 发 probe 后的真实态)
for _, flow in ipairs({ { hold = true }, { guard = true }, { hold = true, guard = true } }) do
  T = T + 2
  U.setFlow(flow)
  local focus0, frame0 = ax.focus, ax.frame
  highlight():click()
  jitter()
  settle()
  -- hold 期: 对 iTerm 一次 AX 都不许(refresh 也挂着); 只有 guard(流程刚收尾的 0.35s): 不还焦点即可
  assert(ax.focus == focus0 and (ax.frame == frame0 or not flow.hold),
    "流程期内点 canvas 零 AX(hold=" .. tostring(flow.hold) .. " guard=" .. tostring(flow.guard) .. "): focus +"
      .. (ax.focus - focus0) .. " frame +" .. (ax.frame - frame0))
  assert(live("hl") == 1, "流程期内不清屏")
  U.setFlow({})
  itermFocused, front = true, "com.googlecode.iterm2"
  subs.focused()
  settle()
end

print("UX#14 click focus ok")
