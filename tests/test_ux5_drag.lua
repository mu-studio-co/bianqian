-- UX#5 eventtap contract: plain drag is replayed as Option-drag, only a
-- verified changed selection arms Enter, and every cancellation path leaves
-- ordinary keyboard semantics untouched.

local now = 100
local timers = {}
local posted = {}
local triggered = 0
local pasteCount = 0
local pasteText = ""
local alerts = {}
local readAllCalls = 0

local Timer = {}
Timer.__index = Timer
function Timer:stop() self.stopped = true end

local Event = {}
Event.__index = Event
function Event:getType() return self.kind end
function Event:location() return self.point end
function Event:getFlags() return self.flags or {} end
function Event:getKeyCode() return self.keyCode end
function Event:getProperty(key) return (self.properties or {})[key] or 0 end
function Event:setProperty(key, value)
  self.properties = self.properties or {}
  self.properties[key] = value
  return self
end
function Event:post()
  table.insert(posted, self)
  return self
end

local types = {
  leftMouseDown = 1,
  leftMouseDragged = 2,
  leftMouseUp = 3,
  keyDown = 4,
  keyUp = 5,
}
local properties = {
  eventSourceUserData = 10,
  mouseEventClickState = 11,
  mouseEventWindowUnderMousePointer = 12,
}

local app = { bundleID = function() return "com.googlecode.iterm2" end }
local window = {
  id = function() return 42 end,
  application = function() return app end,
  frame = function() return { x = 0, y = 0, w = 800, h = 600 } end,
}

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = { read = function() return nil end },
  alert = { show = function(text) table.insert(alerts, tostring(text)) end },
  pasteboard = {
    changeCount = function() return pasteCount end,
    getContents = function() return pasteText end,
    readAllData = function() readAllCalls = readAllCalls + 1; return { ["public.utf8-plain-text"] = pasteText } end,
  },
  window = {
    focusedWindow = function() return window end,
    -- 99 = 别的 app 真窗口盖在 iTerm 上; 77 = 我们自己的锚点 canvas(认不出)
    get = function(id)
      if id == 99 then
        return { application = function()
          return { bundleID = function() return "com.apple.Notes" end }
        end }
      end
      return nil
    end,
  },
  timer = {
    secondsSinceEpoch = function() return now end,
    doAfter = function(delay, callback)
      local timer = setmetatable({ delay = delay, callback = callback }, Timer)
      table.insert(timers, timer)
      return timer
    end,
  },
  eventtap = {
    event = {
      types = types,
      properties = properties,
      newMouseEvent = function(kind, point, modifiers)
        return setmetatable({
          kind = kind,
          point = { x = point.x, y = point.y },
          modifiers = modifiers,
          properties = {},
        }, Event)
      end,
    },
  },
}

local function event(kind, x, y, flags, keyCode, windowId)
  return setmetatable({
    kind = kind,
    point = { x = x or 0, y = y or 0 },
    flags = flags or {},
    keyCode = keyCode,
    properties = {
      [properties.eventSourceUserData] = 0,
      [properties.mouseEventClickState] = 1,
      [properties.mouseEventWindowUnderMousePointer] = windowId or 42,
    },
  }, Event)
end

local function runTimer(delay)
  for _, timer in ipairs(timers) do
    if not timer.ran and not timer.stopped and timer.delay == delay then
      timer.ran = true
      timer.callback()
      return true
    end
  end
  return false
end

local function hasModifier(modifiers, wanted)
  for _, value in ipairs(modifiers or {}) do
    if value == wanted then return true end
  end
  return false
end

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")

local evidence = { location = 0, length = 0 }
controller._testUx5SetEvidenceProvider(function() return evidence end)
controller._testUx5SetTrigger(function() triggered = triggered + 1 end)

-- A plain drag is buffered, then replayed entirely with Option.
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100)) == true)
assert(#posted == 0)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 112, 100)) == true)
assert(#posted == 2)
assert(posted[1].kind == types.leftMouseDown)
assert(posted[2].kind == types.leftMouseDragged)
assert(hasModifier(posted[1].modifiers, "alt"))
assert(hasModifier(posted[2].modifiers, "alt"))
evidence = { location = 7, length = 5 }
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 112, 100)) == true)
assert(posted[3].kind == types.leftMouseUp)
assert(hasModifier(posted[3].modifiers, "alt"))
assert(runTimer(0.06))
assert(controller._testUx5State().confirmArmed == true)
assert(controller._testUx5State().last.detail == "ax")

