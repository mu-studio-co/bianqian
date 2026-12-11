-- Pure-Lua WP8 renderer contract. The test supplies a minimal Hammerspoon
-- surface so it can run without drawing over the user's live iTerm window.

local created = {}
local Canvas = {}
Canvas.__index = Canvas

function Canvas:level() return self end
function Canvas:behavior() return self end
function Canvas:appendElements(...)
  self.elements = { ... }
  return self
end
function Canvas:mouseCallback(callback)
  self.callback = callback
  return self
end
function Canvas:clickActivating() return self end
function Canvas:show() return self end
function Canvas:hide() return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:imageFromCanvas()
  return { saveToFile = function() return true end }
end

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  canvas = {
    windowLevels = { overlay = 1 },
    new = function(frame)
      local canvas = setmetatable({ canvasFrame = frame, elements = {} }, Canvas)
      table.insert(created, canvas)
      return canvas
    end,
  },
  timer = {
    doAfter = function()
      return { stop = function() end }
    end,
  },
  window = { focusedWindow = function() return nil end },
  alert = { show = function() end },
  json = { read = function() return nil end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
controller._testGlassPin(false) -- glass-ui 便签钉另由 test_glass_ui.lua 管, 这里保持一行一画布口径
local frame = { x = 100, y = 200, w = 720, h = 420 }
local stateData = {
  session_id = "wp8-test",
  grid = { cols = 80, rows = 20 },
}
local anchors = {
  {
    id = "note0001",
    coord = {
      start = { col = 11, visible_row = 5 }, -- UX#16: 与 AX 像素对得上账(网格 x≈100.5)
      ["end"] = { col = 27, visible_row = 5 },
    },
    quote = "selected text",
    note = "keep the existing popup",
    selection_spans = {
      version = 1,
      window_size = { w = 720, h = 420 },
      rows = {
        { visible_row = 5, x = 100, w = 144, source = "AXBoundsForRange" },
      },
    },
  },
}

assert(controller._testRender(frame, stateData, anchors, {}))
local status = controller.status()
assert(status.highlightsDrawn == 1)
assert(status.popupsDrawn == 0)
assert(status.displayCanvas == false)
assert(status.highlightFrames.note0001.w == 144)
assert(status.highlightFrames.note0001.x == 200)

-- UX#16 自愈: 旧锚存的单行 AX 像素与网格对不上账(歪 9 格) → 按网格重画, 不再照歪值
do
  local bent = { id = "bent0001", quote = "q", note = "n",
    coord = { start = { col = 11, visible_row = 7 }, ["end"] = { col = 27, visible_row = 7 } },
    selection_spans = { version = 1, window_size = { w = 720, h = 420 },
      rows = { { visible_row = 7, x = 20, w = 144, source = "AXBoundsForRange" } } } }
  assert(controller._testRender(frame, stateData, { bent }, {}))
  local f = controller.status().highlightFrames.bent0001
  assert(math.abs(f.x - (100 + 2 + 11 * 8.95)) < 0.01, "按网格: " .. tostring(f.x))
  -- 存的是网格/多行 span: 不动
  bent.selection_spans.rows[1].source = "terminal-grid"
  assert(controller._testRender(frame, stateData, { bent }, {}))
  assert(controller.status().highlightFrames.bent0001.x == 120, "非 AX 存档照用")
  assert(controller._testRender(frame, stateData, anchors, {}))
end

local highlight = created[#created]
assert(#highlight.elements == 2)
assert(highlight.elements[1].id == "hit-note0001-5")
assert(highlight.elements[2].id == "highlight-note0001-5")
assert(highlight.elements[2].action == "fill")
assert(highlight.elements[2].fillColor.hex == "#B85C1E")
assert(highlight.elements[2].fillColor.alpha == 0.28)
assert(highlight.callback ~= nil)

local outlineStyle = controller._testMarkerAppearance({
  marker = { mode = "outline", color = "#8F4A14" },
})
assert(outlineStyle.mode == "outline")
assert(outlineStyle.color.hex == "#8F4A14")
assert(outlineStyle.color.alpha == 0.92)
local fallbackStyle = controller._testMarkerAppearance({
  marker = { mode = "bogus", color = "orange", alpha = 99, stroke_width = 99 },
})
assert(fallbackStyle.mode == "fill")
assert(fallbackStyle.color.hex == "#B85C1E")
assert(fallbackStyle.color.alpha == 1)
assert(fallbackStyle.stroke_width == 4)

-- Exercise the real mouse callback, then redraw without replacing the
-- expanded-state table. The existing 320pt note card must appear.
highlight.callback(highlight, "mouseDown", "highlight-note0001-5")
assert(controller._testRender(frame, stateData, anchors, nil))
status = controller.status()
assert(status.highlightsDrawn == 1)
assert(status.popupsDrawn == 1)
assert(status.popupFrames.note0001.w == 320)

-- A second click on the highlighted row collapses the card but leaves the
-- marker in place and clickable.
local newHighlight = created[#created - 1]
newHighlight.callback(newHighlight, "mouseDown", "highlight-note0001-5")
assert(controller._testRender(frame, stateData, anchors, nil))
status = controller.status()
assert(status.highlightsDrawn == 1)
assert(status.popupsDrawn == 0)

-- A legacy anchor has no span evidence and must retain the WP8 whole-row
-- fallback instead of guessing a partial range.
local legacy = {
  {
    id = "legacy01",
    coord = {
      start = { col = 8, visible_row = 5 },
      ["end"] = { col = 24, visible_row = 5 },
    },
    quote = "old anchor",
    note = "whole-row fallback",
  },
}
assert(controller._testRender(frame, stateData, legacy, {}))
status = controller.status()
assert(status.highlightFrames.legacy01.w == 716)
assert(status.highlightFrames.legacy01.x == 102)

-- Short selections keep their visual width but get a centered 44pt click
-- target, and multi-line anchors create one tightly-bounded canvas per row.
local multi = {
  {
    id = "multi001",
    coord = {
      start = { col = 20, visible_row = 3 },
      ["end"] = { col = 4, visible_row = 5 },
    },
    quote = "multi-line",
    note = "three spans",
    selection_spans = {
      version = 1,
      window_size = { w = 720, h = 420 },
      rows = {
        { visible_row = 3, x = 200, w = 12, source = "AXBoundsForRange" },
        { visible_row = 4, x = 2, w = 716, source = "terminal-grid" },
        { visible_row = 5, x = 2, w = 40, source = "terminal-grid" },
      },
    },
  },
}
assert(controller._testRender(frame, stateData, multi, {}))
status = controller.status()
assert(#status.highlightSpanFrames.multi001 == 3)
assert(status.highlightSpanFrames.multi001[1].w == 44)
local shortCanvas = created[#created - 2]
assert(shortCanvas.elements[2].frame.w == 12)
assert(shortCanvas.elements[2].frame.x == 16)

local stale = {
  {
    id = "stale001",
    coord = {
      start = { col = 10, visible_row = 2 },
      ["end"] = { col = 20, visible_row = 2 },
    },
    quote = "resized",
    note = "rebuild from cells",
    selection_spans = {
      version = 1,
      window_size = { w = 999, h = 999 },
      rows = {
        { visible_row = 2, x = 400, w = 300, source = "AXBoundsForRange" },
      },
    },
  },
}
assert(controller._testRender(frame, stateData, stale, {}))
status = controller.status()
assert(math.abs(status.highlightFrames.stale001.w - 89.5) < 0.01)
assert(math.abs(status.highlightFrames.stale001.x - 191.5) < 0.01)

-- Capture contract: single-line spans keep the exact AX pixels when they agree
-- with the terminal cells (within K.AX_X_TOL_CELLS); multi-line spans follow cells.
-- 网格 cellW=8.95: col 16..26 → x≈145.2, w≈89.5
local function capture(bounds, startCol, endCol, distrust)
  return controller._testSelectionSpansFromCapture(
    { bounds = bounds, window_frame = frame },
    { coord = { start = { col = startCol, visible_row = 6 }, ["end"] = { col = endCol, visible_row = 6 } },
      grid = stateData.grid },
    frame, stateData, distrust)
end
local cjkSpan = capture({ x = 250, y = 300, w = 86, h = 20 }, 16, 26)
assert(cjkSpan.rows[1].source == "AXBoundsForRange")
assert(cjkSpan.rows[1].x == 150)
assert(cjkSpan.rows[1].w == 86)
local xe = controller._testXEvidence()
assert(xe.x_source == "ax" and math.abs(xe.ax_dx_cells - 0.5) < 0.11, "对上账记 ax + 差几格")

-- UX#16 用户真机: AX 往左偏(疑中文双宽按一字一格换算)→ 用网格, 证据记偏了几格
local drifted = capture({ x = 100 + 145.2 - 6 * 8.95, y = 300, w = 89.5, h = 20 }, 16, 26)
assert(drifted.rows[1].source == "terminal-grid", "AX 偏 6 格 → 网格")
assert(math.abs(drifted.rows[1].x - (2 + 16 * 8.95)) < 0.01)
xe = controller._testXEvidence()
assert(xe.x_source == "grid-ax-off" and math.abs(xe.ax_dx_cells + 6) < 0.11, tostring(xe.ax_dx_cells))
-- 宽度对不上也不信(左缘对、右缘差 3 格)
local narrow = capture({ x = 100 + 145.2, y = 300, w = 89.5 - 3 * 8.95, h = 20 }, 16, 26)
assert(narrow.rows[1].source == "terminal-grid" and controller._testXEvidence().x_source == "grid-ax-off")
-- 容差内(差 1.9 格)仍信 AX: 不因内边距小误差退化
local edge = capture({ x = 100 + 145.2 - 1.9 * 8.95, y = 300, w = 89.5, h = 20 }, 16, 26)
assert(edge.rows[1].source == "AXBoundsForRange", "2 格内照用 AX")
-- 同一回纵向判 AX 不自洽(top-range/span) → 横向连坐
local tainted = capture({ x = 250, y = 300, w = 86, h = 20 }, 16, 26, true)
assert(tainted.rows[1].source == "terminal-grid" and controller._testXEvidence().x_source == "grid-ax-distrust")

local multilineSpan = controller._testSelectionSpansFromCapture(
  nil,
  {
    coord = {
      start = { col = 10, visible_row = 2 },
      ["end"] = { col = 0, visible_row = 5 },
    },
    grid = stateData.grid,
  },
  frame,
  stateData
)
assert(#multilineSpan.rows == 3) -- trailing col 0 row is not selected
assert(multilineSpan.rows[1].visible_row == 2)
assert(multilineSpan.rows[3].visible_row == 4)

-- WP3: tracker deltas move the original pixel-precise span vertically while
-- leaving its x/width untouched. Hidden/stale/alternate anchors draw neither
-- highlight nor an expanded card, but legacy anchors remain compatible.
local trackedState = {
  session_id = "wp8-test",
  grid = { cols = 80, rows = 20 },
  scroll_tracking = {
    session_id = "wp8-test",
    anchors = {
      note0001 = { status = "visible", visible_delta = -3 },
    },
  },
}
assert(controller._testRender(frame, trackedState, anchors, {}))
status = controller.status()
assert(status.highlightsDrawn == 1)
assert(status.highlightFrames.note0001.x == 200)
assert(status.highlightFrames.note0001.w == 144)
local movedY = status.highlightFrames.note0001.y

trackedState.scroll_tracking.anchors.note0001 = { status = "visible", visible_delta = 0 }
assert(controller._testRender(frame, trackedState, anchors, {}))
status = controller.status()
assert(status.highlightFrames.note0001.y > movedY)

for _, hiddenStatus in ipairs({ "hidden", "stale", "dead", "alternate", "inactive" }) do
  trackedState.scroll_tracking.anchors.note0001 = { status = hiddenStatus }
  assert(controller._testRender(frame, trackedState, anchors, { note0001 = true }))
  status = controller.status()
  assert(status.highlightsDrawn == 0)
  assert(status.popupsDrawn == 0)
end

trackedState.scroll_tracking.anchors = { legacy01 = { status = "legacy" } }
assert(controller._testRender(frame, trackedState, legacy, {}))
status = controller.status()
assert(status.highlightsDrawn == 1)

-- UX#7 (12/01): tracker 尚未判过的新锚(tracking 缺席)以落锚重定位结论为准。
-- 落锚时认不出原文 → 宁不画(不按捕获坐标画错位条); 对准过的/无从判断的照画;
-- tracker 一旦给出判决就以 tracker 为准。
local fresh = {
  id = "fresh001",
  coord = { start = { col = 8, visible_row = 5 }, ["end"] = { col = 24, visible_row = 5 } },
  quote = "just committed",
  selection_spans = anchors[1].selection_spans,
}
local noVerdict = {
  session_id = "wp8-test", grid = { cols = 80, rows = 20 },
  scroll_tracking = { session_id = "wp8-test", anchors = {} },
}
for _, relocated in ipairs({ "stale", "hidden", "dead" }) do
  fresh.capture_relocation = { status = relocated }
  assert(controller._testRender(frame, noVerdict, { fresh }, { fresh001 = true }))
  status = controller.status()
  assert(status.highlightsDrawn == 0 and status.popupsDrawn == 0, relocated)
  -- 没有 tracker 快照时同理
  assert(controller._testRender(frame, stateData, { fresh }, {}))
  assert(controller.status().highlightsDrawn == 0, relocated .. " (no tracker)")
end
for _, relocated in ipairs({ "unchanged", "moved", "legacy", "skipped" }) do
  fresh.capture_relocation = { status = relocated }
  assert(controller._testRender(frame, noVerdict, { fresh }, {}))
  assert(controller.status().highlightsDrawn == 1, relocated)
end
fresh.capture_relocation = nil
assert(controller._testRender(frame, noVerdict, { fresh }, {}))
assert(controller.status().highlightsDrawn == 1, "旧锚无字段: 行为不变")
-- tracker 后来认出了(比如文字又滚回来) → 以 tracker 为准照画
fresh.capture_relocation = { status = "hidden" }
noVerdict.scroll_tracking.anchors.fresh001 = { status = "visible", visible_delta = 0 }
assert(controller._testRender(frame, noVerdict, { fresh }, {}))
assert(controller.status().highlightsDrawn == 1)

-- UX#8 (12/01): 展开的卡片跟着高亮走。用户场景: 选区在屏底几行,
-- 卡片放不下方; 旧版夹到窗底 → 高亮上移卡片纹丝不动(还压住高亮)。
local bottom = {
  id = "bottom01",
  coord = { start = { col = 8, visible_row = 17 }, ["end"] = { col = 24, visible_row = 17 } },
  quote = "near the bottom", note = "card must follow",
  selection_spans = { version = 1, window_size = { w = 720, h = 420 },
    rows = { { visible_row = 17, x = 100, w = 144, source = "AXBoundsForRange" } } },
}
local function cardAndHighlight(delta, statusName)
  local st = { session_id = "wp8-test", grid = { cols = 80, rows = 20 },
    scroll_tracking = { session_id = "wp8-test",
      anchors = { bottom01 = { status = statusName or "visible", visible_delta = delta } } } }
  assert(controller._testRender(frame, st, { bottom }, { bottom01 = true }))
  local s = controller.status()
  return s.popupFrames.bottom01, s.highlightFrames.bottom01
end
local card0, hl0 = cardAndHighlight(0)
local card3, hl3 = cardAndHighlight(-3)
local moved = hl0.y - hl3.y
assert(moved > 50, "高亮上移 3 行")
assert(math.abs((card0.y - card3.y) - moved) < 0.5,
  "卡片与高亮同步上移: card " .. card0.y .. "→" .. card3.y .. ", highlight moved " .. moved)
-- 卡片不压高亮
for _, pair in ipairs({ { card0, hl0 }, { card3, hl3 } }) do
  local c, h = pair[1], pair[2]
  assert(c.y >= h.y + h.h or c.y + c.h <= h.y, "卡片不得盖住高亮")
end
-- 口径: 高亮滑出屏/失配 → 卡片跟着藏; expanded 保留, 回来即复现
for _, gone in ipairs({ "hidden", "stale" }) do
  local card = cardAndHighlight(0, gone)
  assert(card == nil, gone)
  assert(controller._testExpanded().bottom01 == true, "展开态保留")
end
local back = cardAndHighlight(-3)
assert(back and math.abs(back.y - card3.y) < 0.5, "滚回来卡片原样复现")

-- 摆放矩阵(纯函数): 窗 {100,200,720,420}, top=2, cellH=20, 卡片 320x148
local G = { top = 2, cellH = 20 }
local function place(rows, wf, size)
  local spans = {}
  for _, r in ipairs(rows) do table.insert(spans, { visible_row = r[1], x = r[2], w = r[3] }) end
  return controller._testNoteCardFrame(spans, wf or frame, G, size)
end
local function inside(c, wf)
  wf = wf or frame
  return c.x >= wf.x + 4 and c.y >= wf.y + 4
      and c.x + c.w <= wf.x + wf.w - 4 + 1e-9 and c.y + c.h <= wf.y + wf.h - 4 + 1e-9
end
-- 下方放得下: 贴最后一个 span 下沿, x 对齐 span 末端
local c = place({ { 3, 100, 144 } })
assert(c.placement == "below" and c.y == 200 + 2 + 4 * 20 + 2 and c.x == 100 + 244 and inside(c))
-- 多行: 以最后一行为准(spans 顺序乱也一样)
c = place({ { 5, 2, 600 }, { 3, 100, 500 }, { 4, 2, 600 } })
assert(c.placement == "below" and c.y == 200 + 2 + 6 * 20 + 2)
-- 下方放不下 → 翻上: 卡片底边贴第一个 span 上沿, x 对齐选区起点
c = place({ { 15, 100, 144 }, { 16, 2, 80 } })
assert(c.placement == "above" and c.y + c.h == 200 + 2 + 15 * 20 - 2 and c.x == 200, c.placement)
assert(inside(c))
-- 评审的刺: span 贴窗顶 + 下方放不下(矮窗) → 不得探出窗顶, 夹紧在窗内
local short = { x = 100, y = 200, w = 720, h = 200 }
c = place({ { 0, 100, 144 }, { 7, 2, 80 } }, short)
assert(c.placement == "clamped" and inside(c, short), c.placement)
-- 贴顶单行、窗够高 → 照常放下方
c = place({ { 0, 100, 144 } })
assert(c.placement == "below" and inside(c))
-- x 夹窗: 选区在最右 / 翻上时起点在最左
c = place({ { 3, 650, 60 } })
assert(c.x == 100 + 720 - 320 - 4)
c = place({ { 17, -30, 60 } })
assert(c.placement == "above" and c.x == 100 + 4)
-- 窗比卡片还窄/矮: 不出 NaN、左上角钉在边距内
c = place({ { 1, 10, 10 } }, { x = 0, y = 0, w = 200, h = 100 })
assert(c.x == 4 and c.y == 4 and c.placement == "clamped")
assert(controller._testNoteCardFrame({}, frame, G) == nil)

-- partial: 多行选区上半截滚出屏, 卡片锚在可见行(翻上也只看可见的首行)
local multiBottom = {
  id = "multi002",
  coord = { start = { col = 8, visible_row = 15 }, ["end"] = { col = 20, visible_row = 18 } },
  quote = "multi", note = "partial",
  selection_spans = { version = 1, window_size = { w = 720, h = 420 }, rows = {
    { visible_row = 15, x = 80, w = 640 }, { visible_row = 16, x = 2, w = 718 },
    { visible_row = 17, x = 2, w = 718 }, { visible_row = 18, x = 2, w = 160 } } },
}
local pst = { session_id = "wp8-test", grid = { cols = 80, rows = 20 },
  scroll_tracking = { session_id = "wp8-test",
    anchors = { multi002 = { status = "partial", visible_delta = -17 } } } }
assert(controller._testRender(frame, pst, { multiBottom }, { multi002 = true }))
local ps = controller.status()
assert(ps.popupFrames.multi002, "partial 仍展开卡片")
assert(#ps.highlightSpanFrames.multi002 == 2, "只画可见的两行")
local visibleTop = ps.highlightSpanFrames.multi002[1].y
for _, f in ipairs(ps.highlightSpanFrames.multi002) do
  if f.y < visibleTop then visibleTop = f.y end
end
local pc = ps.popupFrames.multi002
assert(pc.y >= visibleTop + 2 * (ps.highlightSpanFrames.multi002[1].h) - 0.5
    or pc.y + pc.h <= visibleTop, "卡片贴着可见行, 不压可见高亮")

-- 收起/删除回调零回归: 卡片 toggle → 收起; delete 走 bridge delete
local cardCanvas
cardAndHighlight(0)
for i = #created, 1, -1 do
  if created[i].canvasFrame.w == 320 then cardCanvas = created[i]; break end
end
assert(cardCanvas and cardCanvas.callback)
cardCanvas.callback(cardCanvas, "mouseDown", "toggle")
assert(controller._testExpanded().bottom01 ~= true, "点卡片收起")

controller._testClear()
-- accent-palette(12/09): 渲染取 alpha = 手调 > 预设(仅 fill, 跟深浅) > 默认
do
  local A = controller._testMarkerAppearance
  assert(A({ marker = { preset = "blue", color = "#0A84FF" } }, "light").color.alpha == 0.20)
  assert(A({ marker = { preset = "blue", color = "#0A84FF" } }, "dark").color.alpha == 0.28)
  assert(A({ marker = { preset = "caramel", color = "#B85C1E" } }, "light").color.alpha == 0.28, "焦糖浅色也 0.28")
  assert(A({ marker = { preset = "blue", color = "#0A84FF", alpha = 0.45 } }, "light").color.alpha == 0.45, "手调优先")
  assert(A({ marker = { preset = "blue", color = "#123456" } }, "light").color.alpha == 0.28, "对不上回默认")
  local o = A({ marker = { mode = "outline", preset = "blue", color = "#0A84FF" } }, "light")
  assert(o.color.alpha == 0.92, "outline 不吃预设 alpha")
  -- 不传 style 时现读系统外观(hs.host.interfaceStyle: "Dark" / nil)
  local savedHost = hs.host
  hs.host = { interfaceStyle = function() return "Dark" end }
  assert(A({ marker = { preset = "teal", color = "#14B8A6" } }).color.alpha == 0.28, "系统深色")
  hs.host = { interfaceStyle = function() return nil end }
  assert(A({ marker = { preset = "teal", color = "#14B8A6" } }).color.alpha == 0.20, "系统浅色")
  hs.host = { interfaceStyle = function() error("boom") end }
  assert(A({ marker = { preset = "teal", color = "#14B8A6" } }).color.alpha == 0.20, "取外观失败按浅色不崩")
  hs.host = savedHost
  -- 旧配置(无 preset)照旧
  assert(A({ marker = { color = "#4A7FB5" } }, "dark").color.alpha == 0.28 and A({}, "light").color.hex == "#B85C1E")
end

print("WP8/WP9/WP3 overlay contract ok")
