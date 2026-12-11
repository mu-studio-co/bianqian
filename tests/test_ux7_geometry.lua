-- UX#7 第二病因 · 纵向几何回退链契约(用户工作机现场线索重放)。
-- 案情: 跨行选区量不出 AX 标定 → 旧码把好的 top=42 冲成 nil → metrics 又被拒
-- → 落到家里机器常数 top=2 → 整屏高亮上移约两行(越靠上越错)。
-- 纯内存: hs.json 读写都进本文件的 files 表, 不碰 runtime 真文件, 不进活 HS。
-- —— 2026-12-02

local files = {}
local created = {}
local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating", "show", "hide" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:mouseCallback(cb) self.callback = cb; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end

local function copy(v)
  if type(v) ~= "table" then return v end
  local out = {}
  for k, x in pairs(v) do out[k] = copy(x) end
  return out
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
  timer = { doAfter = function() return { stop = function() end } end,
            secondsSinceEpoch = function() return 1000 end },
  window = { focusedWindow = function() return nil end },
  alert = { show = function() end },
  json = {
    read = function(path) return copy(files[path]) end,
    write = function(value, path) files[path] = copy(value); return true end,
  },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
local STATE = root .. "/runtime/iterm_state.json"
local PENDING = root .. "/runtime/pending_selection.json"

local function near(a, b, eps) return math.abs(a - b) <= (eps or 0.01) end

-- 用户工作机形状: 窗带标签栏, 真 top=42, cellH=21, 40 行。
local FRAME = { x = 0, y = 25, w = 1470, h = 919 }
local origin = { frame = function() return FRAME end }
local GRID = { cols = 160, rows = 40 }
-- metrics 在她机器上被拒(窗尺寸对不上), 正是"AX 一丢就掉到常数"的前提
local BAD_METRICS = {
  split = false, session_id = "S", grid = { rows = 40 },
  session_frame = { x = 0, y = 37, w = 1470, h = 844 },
  window_size = { w = 1400, h = 900 },
}

local function measureRow(row)
  return {
    bounds = { x = 10, y = FRAME.y + 42 + row * 21, w = 200, h = 21 },
    window_frame = copy(FRAME),
  }
end

local function pendingFor(r0, r1)
  return { session_id = "S", grid = GRID,
           coord = { start = { col = 0, visible_row = r0 }, ["end"] = { col = 30, visible_row = r1 } } }
end

local function reset(metrics)
  files[STATE] = { session_id = "S", grid = copy(GRID), metrics = copy(metrics) }
end

-- ① 现场场景重放: 单行建签量出 top=42 → 跨行建签 AX 无 bounds → 旧码 top=2(红)
reset(BAD_METRICS)
files[PENDING] = pendingFor(6, 6)
local _, miss = controller._testStoreCalibration(measureRow(6), origin, "S")
assert(miss == "ok")
local g = controller._testGeometry(FRAME, files[STATE])
assert(g.source == "ax" and near(g.top, 42) and near(g.cellH, 21), "单行: AX 标定生效")

files[PENDING] = pendingFor(7, 8)
_, miss = controller._testStoreCalibration(nil, origin, "S")
assert(miss == "no-ax-bounds", tostring(miss))
g = controller._testGeometry(FRAME, files[STATE])
assert(g.source == "ax" and near(g.top, 42),
  "跨行量不出时必须保住旧标定, 不得掉到常数 top=2 (旧码: " .. tostring(g.top) .. ")")
assert(files[STATE].ax_calibration and near(files[STATE].ax_calibration.top, 42))

-- 渲染层面: 第 7 行的高亮 y 必须是 25+42+7*21, 不是上移两行
created = {}
local anchor = { id = "row7anch", coord = { start = { col = 0, visible_row = 7 }, ["end"] = { col = 20, visible_row = 7 } },
                 quote = "q", note = "n" }
assert(controller._testRender(FRAME, files[STATE], { anchor }, {}))
local hy = nil
for _, c in ipairs(created) do if c.canvasFrame.h and near(c.canvasFrame.h, 21, 0.6) then hy = hy or c.canvasFrame.y end end
assert(hy and near(hy, FRAME.y + 42 + 7 * 21, 1), "高亮落在第 7 行真位置: " .. tostring(hy))

-- ② 斜率量化: 常数路在第 r 行的误差 = (2 + r*cellH常数) - (42 + r*21), 越靠上越负
local defaultCellH = (FRAME.h - 2 - 14) / GRID.rows
local err0 = 2 - 42
local err7 = (2 + 7 * defaultCellH) - (42 + 7 * 21)
local err39 = (2 + 39 * defaultCellH) - (42 + 39 * 21)
assert(err0 < err7 and err7 < err39 and math.abs(err0) > math.abs(err39), "越靠上错得越多")

-- ③ 刺1 · 标签栏开关(窗尺寸不变, 行数不变, 会话框变了): 旧 42 必须出局
local GOOD_METRICS = {
  split = false, session_id = "S", grid = { rows = 40 },
  session_frame = { x = 0, y = 0, w = 1470, h = 879 }, -- topOuter = 919-879 = 40 → top 42
  window_size = { w = 1470, h = 919 },
}
reset(GOOD_METRICS)
files[PENDING] = pendingFor(6, 6)
controller._testStoreCalibration(measureRow(6), origin, "S")
assert(files[STATE].ax_calibration.session_frame.h == 879, "标定带会话框指纹")
-- 标签栏收起: 会话框变高 26pt, top 真变成 16+2=18
files[STATE].metrics.session_frame = { x = 0, y = 0, w = 1470, h = 905 }
g = controller._testGeometry(FRAME, files[STATE])
assert(g.reject.ax == "frame-changed" and g.source == "metrics" and near(g.top, 16),
  "陈旧 42 不得压住新 top: " .. tostring(g.source) .. " " .. tostring(g.top))