-- Any ordinary key cancels and passes through; a later Enter is untouched.
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 0)) == false)
assert(controller._testUx5State().confirmArmed == false)
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 36)) == false)

-- Re-arm: Enter down/up are both consumed and trigger the shared add path.
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 200, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 215, 100)) == true)
evidence = { location = 20, length = 4 }
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 215, 100)) == true)
assert(runTimer(0.06))
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 36)) == true)
assert(runTimer(0))
assert(triggered == 1)
assert(controller._testUx5HandleEvent(event(types.keyUp, 0, 0, {}, 36)) == true)

-- A modified Enter is not hijacked.
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 300, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 315, 100)) == true)
evidence = { location = 30, length = 4 }
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 315, 100)) == true)
assert(runTimer(0.06))
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, { shift = true }, 36)) == false)
assert(triggered == 1)

-- Timeout and Esc both cancel cleanly; neither can create a note.
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 400, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 415, 100)) == true)
evidence = { location = 40, length = 4 }
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 415, 100)) == true)
assert(runTimer(0.06))
now = 104
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 36)) == false)
assert(triggered == 1)

now = 105
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 500, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 515, 100)) == true)
evidence = { location = 50, length = 4 }
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 515, 100)) == true)
assert(runTimer(0.06))
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 53)) == true)
assert(controller._testUx5HandleEvent(event(types.keyUp, 0, 0, {}, 53)) == true)
assert(triggered == 1)

-- A simple click is replayed without Option; existing Option gestures and
-- events over another window remain fully native.
local beforeClick = #posted
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 600, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 600, 100)) == true)
assert(#posted == beforeClick + 2)
assert(not hasModifier(posted[#posted - 1].modifiers, "alt"))
assert(not hasModifier(posted[#posted].modifiers, "alt"))
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 600, 100, { alt = true })
) == false)
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 600, 100, {}, nil, 99)
) == false)

-- AX must prove that the range changed. A drag whose evidence never changes
-- retries briefly, then leaves Enter completely alone.
evidence = { location = 70, length = 4 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 700, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 715, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 715, 100)) == true)
assert(runTimer(0.06))
for _ = 1, 5 do assert(runTimer(0.04)) end
assert(controller._testUx5State().confirmArmed == false)
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 36)) == false)
assert(triggered == 1)

-- iTerm's copy-on-select is an independent proof when AX does not expose the
-- terminal selection. Only changeCount/non-empty are observed; text is not
-- retained by the controller.
evidence = { location = 80, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 720, 100)) == true)
assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 740, 100)) == true)
pasteCount = pasteCount + 1
pasteText = "clipboard selection"
assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 740, 100)) == true)
assert(runTimer(0.06))
assert(controller._testUx5State().confirmArmed == true)
assert(controller._testUx5State().last.detail == "pasteboard")
assert(controller._testUx5HandleEvent(event(types.keyDown, 0, 0, {}, 36)) == true)
assert(runTimer(0))
assert(triggered == 2)
assert(controller._testUx5HandleEvent(event(types.keyUp, 0, 0, {}, 36)) == true)

-- Each mouse-down early-exit records its own reason for diagnostics;
-- buffered path records a success beat too. Behavior itself is unchanged.
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 800, 100)) == true)
assert(controller._testUx5State().last.stage == "mouse-down-buffered")
controller._testUx5HandleEvent(event(types.leftMouseUp, 800, 100))

local savedFocused = hs.window.focusedWindow
hs.window.focusedWindow = function() return nil end
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 10, 10)) == false)
assert(controller._testUx5State().last.stage == "mouse-down-rejected")
assert(controller._testUx5State().last.detail == "no-frontmost-iterm")
hs.window.focusedWindow = savedFocused

-- 指针下是别的窗口且落在 iTerm frame 外 → 拒, detail 带双方 id 与坐标。
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 900, 700, {}, nil, 99)
) == false)
assert(controller._testUx5State().last.stage == "mouse-down-rejected")
assert(controller._testUx5State().last.detail:match("^window%-id%-mismatch"))
assert(controller._testUx5State().last.detail:find("event=99", 1, true))
assert(controller._testUx5State().last.detail:find("expected=42", 1, true))

-- 2026-11-30 用户现场案: 锚点 canvas 盖在 iTerm 上, 窗口服务器报 canvas 的
-- id(77, hs.window 认不出), 指针在 iTerm frame 内 → 几何判定放行, 正常缓冲。
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 10, 10, {}, nil, 77)
) == true)
assert(controller._testUx5State().last.stage == "mouse-down-buffered")
controller._testUx5HandleEvent(event(types.leftMouseUp, 10, 10, {}, nil, 77))

