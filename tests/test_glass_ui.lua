-- glass-ui 一期 ③: 便签钉(canvas 近似) + 高亮 4px 圆角。纯内存 mock, 不进活 HS。
-- 钉 = 句尾 +4px 的 26px 玻璃圆钮, canvas 只比圆钮各大 2px(点击通透 > 阴影);
-- 点钉 = 点高亮; hover 放大 1.15 封顶 canvas; 深浅色跟系统外观。
-- —— 2026-12-09

local created = {}
NOW, TIMERS, MOUSE = 1000, {}, nil
local function advance(dt)
  NOW = NOW + dt
  for _, t in ipairs(TIMERS) do
    if not t.ran and not t.stopped and t.at <= NOW then t.ran = true; t.fn() end
  end
end
local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:behavior(b) self.beh = b; return self end -- v1.1.1 记 Space 登记
function Canvas:show(fade) self.visible = true; self.fadeIn = fade; return self end
function Canvas:hide(fade) self.visible = false; self.fadeOut = fade; return self end
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:mouseCallback(cb) self.callback = cb; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:topLeft(p) self.canvasFrame = { x = p.x, y = p.y, w = self.canvasFrame.w, h = self.canvasFrame.h }; return self end
function Canvas:elementAttribute(i, k, v) self.elements[i][k] = v; return self end
function Canvas:imageFromCanvas() return { saveToFile = function() return true end } end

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
  timer = { doAfter = function(delay, fn)
    local t = { at = NOW + delay, fn = fn }
    function t:stop() self.stopped = true end
    table.insert(TIMERS, t)
    return t
  end, secondsSinceEpoch = function() return NOW end },
  mouse = { absolutePosition = function() return MOUSE end },
  window = { focusedWindow = function() return nil end },
  alert = { show = function() end },
  json = { read = function() return nil end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
local frame = { x = 100, y = 200, w = 720, h = 420 }
local stateData = { session_id = "glass", grid = { cols = 80, rows = 20 } }
local function anchor(rows)
  return {
    id = "n1", quote = "q", note = "n",
    coord = { start = { col = 11, visible_row = 5 }, ["end"] = { col = 27, visible_row = 5 } }, -- UX#16: 与 AX 对账
    selection_spans = { version = 1, window_size = { w = 720, h = 420 }, rows = rows },
  }
end
local function live()
  local rows, pins = {}, {}
  for _, c in ipairs(created) do
    if not c.deleted then
      if c.elements[1] and c.elements[1].type == "circle" then table.insert(pins, c)
      elseif c.elements[1] and tostring(c.elements[1].id):match("^hit%-") then table.insert(rows, c) end
    end
  end
  return rows, pins
end

-- ① 单行: 一条高亮 + 一颗钉; 高亮 4px 圆角
local anchors = { anchor({ { visible_row = 5, x = 100, w = 144, source = "AXBoundsForRange" } }) }
assert(controller._testRender(frame, stateData, anchors, {}))
local rows, pins = live()
assert(#rows == 1 and #pins == 1, #rows .. "/" .. #pins)
local hl = rows[1].elements[2]
assert(hl.id == "highlight-n1-5" and hl.roundedRectRadii.xRadius == 4 and hl.roundedRectRadii.yRadius == 4)
local pin, rowF = pins[1], rows[1].canvasFrame
local cellH = rowF.h
assert(pin.canvasFrame.w == 30 and pin.canvasFrame.h == 30, "canvas 只比 26px 圆钮各大 2")
assert(pin.canvasFrame.x == 100 + 100 + 144 + 4 - 2, "句尾 +4px: " .. pin.canvasFrame.x)
assert(math.abs((pin.canvasFrame.y + 15) - (rowF.y + cellH / 2)) < 1e-9, "行内竖直居中")
local circle = pin.elements[1]
assert(circle.id == "pin-n1" and circle.radius == 13 and circle.center.x == 15)
assert(circle.fillColor.alpha == 0.78 and circle.strokeColor.alpha == 0.65 and circle.strokeWidth == 1, "浅色玻璃(无 hs.host = 浅)")
assert(circle.shadow.blurRadius == 2, "阴影收在 2px 余量内")
assert(circle.trackMouseDown and circle.trackMouseEnterExit)
assert(pin.elements[2].type == "segments" and pin.elements[3].closed == true, "铅笔图标两笔")
assert(pin.elements[2].strokeColor.hex == "#48484F", "钉是石墨灰, 不跟 accent")

-- ①b 二期: 钉平时不现身(canvas 在, 但隐藏 = 不在屏上不挡点击); 高亮行照常显示
assert(not pin.visible and rows[1].visible, "钉默认隐藏")
-- 悬停钩子只挂在高亮已有元素上: 命中区元素边界与一期一致(一个像素不扩)
local hit = rows[1].elements[1]
assert(rows[1].elements[2].trackMouseEnterExit, "高亮元素也报进出: 元素间移动不熄")
assert(hit.trackMouseEnterExit and hit.frame.w == 144 and hit.frame.h == cellH and hit.frame.x == 0)
assert(rows[1].canvasFrame.w == 144 and rows[1].canvasFrame.x == 200, "画布帧不变")

-- ①c 悬停现身 / 离开宽限 / 挪到钉上续住
rows[1].callback(rows[1], "mouseEnter", "hit-n1-5")
assert(pin.visible and pin.fadeIn == 0.12, "悬停淡入")
rows[1].callback(rows[1], "mouseExit", "hit-n1-5")
advance(0.2)
assert(pin.visible, "0.25s 宽限内不熄")
pin.callback(pin, "mouseEnter", "pin-n1")
advance(0.5)
assert(pin.visible, "挪到钉上续住")
pin.callback(pin, "mouseExit", "pin-n1")
advance(0.3)
assert(not pin.visible and pin.fadeOut == 0.15, "离开钉过宽限淡出")
-- 高亮内元素间移动(hit → highlight)不闪: exit 后立刻 enter
rows[1].callback(rows[1], "mouseEnter", "hit-n1-5")
rows[1].callback(rows[1], "mouseExit", "hit-n1-5")
rows[1].callback(rows[1], "mouseEnter", "highlight-n1-5")
advance(1)
assert(pin.visible, "元素间移动不熄")
-- 鼠标还在高亮上时重画: 钉照现
MOUSE = { x = 210, y = rows[1].canvasFrame.y + 2 }
local function vis() local _, p = live(); return p[1] and p[1].visible end
assert(controller._testRender(frame, stateData, anchors, {}))
assert(vis(), "鼠标仍在高亮上: 重画后钉照现")
-- 鼠标已离开但没收到 exit(画布在鼠标下重建的边角) → 重画时按真实位置熄
MOUSE = { x = 5, y = 5 }
assert(controller._testRender(frame, stateData, anchors, {}))
assert(not vis(), "重画核位置: 鼠标不在 → 熄")
rows[1].callback(rows[1], "mouseExit", "highlight-n1-5")
advance(1)

-- ② 同样输入重画: 钉与高亮一并复用, 不删不建
local n0 = #created
assert(controller._testRender(frame, stateData, anchors, {}))
assert(#created == n0 and not pin.deleted, "复用")

-- ③ hover: 放大到 26×1.15/2 = 14.95(封顶 canvas 半宽 15), 离开复原; 窗口/命中区不变
pin.callback(pin, "mouseEnter")
assert(math.abs(circle.radius - 14.95) < 1e-9 and pin.canvasFrame.w == 30, tostring(circle.radius))
pin.callback(pin, "mouseExit")
assert(circle.radius == 13)
-- 高亮行没有 hover 放大这回事
rows[1].callback(rows[1], "mouseEnter")
assert(rows[1].elements[2].radius == nil)

-- ④ 点钉 = 点高亮: 展开卡片; 再点收起
pin.callback(pin, "mouseDown", "pin-n1")
assert(controller._testRender(frame, stateData, anchors, nil))
assert(controller.status().popupsDrawn == 1, "点钉展开")
rows, pins = live()
pins[1].callback(pins[1], "mouseDown", "pin-n1")
assert(controller._testRender(frame, stateData, anchors, nil))
assert(controller.status().popupsDrawn == 0, "再点收起")

-- ⑤ 深色: 换玻璃参数(sig 带外观 → 重建)
hs.host = { interfaceStyle = function() return "Dark" end }
assert(controller._testRender(frame, stateData, anchors, {}))
rows, pins = live()
assert(#pins == 1 and pins[1].elements[1].fillColor.alpha == 0.72 and pins[1].elements[1].strokeColor.alpha == 0.16)
assert(pins[1].elements[2].strokeColor.hex == "#E6E6EA")
hs.host = nil

-- ⑥ 位置挑选: 多行取最下一行; 同行取最右; 出窗右缘往里收
local geo = { top = 0, cellH = 20, cellW = 9 }
local wf = { x = 0, y = 0, w = 720, h = 420 }
local p = controller._testPlanPin({ id = "x" }, {
  { visible_row = 3, x = 10, w = 400 }, { visible_row = 4, x = 0, w = 50 }, { visible_row = 4, x = 100, w = 30 },
}, wf, geo)
assert(p.rect.x == 130 + 4 - 2 and p.rect.y == 4 * 20 + 10 - 15, p.rect.x .. "," .. p.rect.y)
p = controller._testPlanPin({ id = "x" }, { { visible_row = 1, x = 700, w = 20 } }, wf, geo)
assert(p.rect.x == 720 - 30, "右缘夹回")
assert(controller._testPlanPin({ id = "x" }, {}, wf, geo) == nil)
assert(controller._testPlanPin({ id = "x" }, { { visible_row = "bad", x = 1, w = 1 } }, wf, geo) == nil)

-- ⑦ 关钉开关(老套件口径): 只剩高亮
controller._testGlassPin(false)
assert(controller._testRender(frame, stateData, anchors, {}))
rows, pins = live()
assert(#rows == 1 and #pins == 0)
controller._testGlassPin(true)

-- ⑧ 清屏(stop/失焦等)即熄悬停态: 鼠标位置拿不到时也不会在重画后把钉翻出来
assert(controller._testRender(frame, stateData, anchors, {}))
rows, pins = live()
rows[1].callback(rows[1], "mouseEnter", "hit-n1-5")
assert(pins[1].visible)
MOUSE = nil
controller.stop()
assert(controller._testRender(frame, stateData, anchors, {}))
rows, pins = live()
assert(#pins == 1 and not pins[1].visible, "清屏后重画: 钉不带旧悬停态")

local function spaceOk(b, pinned)
  -- v1.1.2: 必须是数值位掩码(真 HS 的 webview:behavior 只收 number); 1/16/256 = NSWindowCollectionBehavior
  if math.type(b) ~= "integer" then return false end
  return b & 1 ~= 0 and b & 256 ~= 0 and (not pinned or b & 16 ~= 0)
end
-- v1.1.1: 高亮/钉 canvas 全部跟到全屏 Space
assert(#created > 0)
for _, c in ipairs(created) do assert(spaceOk(c.beh, true), "高亮/钉 Space 登记") end
print("glass-ui pin + rounded highlight ok")