-- 若此时 metrics 也不可信: last-good 同样按指纹出局 → 常数 + warn, 宁报警不冒用
files[STATE].metrics.window_size = { w = 1, h = 1 }
g = controller._testGeometry(FRAME, files[STATE])
assert(g.source == "default" and g.reject.last_good == "frame-changed" and g.reject.metrics == "window-size")

-- ④ 窗口改尺寸: AX / last-good 都按窗尺寸出局
reset(BAD_METRICS)
files[PENDING] = pendingFor(6, 6)
controller._testStoreCalibration(measureRow(6), origin, "S")
local bigger = { x = 0, y = 25, w = 1470, h = 700 }
g = controller._testGeometry(bigger, files[STATE])
assert(g.reject.ax == "rows" or g.reject.ax == "window-size")
files[STATE].grid = copy(GRID)
g = controller._testGeometry(bigger, files[STATE])
assert(g.reject.ax == "window-size" and g.reject.last_good == "window-size" and g.source == "default")

-- ⑤ 新 tab(新会话)同窗形: AX 按会话作废, last-good 接手 top=42
files[STATE].session_id = "S2"
g = controller._testGeometry(FRAME, files[STATE])
assert(g.reject.ax == "session" and g.source == "last_good" and near(g.top, 42))

-- ⑥ 字号变了(行数变): 旧标定出局
local st = copy(files[STATE]); st.session_id = "S"; st.grid = { cols = 160, rows = 44 }
g = controller._testGeometry(FRAME, st)
assert(g.reject.ax == "rows" and g.reject.last_good == "rows")

-- ⑦ 全新机器什么都没有: 常数 + 诊断 warn(刺2)
files[STATE] = { session_id = "S", grid = copy(GRID), metrics = copy(BAD_METRICS) }
local ev = controller._testGeometryEvidence(origin)
assert(ev.vsource == "default" and ev.warn == "default-geometry" and ev.ax_reject == "missing")
for k, v in pairs(ev) do
  assert(type(v) == "number" or (type(v) == "string" and v:match("^[a-z_-]+$")), "证据只许数字/枚举: " .. k)
end

-- ⑧ 正常机器: 证据记 ax 路与三路候选
reset(GOOD_METRICS)
files[PENDING] = pendingFor(6, 6)
controller._testStoreCalibration(measureRow(6), origin, "S")
ev = controller._testGeometryEvidence(origin)
assert(ev.vsource == "ax" and ev.top == 42 and ev.ax_top == 42 and ev.metrics_top == 42 and ev.warn == nil)
assert(ev.ax_capture == "ok")

-- ⑨ 量不出的原因: 窗动过
files[PENDING] = pendingFor(6, 6)
local moved = measureRow(6); moved.window_frame.h = 500
_, miss = controller._testStoreCalibration(moved, origin, "S")
assert(miss == "window-moved" and near(files[STATE].ax_calibration.top, 42), "量不出仍保旧")

-- ⑩ UX#16: 落笔 x 与网格对账; 纵向判 top-range 的那一回横向连坐; 证据只记数字/枚举
-- 网格 cellW=(1470-4)/160≈9.16: col 0..30 → x=2, w≈274.9
reset(GOOD_METRICS)
files[PENDING] = pendingFor(6, 6)
local good = measureRow(6); good.bounds.x = FRAME.x + 3; good.bounds.w = 275
_, miss = controller._testStoreCalibration(good, origin, "S")
assert(miss == "ok" and files[PENDING].selection_spans.rows[1].source == "AXBoundsForRange", "对上账用 AX")
ev = controller._testGeometryEvidence(origin)
assert(ev.x_source == "ax" and type(ev.ax_dx_cells) == "number" and math.abs(ev.ax_dx_cells) < 1)
files[PENDING] = pendingFor(6, 6)
local wild = measureRow(6); wild.bounds.x = FRAME.x + 3; wild.bounds.w = 275; wild.bounds.y = FRAME.y + 900
_, miss = controller._testStoreCalibration(wild, origin, "S")
assert(miss == "top-range", tostring(miss))
assert(files[PENDING].selection_spans.rows[1].source == "terminal-grid", "top-range 那一回横向也不信 AX")
ev = controller._testGeometryEvidence(origin)
assert(ev.x_source == "grid-ax-distrust", tostring(ev.x_source))
for k, v in pairs(ev) do
  assert(type(v) == "number" or (type(v) == "string" and v:match("^[a-z_-]+$")), "证据只许数字/枚举: " .. k)
end
-- 跨窗格/非单行: 不量 AX, 证据记 grid
files[PENDING] = pendingFor(6, 8)
controller._testStoreCalibration(measureRow(6), origin, "S")
assert(controller._testGeometryEvidence(origin).x_source == "grid")

print("UX#7 geometry fallback ok")