-- 别的 app 的真窗口盖在 iTerm frame 内(99=Notes) → 仍拒, 保持原生。
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 10, 10, {}, nil, 99)
) == false)
assert(controller._testUx5State().last.detail:find("event=99", 1, true))

local doubleClick = event(types.leftMouseDown, 10, 10)
doubleClick.properties[properties.mouseEventClickState] = 2
assert(controller._testUx5HandleEvent(doubleClick) == false)
assert(controller._testUx5State().last.stage == "mouse-down-rejected")
assert(controller._testUx5State().last.detail == "not-single-click")

assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 10, 10, { shift = true })
) == false)
assert(controller._testUx5State().last.stage == "mouse-down-rejected")
assert(controller._testUx5State().last.detail == "modifier-present")

controller._testUx5SetEvidenceProvider(function() return nil end)
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 10, 10)) == false)
assert(controller._testUx5State().last.stage == "mouse-down-rejected")
assert(controller._testUx5State().last.detail == "ax-evidence-nil")
controller._testUx5SetEvidenceProvider(function() return evidence end)

-- rev D fail-open contract: an early-rejected mouse-down must not swallow the
-- following mouse-up either. The click passes through intact, no replay queued.
local beforeReject = #posted
assert(controller._testUx5HandleEvent(
  event(types.leftMouseDown, 900, 100, { shift = true })
) == false)
assert(controller._testUx5HandleEvent(
  event(types.leftMouseUp, 900, 100, { shift = true })
) == false)
assert(#posted == beforeReject)

-- 规格: 划拉确认窗无显式 cue(评审二审裁定 / 用户 11-30 亲点砍掉中央 alert)。
-- 上面已多次 confirm-armed, 任何一次都不许弹 alert。
for _, text in ipairs(alerts) do
  assert(not text:find("建签", 1, true), "drag confirm must not show a cue: " .. text)
end

-- UX#12: 只在"真划拉"(过拖拽阈值)那一刻快照剪贴板; 单击 / 带修饰键(⌥ 划拉=她主动复制)都不快照
do
  local calls0 = readAllCalls
  assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 300, 300)) == true)
  assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 300, 300)) == true)
  assert(readAllCalls == calls0, "单击不读剪贴板")
  assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 300, 300, { alt = true })) == false)
  assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 400, 300, { alt = true })) == false)
  assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 400, 300, { alt = true })) == false)
  assert(readAllCalls == calls0, "⌥ 划拉不快照: 当她主动复制, 永不归还")
  -- 真划拉 + iTerm 选中即复制
  evidence = { location = 0, length = 0 }
  local count0 = pasteCount
  assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 200)) == true)
  assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 500, 200)) == true)
  assert(readAllCalls == calls0 + 1, "过阈值那一刻快照一次")
  assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 600, 200)) == true)
  assert(readAllCalls == calls0 + 1, "只快照一次")
  pasteCount = pasteCount + 1 -- copy-on-select
  assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 600, 200)) == true)
  evidence = { location = 10, length = 5 }
  assert(runTimer(0.06))
  local clip = controller._testUx5State().clip
  assert(clip and clip.count == count0 and clip.after == count0 + 1, "记下自动复制那一下")
  -- 自动复制晚到: 记账时还没变, 0.25s 内恰好多一次 → 补记
  controller._testUx5Reset()
end
controller._testUx5SetEvidenceProvider(function() return evidence end)
controller._testUx5SetTrigger(function() triggered = triggered + 1 end)
do
  evidence = { location = 0, length = 0 }
  local count0 = pasteCount
  assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 260)) == true)
  assert(controller._testUx5HandleEvent(event(types.leftMouseDragged, 500, 260)) == true)
  assert(controller._testUx5HandleEvent(event(types.leftMouseUp, 500, 260)) == true)
  evidence = { location = 10, length = 5 }
  assert(runTimer(0.06))
  assert(controller._testUx5State().clip.after == count0, "此刻还没自动复制")
  pasteCount = pasteCount + 1
  assert(runTimer(0.25))
  while runTimer(0.25) do end -- 上一段划拉留下的 0.25s 定时器也跑掉
  assert(controller._testUx5State().clip.after == count0 + 1, "晚到的自动复制补记")
end

controller._testUx5Reset()
print("UX#5 drag-to-note contract ok")
