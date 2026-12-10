-- UX#13 便签卡: 收起与删除分家。"−" 收起不丢内容; 删除两步确认(3 秒胶囊); 尺寸不跳; 悬停说明双语。
-- 纯内存 mock, 不进活 HS。
-- —— 2026-12-02

local T = 1000.0
local timers, tasks, created = {}, {}, {}

local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating", "show", "hide" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:behavior(b) self.beh = b; return self end -- v1.1.1 记 Space 登记
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:mouseCallback(cb) self.cb = cb; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:topLeft(p) self.canvasFrame = { x = p.x, y = p.y, w = self.canvasFrame.w, h = self.canvasFrame.h }; return self end
function Canvas:elementAttribute(i, key, value)
  self.attrWrites = (self.attrWrites or 0) + 1
  self.elements[i][key] = value
  return self
end
function Canvas:click(id) self.cb(self, "mouseDown", id) end
function Canvas:hover(id, on) self.cb(self, on and "mouseEnter" or "mouseExit", id) end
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
  task = { new = function(path, cb, args)
    local t = { args = args, cb = cb }
    function t:start() return self end
    function t:isRunning() return false end
    table.insert(tasks, t)
    return t
  end },
  window = { focusedWindow = function() return nil end },
  alert = { show = function() end },
  json = { read = function() return nil end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")

local FRAME = { x = 100, y = 200, w = 720, h = 420 }
local STATE = { session_id = "S", grid = { cols = 80, rows = 20 } }
local ANCHORS = { {
  id = "a1", quote = "引文", note = "批注内容",
  coord = { start = { col = 8, visible_row = 5 }, ["end"] = { col = 24, visible_row = 5 } },
  selection_spans = { version = 1, window_size = { w = 720, h = 420 },
    rows = { { visible_row = 5, x = 100, w = 144, source = "AXBoundsForRange" } } },
} }

local function card()
  for i = #created, 1, -1 do
    local c = created[i]
    if not c.deleted and c:el("minimize") then return c end
  end
end
local function render(expanded)
  assert(controller._testRender(FRAME, STATE, ANCHORS, expanded))
  return card()
end
local function deletes()
  local n = 0
  for _, t in ipairs(tasks) do if t.args[1]:find("bianqian") and t.args[2] == "delete" then n = n + 1 end end
  return n
end
local function same(a, b) return a.x == b.x and a.y == b.y and a.w == b.w and a.h == b.h end

-- ① 外观: 右上角是中性 "−"(不是红), 右下角是描边垃圾桶(不是实心红); 两角分开
local c = render({ a1 = true })
local mini, del = c:el("minimize"), c:el("delete")
assert(c:el("minimizeLabel").text == "−")
assert(mini.fillColor.hex ~= "#B94A48", "收起不许用删除红")
assert(c:el("deleteLabel").text == "🗑" and del.fillColor.hex ~= "#B94A48", "删除初始不是实心红")
assert(mini.frame.y < 20 and del.frame.y > c.canvasFrame.h - 40, "收起在右上, 删除在右下")

-- ② 收起: 不发 delete, 内容不丢, 再展开原样
c:click("minimize")
assert(controller._testExpanded().a1 ~= true and deletes() == 0, "收起不删")
c = render(nil)
assert(card() == nil or card().deleted, "收起后没有卡片")
c = render({ a1 = true })
assert(c:el("content").text:find("批注内容", 1, true), "再展开原样")

-- ③ 删除两步: 第一次只变胶囊, 不删; 胶囊与原态同框同尺寸, 卡片/正文区不跳
local cardFrame0 = c.canvasFrame
local contentFrame0 = c:el("content").frame
local deleteFrame0 = c:el("delete").frame
c:click("delete")
assert(deletes() == 0, "第一次点不删")
assert(c:el("delete").fillColor.hex == "#B94A48" and c:el("deleteLabel").text == "Delete?", "原地变红色胶囊")
assert(c:el("hint").text == "Click again to delete")
assert(same(c.canvasFrame, cardFrame0) and same(c:el("content").frame, contentFrame0)
  and same(c:el("delete").frame, deleteFrame0), "胶囊不引起尺寸跳动")
-- 胶囊态下鼠标划过两个按钮: "再点一次删除"不被悬停说明盖掉
c:hover("minimize", true)
c:hover("minimize", false)
assert(c:el("hint").text == "Click again to delete", "胶囊态说明不被覆盖")
-- 胶囊态下重画(tracker 判决/刷新)依旧是胶囊
c = render({ a1 = true })
assert(c:el("deleteLabel").text == "Delete?" and same(c:el("delete").frame, deleteFrame0))
-- 3 秒内第二次点才删
c:click("delete")
assert(deletes() == 1, "第二次点才删")

-- ④ 超时复原: 3 秒没再点 → 变回垃圾桶; 之后再点又只算第一次
c = render({ a1 = true })
c:click("delete")
runTimers(T + 3.1)
assert(c:el("deleteLabel").text == "🗑" and c:el("delete").fillColor.hex ~= "#B94A48", "超时复原")
assert(c:el("hint").text == "")
assert(same(c:el("delete").frame, deleteFrame0), "复原也不跳")
local before = deletes()
c:click("delete")
assert(deletes() == before, "复原后再点只算第一次")
-- 点收起会撤销待删
c:click("minimize")
c = render({ a1 = true })
assert(c:el("deleteLabel").text == "🗑", "收起即撤销待删")

-- ⑤ 悬停说明(双语走 strings)
c:hover("minimize", true)
assert(c:el("hint").text == "Collapse (the note stays)")
c:hover("minimize", false)
assert(c:el("hint").text == "")
c:hover("delete", true)
assert(c:el("hint").text == "Delete this note")
c:hover("delete", false)

-- ⑥ 点卡片正文 = 收起(零回归)
c:click("toggle")
assert(controller._testExpanded().a1 ~= true and deletes() == before)

local function spaceOk(b, pinned)
  -- v1.1.2: 必须是数值位掩码(真 HS 的 webview:behavior 只收 number); 1/16/256 = NSWindowCollectionBehavior
  if math.type(b) ~= "integer" then return false end
  return b & 1 ~= 0 and b & 256 ~= 0 and (not pinned or b & 16 ~= 0)
end
-- v1.1.1: 纸卡/高亮 canvas 全部跟到全屏 Space
assert(#created > 0)
for _, c in ipairs(created) do assert(spaceOk(c.beh, true), "纸卡/高亮 Space 登记") end
print("UX#13 note card buttons ok")
