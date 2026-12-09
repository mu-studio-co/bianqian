-- 便签回帖 C 线 · WP4 interaction controller
-- WP0 proved that overlay canvases can stay transparent outside their own
-- bounds. WP8 uses one tightly-sized interactive canvas per highlighted
-- anchor, plus the existing card canvas only while that note is expanded.

local M = {}

-- ROOT 探测 (11/17 审计修 for 一键安装包 WP6):
-- 旧版曾绑定开发机目录；目标机不一定 clone 到同一位置。
-- 探测优先级:
--   1. BIANQIAN_ROOT 环境变量 (install.command 可以 set)
--   2. 本文件所在目录自发现 (via debug.getinfo)
--   3. 无法定位时 fail closed (不猜用户目录)
local function detect_root()
  local env = os.getenv("BIANQIAN_ROOT")
  if env and env ~= "" then return env end
  local info = debug.getinfo(1, "S")
  local source = info and info.source or ""
  if source:sub(1, 1) == "@" then
    local self_path = source:sub(2)
    local parent = self_path:match("^(.*)/")
    if parent and parent ~= "" then return parent end
  end
  return nil
end
local ROOT = assert(detect_root(), "bianqian: cannot locate overlay_controller.lua")
local RUNTIME = ROOT .. "/runtime"
local ANCHORS_PATH = RUNTIME .. "/anchors.json"
local STATE_PATH = RUNTIME .. "/iterm_state.json"
local PENDING_PATH = RUNTIME .. "/pending_selection.json"
local BRIDGE_PATH = ROOT .. "/bianqian_c.py"
local INSTALL_CONFIG_PATH = ROOT .. "/install_config.json"
local APPEARANCE_PATH = ROOT .. "/appearance.json"
-- WP10 菜单栏小面板 (2026-12-01): 面板模块/设置页/回灌模版/README
local PANEL_PATH = ROOT .. "/menubar_panel.lua"
local SETTINGS_HTML_PATH = ROOT .. "/settings_panel.html"
local TEMPLATE_PATH = ROOT .. "/template.txt"
local README_PATH = ROOT .. "/README.md"
-- 面板加载失败绝不拖垮 overlay 本体: 没有菜单栏图标, 热键照常。
local panelOk, Panel = pcall(dofile, PANEL_PATH)
if not panelOk then Panel = nil end
-- i18n (2026-12-01): 文案表 strings.lua, 默认英文; 表坏了退成"显示 key"绝不崩。
local STRINGS_PATH = ROOT .. "/strings.lua"
local stringsOk, Strings = pcall(dofile, STRINGS_PATH)
if not stringsOk or type(Strings) ~= "table" then
  Strings = { text = function(_, key) return key end, normalize = function() return "en" end,
              page = function() return {} end }
end
-- 内部协议常量: 输入窗回调的按钮值。只做比对, 绝不直接显示(显示走 T())。
local BUTTON_SAVE = "记下" -- i18n-ok: protocol token
local BUTTON_CANCEL = "取消" -- i18n-ok: protocol token
-- Python 路径探测 (11/17 审计修 for 一键安装包 WP6):
-- 旧版曾绑定一个 Python 3.12 解释器；目标机未必装同一版本，改成探测链:
--   1. install.command 写入的专用 venv 路径
--   2. 环境变量 BIANQIAN_PYTHON (开发时可用)
--   3. 用户 login shell 的 PATH
-- 注: 用的那个 python3 必须装了 iterm2 库 (install.command 装)
local function detect_python()
  local configFile = io.open(INSTALL_CONFIG_PATH, "r")
  if configFile then
    configFile:close()
    local ok, config = pcall(hs.json.read, INSTALL_CONFIG_PATH)
    if ok and type(config) == "table" and type(config.python) == "string" then
      local file = io.open(config.python, "r")
      if file then file:close(); return config.python end
    end
  end
  local env = os.getenv("BIANQIAN_PYTHON")
  if env and env ~= "" then return env end
  local result = hs.execute("command -v python3", true)
  if result and result ~= "" then
    return (result:gsub("%s+$", ""))
  end
  return nil
end
local PYTHON = detect_python()
local ITERM_BUNDLE_ID = "com.googlecode.iterm2"
local HAMMERSPOON_BUNDLE_ID = hs.processInfo.bundleID

-- Vertical calibration (2026-11-16, the user's Claude Code iTerm profile):
-- window={x=0,y=37,w=1470,h=919}, grid=162x43. AXBoundsForRange measured
-- row tops at screen y=39 and y=186 seven rows apart, so pad_top=2pt and
-- cellH=21pt exactly; the remaining 14pt is the bottom inset. Since WP7
-- (2026-11-25) these are the *fallback* only: when the bridge has stamped
-- runtime metrics into iterm_state.json, vertical geometry is derived from
-- the live session frame instead (see verticalFromMetrics below).
-- ⚠ UX#7 第二病因(2026-12-02): pad_top=2 是家里那台**无标签栏**窗口的裸常数,
-- 只是最后防线。带标签栏/标题栏的窗口真 top≈42, 命中这里就整屏上移约两行
-- (越靠上越错)。现在依次先试 AX 标定 → runtime metrics → 同窗形 last-good,
-- 都不行才落到这里, 并在诊断里记 warn=default-geometry: 命中即该查。
local DEFAULT_PADDING = {
  pad_left = 2,
  pad_right = 2,
  pad_top = 2,
  pad_bottom = 14,
}

-- iTerm2 keeps a small inset above and below the text inside every session
-- view (advanced setting "Height of margins above and below text", default
-- 2pt). The session frame reported by the Python API includes it.
local ITERM_V_MARGIN = 2

-- The 2026-11-16 AXBoundsForRange measurement on the home profile: exactly
-- 21pt per row. Used only as a snap target: when a measured session box is
-- within a small *absolute* residual of this value we prefer it over the
-- division (which carries iTerm2's leftover slop).  The residual is capped at
-- 2.5pt for the whole grid, not one full cell: this keeps snapping error
-- bounded and prevents a nearby font such as 21.2pt from being mistaken for
-- 21pt over 26 rows. These are fixed physical constants, never recomputed.
local CALIBRATED_CELL_H = 21
local MAX_CALIBRATED_SLOP = 2.5

local COLORS = {
  ink = { hex = "#302A28" },
  paper = { hex = "#FFF8E7", alpha = 0.98 },
  paperStroke = { hex = "#A96B43", alpha = 0.95 },
  delete = { hex = "#B94A48", alpha = 0.98 },
  button = { hex = "#A96B43", alpha = 0.16 }, -- UX#13 中性按钮底
  muted = { hex = "#8A6A4A" },
}

local DEFAULT_MARKER = {
  mode = "fill",
  color = "#B85C1E",
  outline_alpha = 0.92,
  fill_alpha = 0.28,
  stroke_width = 2,
}
local MIN_HIGHLIGHT_HIT_WIDTH = 44
local DRAG_THRESHOLD = 3
local SELECTION_CONFIRM_SECONDS = 3
local UX5_EVENT_MARKER = 0x42514E35 -- "BQN5"; prevents synthetic recursion.

local state = {
  running = false,
  displayCanvas = nil,
  highlightCanvases = {},
  highlightItems = {},
  noteCanvases = {},
  expanded = {},
  hotkeys = {},
  watcher = nil,
  windowFilter = nil,
  refreshTimer = nil,
  startupFocusTimers = {},
  activeTask = nil,
  trackerTask = nil,
  trackerSessionId = nil,
  trackerGeneration = 0,
  taskTimeout = nil,
  taskTimedOut = false,
  lastError = nil,
  targetWindow = nil,
  dialogGuard = false,
  dialogFocusTimer = nil,
  selectionTap = nil,
  dragGesture = nil,
  selectionConfirm = nil,
  selectionConfirmTimer = nil,
  suppressedConfirmKey = nil,
  ux5EvidenceProvider = nil,
  ux5TriggerAdd = nil,
  ux5Last = nil,
}

-- UX#9/10/11 常量收进一张表: 主块 local 已逼近 Lua 200 上限
local K = {}

local function readJson(path)
  local ok, value = pcall(hs.json.read, path)
  if ok and type(value) == "table" then return value end
  return nil
end

local function markerAppearanceFromConfig(config)
  config = type(config) == "table" and config or {}
  local marker = type(config.marker) == "table" and config.marker or config
  local mode = marker.mode == "outline" and "outline" or DEFAULT_MARKER.mode
  local color = type(marker.color) == "string"
      and marker.color:match("^#%x%x%x%x%x%x$") and marker.color
      or DEFAULT_MARKER.color
  local defaultAlpha = mode == "fill"
      and DEFAULT_MARKER.fill_alpha or DEFAULT_MARKER.outline_alpha
  local alpha = tonumber(marker.alpha) or defaultAlpha
  local strokeWidth = tonumber(marker.stroke_width) or DEFAULT_MARKER.stroke_width
  return {
    mode = mode,
    color = { hex = color, alpha = math.max(0.02, math.min(alpha, 1)) },
    stroke_width = math.max(1, math.min(strokeWidth, 4)),
  }
end

local function markerAppearance()
  return markerAppearanceFromConfig(readJson(APPEARANCE_PATH))
end

-- 语言每次现读 appearance.json: 设置窗一切换, 菜单/提示下一次就用新语言。
local function currentLanguage()
  local config = readJson(APPEARANCE_PATH)
  return Strings.normalize(type(config) == "table" and config.language or nil)
end

local function T(key, ...)
  return Strings.text(currentLanguage(), key, ...)
end

local function sameFrame(a, b, tolerance)
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  local limit = tolerance or 2
  for _, key in ipairs({ "x", "y", "w", "h" }) do
    if not tonumber(a[key]) or not tonumber(b[key])
        or math.abs(tonumber(a[key]) - tonumber(b[key])) > limit then
      return false
    end
  end
  return true
end

-- Capture the selected terminal text's real on-screen bounds before the
-- asynchronous bridge starts. AXBoundsForRange is the same source used for
-- the original 11/16 two-point calibration, but here it is sampled on every
-- new note. Its coordinates share Hammerspoon's global top-left screen space,
-- including negative origins on secondary displays.
local function focusedTextArea(window)
  local root = hs.axuielement.windowElement(window)
  if not root then return nil end
  local textAreas = {}
  local function walk(element, depth)
    if depth > 6 then return end
    if element:attributeValue("AXRole") == "AXTextArea" then
      table.insert(textAreas, element)
      return
    end
    for _, child in ipairs(element:attributeValue("AXChildren") or {}) do
      walk(child, depth + 1)
    end
  end
  walk(root, 0)

  local textArea = nil
  for _, candidate in ipairs(textAreas) do
    if candidate:attributeValue("AXFocused") == true then
      if textArea then return nil end -- ambiguous focused pane
      textArea = candidate
    end
  end
  if not textArea and #textAreas == 1 then textArea = textAreas[1] end
  return textArea
end

local function selectedTextMeasurement(window)
  if not window or not hs.accessibilityState() then return nil end
  local ok, measurement = pcall(function()
    local textArea = focusedTextArea(window)
    if not textArea then return nil end

    local range = textArea:attributeValue("AXSelectedTextRange")
    if type(range) ~= "table" or not tonumber(range.location)
        or not tonumber(range.length) or tonumber(range.length) <= 0 then
      return nil
    end
    local bounds = textArea:parameterizedAttributeValue("AXBoundsForRange", range)
    if type(bounds) ~= "table" or not tonumber(bounds.x) or not tonumber(bounds.y)
        or not tonumber(bounds.w) or not tonumber(bounds.h)
        or tonumber(bounds.w) <= 0 or tonumber(bounds.h) <= 0 then
      return nil
    end
    local frame = window:frame()
    return {
      bounds = { x = bounds.x, y = bounds.y, w = bounds.w, h = bounds.h },
      window_frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
    }
  end)
  if ok then return measurement end
  return nil
end

local function pointInside(point, frame)
  return type(point) == "table" and type(frame) == "table"
      and tonumber(point.x) and tonumber(point.y)
      and tonumber(frame.x) and tonumber(frame.y)
      and tonumber(frame.w) and tonumber(frame.h)
      and point.x >= frame.x and point.x < frame.x + frame.w
      and point.y >= frame.y and point.y < frame.y + frame.h
end

-- Minimal AX evidence used by UX#5. No selected text is retained: only the
-- range identity needed to prove that a drag created a new, non-empty
-- selection inside the terminal text area.
local function selectedTextEvidence(window, point)
  if state.ux5EvidenceProvider then
    return state.ux5EvidenceProvider(window, point)
  end
  if not window or not hs.accessibilityState() then return nil end
  local ok, evidence = pcall(function()
    local textArea = focusedTextArea(window)
    if not textArea then return nil end
    local frame = textArea:attributeValue("AXFrame")
    if type(frame) ~= "table" then
      local position = textArea:attributeValue("AXPosition")
      local size = textArea:attributeValue("AXSize")
      if type(position) == "table" and type(size) == "table" then
        frame = { x = position.x, y = position.y, w = size.w, h = size.h }
      end
    end
    if point and not pointInside(point, frame) then return nil end
    local range = textArea:attributeValue("AXSelectedTextRange")
    if type(range) ~= "table" or not tonumber(range.location)
        or not tonumber(range.length) then return nil end
    return {
      location = tonumber(range.location),
      length = tonumber(range.length),
    }
  end)
  if ok then return evidence end
  return nil
end

-- 会话框指纹: 标签栏开关/全屏切换会改变 session frame 的 y/h, 窗尺寸却可能
-- 不变——旧标定靠这个出局, 不让"陈旧 42 压住新 28"。metrics 不可信时返回 nil。
local function sessionFingerprint(metrics)
  if type(metrics) ~= "table" or metrics.split ~= false then return nil end
  local sf = metrics.session_frame
  local y = tonumber(type(sf) == "table" and sf.y)
  local h = tonumber(type(sf) == "table" and sf.h)
  if not y or not h then return nil end
  return { y = y, h = h }
end

local function fingerprintChanged(stored, metrics)
  local now = sessionFingerprint(metrics)
  if type(stored) ~= "table" or not now then return false end
  local y, h = tonumber(stored.y), tonumber(stored.h)
  if not y or not h then return false end
  return math.abs(y - now.y) > 2 or math.abs(h - now.h) > 2
end

local function calibrationFromSelection(measurement, pending, metrics)
  if type(measurement) ~= "table" or type(measurement.bounds) ~= "table"
      or type(measurement.window_frame) ~= "table" then
    return nil, "no-ax-bounds"
  end
  if type(pending) ~= "table" then return nil, "no-pending" end
  if type(metrics) ~= "table" or metrics.split ~= false then
    return nil, "no-metrics"
  end
  if pending.session_id ~= metrics.session_id then return nil, "session" end
  local coord = pending.coord
  local start = type(coord) == "table" and coord.start or nil
  local finish = type(coord) == "table" and coord["end"] or nil
  local firstRow = tonumber(start and start.visible_row)
  local lastRow = tonumber(finish and finish.visible_row)
  local bounds = measurement.bounds
  local windowFrame = measurement.window_frame
  local rows = tonumber(metrics.grid and metrics.grid.rows)
  if not firstRow or not lastRow or not rows or rows <= 0 then return nil, "no-rows" end

  local rowDelta = math.abs(lastRow - firstRow)
  local approximate = nil
  local sessionH = tonumber(metrics.session_frame and metrics.session_frame.h)
  if sessionH then approximate = (sessionH - 2 * ITERM_V_MARGIN) / rows end
  local bestCellH, bestDistance = nil, math.huge
  -- Terminal selection end coordinates can be inclusive or point at column 0
  -- of the following row. Compare both plausible spans against the rough API
  -- estimate, while the AX bounds remain the authoritative physical measure.
  local spans = rowDelta == 0 and { 1 } or { rowDelta, rowDelta + 1 }
  for _, span in ipairs(spans) do
    local candidate = tonumber(bounds.h) / span
    if candidate >= 8 and candidate <= 60 then
      local distance = approximate and math.abs(candidate - approximate) or span
      if distance < bestDistance then
        bestCellH, bestDistance = candidate, distance
      end
    end
  end
  if not bestCellH then return nil, "span" end

  local top = tonumber(bounds.y) - tonumber(windowFrame.y)
      - math.min(firstRow, lastRow) * bestCellH
  if top < -1 or top > 200 then return nil, "top-range" end
  return {
    source = "AXBoundsForRange",
    session_id = pending.session_id,
    grid_rows = rows,
    top = top,
    cell_h = bestCellH,
    window_size = { w = windowFrame.w, h = windowFrame.h },
    session_frame = sessionFingerprint(metrics),
    ts = os.time(),
  }
end

local function endpointCoord(endpoint)
  -- Current contract is named fields. Array fallback keeps old evidence and
  -- any pre-contract draft anchors readable during the transition.
  if endpoint.col ~= nil then return endpoint.col, endpoint.visible_row end
  return endpoint[1], endpoint[2]
end

local function normalizedEndpoints(coord)
  if type(coord) ~= "table" or type(coord.start) ~= "table"
      or type(coord["end"]) ~= "table" then return nil end
  local startCol, startRow = endpointCoord(coord.start)
  local endCol, endRow = endpointCoord(coord["end"])
  startCol, startRow = tonumber(startCol), tonumber(startRow)
  endCol, endRow = tonumber(endCol), tonumber(endRow)
  if not startCol or not startRow or not endCol or not endRow then return nil end
  if startRow > endRow or (startRow == endRow and startCol > endCol) then
    startCol, endCol = endCol, startCol
    startRow, endRow = endRow, startRow
  end
  return startCol, startRow, endCol, endRow
end

local function gridSelectionSpans(coord, frame, grid, override)
  local startCol, startRow, endCol, endRow = normalizedEndpoints(coord)
  local cols = tonumber(grid and grid.cols)
  local rows = tonumber(grid and grid.rows)
  if not startCol or not cols or not rows or cols <= 0 or rows <= 0 then return nil end
  local ov = type(override) == "table" and override or {}
  local left = tonumber(ov.pad_left) or DEFAULT_PADDING.pad_left
  local right = tonumber(ov.pad_right) or DEFAULT_PADDING.pad_right
  local cellW = (tonumber(frame.w) - left - right) / cols
  if cellW <= 0 then return nil end

  -- iTerm can express a selection ending exactly at EOL as column 0 of the
  -- next row. That row contains no selected cell and must not be highlighted.
  if endRow > startRow and endCol == 0 then
    endRow = endRow - 1
    endCol = cols
  end
  local firstVisible = math.max(0, math.floor(startRow))
  local lastVisible = math.min(rows - 1, math.floor(endRow))
  if lastVisible < firstVisible then return nil end

  local spans = {}
  for row = firstVisible, lastVisible do
    local colA = row == startRow and startCol or 0
    local colB = row == endRow and endCol or cols
    colA = math.max(0, math.min(colA, cols))
    colB = math.max(colA, math.min(colB, cols))
    local widthCells = math.max(colB - colA, 1)
    table.insert(spans, {
      visible_row = row,
      x = left + colA * cellW,
      w = widthCells * cellW,
      source = "terminal-grid",
    })
  end
  return spans
end

local function selectionSpansFromCapture(measurement, pending, frame, stateData)
  if type(pending) ~= "table" or type(frame) ~= "table" then return nil end
  local startCol, startRow, endCol, endRow = normalizedEndpoints(pending.coord)
  if not startCol then return nil end
  local spans = nil
  if startRow == endRow and type(measurement) == "table"
      and type(measurement.bounds) == "table"
      and sameFrame(measurement.window_frame, frame, 2) then
    local x = tonumber(measurement.bounds.x) - tonumber(frame.x)
    local width = tonumber(measurement.bounds.w)
    if x and width and width > 0 then
      x = math.max(0, math.min(x, frame.w - 1))
      width = math.max(1, math.min(width, frame.w - x))
      spans = {{
        visible_row = math.floor(startRow),
        x = x,
        w = width,
        source = "AXBoundsForRange",
      }}
    end
  end
  spans = spans or gridSelectionSpans(
    pending.coord, frame, pending.grid or stateData.grid,
    stateData.padding_override
  )
  if not spans or #spans == 0 then return nil end
  return {
    version = 1,
    window_size = { w = frame.w, h = frame.h },
    rows = spans,
  }
end

local function storeSelectionCalibration(measurement, origin, sessionId)
  local data = readJson(STATE_PATH)
  if not data then return false end
  local pending = readJson(PENDING_PATH)
  local currentFrame = origin and origin:frame() or nil
  local calibration, miss = nil, nil
  local selectionSpans = nil
  if pending and pending.session_id == sessionId and currentFrame then
    selectionSpans = selectionSpansFromCapture(
      measurement, pending, currentFrame, data
    )
    pending.selection_spans = selectionSpans
    hs.json.write(pending, PENDING_PATH, true, true)
    if not measurement then
      miss = "no-ax-bounds"
    elseif not sameFrame(measurement.window_frame, currentFrame, 2) then
      miss = "window-moved"
    else
      calibration, miss = calibrationFromSelection(measurement, pending, data.metrics)
    end
  end
  -- UX#7 第二病因: 量不出(跨行/AX 没给 bounds)时**保留旧标定**——旧码在这里
  -- 写 nil, 好的 top=42 被冲掉, 落到常数 top=2, 整屏高亮上移约两行。旧标定
  -- 是否还能用交给 verticalFromAccessibility 校验(会话/行数/窗尺寸/会话框指纹)。
  if calibration then
    data.ax_calibration = calibration
    data.last_good_vertical = {
      top = calibration.top, cell_h = calibration.cell_h,
      grid_rows = calibration.grid_rows, window_size = calibration.window_size,
      session_frame = calibration.session_frame, ts = calibration.ts,
    }
  end
  state.lastCalibrationMiss = calibration and "ok" or (miss or "no-pending")
  hs.json.write(data, STATE_PATH, true, true)
  return calibration ~= nil or selectionSpans ~= nil
end

local function notify(text)
  hs.alert.show(text, 1.6)
end

local function destroyCanvas(canvas)
  if canvas then canvas:hide(); canvas:delete() end
end

local function clearDrawing()
  destroyCanvas(state.displayCanvas)
  state.displayCanvas = nil
  for _, canvases in pairs(state.highlightCanvases) do
    for _, canvas in ipairs(canvases) do destroyCanvas(canvas) end
  end
  state.highlightCanvases = {}
  for _, canvas in pairs(state.noteCanvases) do destroyCanvas(canvas) end
  state.noteCanvases = {}
  state.highlightItems = {}
  state.noteBase = {}
  state.predictedDy = 0
  state.predictHidden = false
end

local function focusedITermWindow()
  local window = hs.window.focusedWindow()
  if not window then return nil end
  local app = window:application()
  if app and app:bundleID() == ITERM_BUNDLE_ID then
    state.targetWindow = window
    return window
  end
  return nil
end

local function validITermWindow(window)
  if not window or not window:id() then return false end
  local app = window:application()
  return app ~= nil and app:bundleID() == ITERM_BUNDLE_ID
end

-- hs.dialog.textPrompt marks its NSTextField as initial responder, but it must
-- not run until Hammerspoon has actually become frontmost. app:activate() is
-- asynchronous on some managed Macs, so poll the observed frontmost bundle
-- and yield one final event-loop turn before constructing the modal dialog.
-- If activation is blocked, time out to the old clickable prompt instead of
-- dropping the user's pending selection.
local function whenDialogHostFocused(callback)
  local app = hs.application.get(HAMMERSPOON_BUNDLE_ID)
      or hs.application.get("Hammerspoon")
  if not app then callback(false, 0); return end
  local attempts, maxAttempts = 0, 15 -- 15 × 40ms = 600ms maximum wait
  local function poll()
    state.dialogFocusTimer = nil
    local front = hs.application.frontmostApplication()
    if front and front:bundleID() == HAMMERSPOON_BUNDLE_ID then
      state.dialogFocusTimer = hs.timer.doAfter(0.04, function()
        state.dialogFocusTimer = nil
        callback(true, attempts)
      end)
      return
    end
    attempts = attempts + 1
    if attempts >= maxAttempts then callback(false, attempts); return end
    app:activate(false)
    state.dialogFocusTimer = hs.timer.doAfter(0.04, poll)
  end
  app:activate(false)
  state.dialogFocusTimer = hs.timer.doAfter(0.04, poll)
end

local function recordDialogFocus(confirmed, attempts)
  local data = readJson(STATE_PATH) or {}
  data.dialog_focus = {
    confirmed = confirmed == true,
    attempts = tonumber(attempts) or 0,
    ts = os.time(),
  }
  hs.json.write(data, STATE_PATH, true, true)
end

local function decodeTaskResult(exitCode, stdout, stderr)
  local result = nil
  if stdout and stdout ~= "" then
    local ok, decoded = pcall(hs.json.decode, stdout)
    if ok then result = decoded end
  end
  if exitCode ~= 0 and not result then
    result = { ok = false, error = (stderr ~= "" and stderr or "bridge-failed") }
  end
  return result or { ok = false, error = "empty-bridge-response" }
end

local function runBridge(arguments, callback)
  if not PYTHON then
    notify(T("bridge.no_python"))
    return false
  end
  if state.activeTask and state.activeTask:isRunning() then
    notify(T("bridge.busy"))
    return false
  end
  local args = { BRIDGE_PATH }
  for _, value in ipairs(arguments) do table.insert(args, tostring(value)) end
  state.taskTimedOut = false
  state.activeTask = hs.task.new(PYTHON, function(exitCode, stdout, stderr)
    if state.taskTimeout then state.taskTimeout:stop(); state.taskTimeout = nil end
    state.activeTask = nil
    if state.taskTimedOut then state.taskTimedOut = false; return end
    local result = decodeTaskResult(exitCode, stdout, stderr)
    -- I1 残锚清理: 归档只在真发生时提示一次 (2026-11-30)
    if type(result.archived) == "number" and result.archived > 0 then
      notify(T("bridge.archived", result.archived))
    end
    if callback then callback(result) end
  end, args)
  if not state.activeTask then notify(T("bridge.start_failed")); return false end
  local started = state.activeTask:start()
  if started then
    state.taskTimeout = hs.timer.doAfter(60, function()
      if state.activeTask and state.activeTask:isRunning() then
        state.taskTimedOut = true
        state.activeTask:terminate()
        state.activeTask = nil
        notify(T("bridge.auth_timeout"))
      end
      state.taskTimeout = nil
    end)
  end
  return started
end

-- —— UX#11 常驻 bridge 守护进程 ————————————————————————————————
-- 一次性 python 每次都要 import + AppleScript 要 cookie + 握手(本机 ≈270ms,
-- 用户冷档 1.7s, 期间 iTerm 主线程忙, 正是 10d 那一族的根)。守护进程在 M.start
-- 起一次、闲时连好 iTerm; probe/commit 走 stdin/stdout 行协议(按 id 分发)。
-- 兜底: 没起来/没 ready → 直接走一次性; probe 超时/进程死 → 退回一次性(幂等);
-- commit 超时/进程死 → **绝不重放**(防重复落账), 批注进剪贴板并明说。
K.DAEMON_PROBE_TIMEOUT = 2.0
K.DAEMON_COMMIT_TIMEOUT = 8.0
K.DAEMON_BACKOFF_MAX = 30
state.daemonRestarts = 0
state.daemonBackoff = 1

local function daemonHandleLine(d, line)
  local ok, msg = pcall(hs.json.decode, line)
  if not ok or type(msg) ~= "table" then return end
  if msg.event == "ready" then d.ready = true; return end
  local entry = msg.id ~= nil and d.pending[msg.id] or nil
  if not entry then return end
  d.pending[msg.id] = nil
  if entry.timer then entry.timer:stop() end
  state.daemonBackoff = 1 -- 能正常回话 = 健康, 退避清零
  entry.cb(type(msg.result) == "table" and msg.result or { ok = false, error = "daemon-bad-reply" })
end

local startDaemon
startDaemon = function()
  if not PYTHON or state.daemon or not state.running then return false end
  if not hs.task or not hs.task.new then return false end
  local d = { ready = false, buf = "", pending = {}, nextId = 0 }
  local task = hs.task.new(PYTHON, function()
    if state.daemon == d then state.daemon = nil end
    local lost = d.pending
    d.pending = {}
    for _, entry in pairs(lost) do
      if entry.timer then entry.timer:stop() end
      pcall(entry.onLost, "exit")
    end
    if state.running then -- 退避重启: 1/2/4…30s; 进程不在了才起, 不会重复起
      state.daemonRestarts = state.daemonRestarts + 1
      local wait = state.daemonBackoff
      state.daemonBackoff = math.min(wait * 2, K.DAEMON_BACKOFF_MAX)
      if state.daemonRestartTimer then state.daemonRestartTimer:stop() end
      state.daemonRestartTimer = hs.timer.doAfter(wait, function()
        state.daemonRestartTimer = nil
        startDaemon()
      end)
    end
  end, function(_, stdout)
    if type(stdout) == "string" and stdout ~= "" then
      d.buf = d.buf .. stdout
      while true do
        local nl = d.buf:find("\n", 1, true)
        if not nl then break end
        local line = d.buf:sub(1, nl - 1)
        d.buf = d.buf:sub(nl + 1)
        pcall(daemonHandleLine, d, line)
      end
    end
    return true
  end, { BRIDGE_PATH, "serve" })
  if not task then return false end
  d.task = task
  state.daemon = d
  if not task:start() then state.daemon = nil; return false end
  return true
end

local function stopDaemon()
  if state.daemonRestartTimer then state.daemonRestartTimer:stop(); state.daemonRestartTimer = nil end
  local d = state.daemon
  state.daemon = nil
  if d then
    for _, entry in pairs(d.pending) do if entry.timer then entry.timer:stop() end end
    d.pending = {}
    if d.task then pcall(function() d.task:terminate() end) end
  end
end

local function daemonRequest(request, timeout, cb, onLost)
  local d = state.daemon
  if not d or not d.ready or not d.task then return false end
  local okRun, running = pcall(function() return d.task:isRunning() end)
  if not okRun or not running then return false end
  d.nextId = d.nextId + 1
  local id = d.nextId
  request.id = id
  local okJson, line = pcall(hs.json.encode, request)
  if not okJson or type(line) ~= "string" then return false end
  local entry = { cb = cb, onLost = onLost }
  entry.timer = hs.timer.doAfter(timeout, function()
    if d.pending[id] ~= entry then return end
    d.pending[id] = nil
    onLost("timeout")
  end)
  d.pending[id] = entry
  local okWrite = pcall(function() d.task:setInput(line .. "\n") end)
  if not okWrite then
    d.pending[id] = nil
    entry.timer:stop()
    return false
  end
  return true
end

-- probe/commit 优先走守护进程; via(kind) 报告实际通道(daemon/oneshot/fallback)
local function runBridgeFast(arguments, callback, via)
  local cmd = arguments[1]
  local request = nil
  if cmd == "probe" then
    request = { cmd = "probe", gesture = arguments[2] == "--gesture" and arguments[3] or nil }
  elseif cmd == "commit" then
    local geom, note = nil, nil
    for i, value in ipairs(arguments) do
      if value == "--geom" then geom = arguments[i + 1] end
      if value == "--" then note = arguments[i + 1]; break end
    end
    if note ~= nil then request = { cmd = "commit", geom = geom, note = note } end
  end
  if request then
    local function deliver(result)
      if type(result.archived) == "number" and result.archived > 0 then
        notify(T("bridge.archived", result.archived))
      end
      callback(result)
    end
    local sent = daemonRequest(request, cmd == "commit" and K.DAEMON_COMMIT_TIMEOUT or K.DAEMON_PROBE_TIMEOUT,
      function(result) if via then via("daemon") end; deliver(result) end,
      function(reason)
        if cmd == "probe" then
          if via then via("fallback") end
          if not runBridge(arguments, callback) then callback({ ok = false, error = "bridge-busy" }) end
        else
          if reason == "timeout" and state.daemon and state.daemon.task then
            pcall(function() state.daemon.task:terminate() end) -- 卡死了: 让它重启
          end
          if via then via("daemon") end
          callback({ ok = false, error = "commit-uncertain" })
        end
      end)
    if sent then return true end
  end
  if via then via("oneshot") end
  return runBridge(arguments, callback)
end

-- bridge 错误码 → 文案 key(strings.lua 里 "error.<code>")
local KNOWN_ERRORS = {
  ["no-selection"] = true, ["selection-offscreen"] = true,
  ["no-active-session"] = true, ["empty-ledger"] = true,
  ["stale-selection"] = true, ["no-pending-selection"] = true,
}

local function reportError(result)
  local key = result and result.error or "unknown"
  state.lastError = key
  if KNOWN_ERRORS[key] then notify(T("error." .. key))
  else notify(T("error.generic", tostring(key))) end
end

local function writeWindowFrame(frame)
  local data = readJson(STATE_PATH) or {}
  local current = data.window_frame
  local nextFrame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
  if sameFrame(current, nextFrame, 0.1) then return false end
  data.window_frame = nextFrame
  data.hs_updated_at = os.date("%Y-%m-%d %H:%M:%S")
  hs.json.write(data, STATE_PATH, true, true)
  return true
end

-- WP7 dynamic vertical calibration (2026-11-25, rev B after the live
-- review). The bridge stamps one coherent snapshot (session frame, window
-- size, grid, split flag, ts) into iterm_state.json → metrics at probe time.
--   top   = frame.h - (sessionY + sessionH) + ITERM_V_MARGIN
-- Session frames use iTerm2's bottom-left origin, so chrome *below* the
-- session (bottom status/tab bar) lives in sessionY and cancels out; only
-- chrome above the session (title/tab bar) lands in `top`.
--   cellH: iTerm2 floors the row count, so the session box carries up to one
-- cell of slop and plain division reads slightly high. When the box is within
-- MAX_CALIBRATED_SLOP of CALIBRATED_CELL_H we snap to the calibrated value —
-- exact on the known home-machine samples while bounding any false-snap drift to
-- 2.5pt over the whole grid. Otherwise the measurement wins.
-- Returns { top, cellH } or nil; nil on any doubt — metrics missing or
-- malformed (old bridge / API hiccup), split pane, snapshot stale (stored
-- window size no longer matches the live Hammerspoon frame; covers resize
-- and fullscreen — a font change with no resize still needs a fresh ⌘⇧A),
-- or implausible top offset — so the calibrated constants keep working
-- exactly as before WP7.
local function verticalFromMetrics(frame, grid, metrics)
  if type(metrics) ~= "table" then return nil, "missing" end
  if metrics.split ~= false then return nil, "split" end -- true, or unknown/old format
  local sf, ws = metrics.session_frame, metrics.window_size
  if type(sf) ~= "table" or type(ws) ~= "table" then return nil, "malformed" end
  local y, h = tonumber(sf.y), tonumber(sf.h)
  local winW, winH = tonumber(ws.w), tonumber(ws.h)
  local mg = metrics.grid
  local rows = tonumber(type(mg) == "table" and mg.rows or (grid and grid.rows))
  if not y or not h or not winW or not winH or not rows or rows <= 0 then
    return nil, "malformed"
  end
  if math.abs(frame.w - winW) > 2 or math.abs(frame.h - winH) > 2 then
    return nil, "window-size"
  end
  local usable = h - 2 * ITERM_V_MARGIN
  if usable <= 0 then return nil, "malformed" end
  local topOuter = frame.h - (y + h)
  if topOuter < -1 or topOuter > 100 then return nil, "top-range" end
  local cellH = usable / rows
  local slop = usable - rows * CALIBRATED_CELL_H
  if slop >= -0.5 and slop <= MAX_CALIBRATED_SLOP then
    cellH = CALIBRATED_CELL_H
  end
  return { top = math.max(topOuter, 0) + ITERM_V_MARGIN, cellH = cellH }
end

-- Preferred WP7 source (rev D): the selected text's AXBoundsForRange gives
-- an actual row rectangle in the same global coordinate system as hs.window.
-- The bridge/API geometry remains below as a defensive fallback only.
-- Shared validity gate for a stored vertical measurement: same grid rows,
-- same window size, same session box (when metrics can tell), sane numbers.
local function storedVertical(frame, grid, stored, metrics)
  local rows = tonumber(stored.grid_rows)
  local top = tonumber(stored.top)
  local cellH = tonumber(stored.cell_h)
  local size = stored.window_size
  if not rows or not top or not cellH or type(size) ~= "table"
      or not tonumber(size.w) or not tonumber(size.h) then
    return nil, "malformed"
  end
  if rows ~= tonumber(grid and grid.rows) then return nil, "rows" end
  if math.abs(frame.w - tonumber(size.w)) > 2
      or math.abs(frame.h - tonumber(size.h)) > 2 then
    return nil, "window-size"
  end
  if fingerprintChanged(stored.session_frame, metrics) then
    return nil, "frame-changed"
  end
  if top < -1 or top > 200 or cellH < 8 or cellH > 60 then return nil, "range" end
  return { top = math.max(top, 0), cellH = cellH }
end

local function verticalFromAccessibility(frame, grid, calibration, sessionId, metrics)
  if type(calibration) ~= "table" or calibration.source ~= "AXBoundsForRange" then
    return nil, "missing"
  end
  if calibration.session_id ~= sessionId then return nil, "session" end
  return storedVertical(frame, grid, calibration, metrics)
end

-- 同窗形 last-good: 换会话(新 tab)后 AX 标定按会话作废, 但窗形没变时上次量准
-- 的 top/cellH 依旧比写死常数可信。
local function verticalFromLastGood(frame, grid, lastGood, metrics)
  if type(lastGood) ~= "table" then return nil, "missing" end
  return storedVertical(frame, grid, lastGood, metrics)
end

-- Vertical precedence (rev D): manual `padding_override` from
-- iterm_state.json > per-selection AX calibration > runtime API metrics >
-- baked-in DEFAULT_PADDING. The
-- override accepts pad_left / pad_right / pad_top / pad_bottom / cell_h;
-- any *vertical* key switches the vertical axis fully to manual (pre-WP7
-- arithmetic, missing keys filled from DEFAULT_PADDING, cell_h winning
-- outright when given). The legacy `padding` key is deliberately ignored:
-- upgraded installs carry it as residue of the 11/16 calibration and it
-- would otherwise permanently mask the dynamic path.
local function cellGeometry(frame, grid, override, metrics, axCalibration, sessionId, lastGood)
  local ov = type(override) == "table" and override or {}
  local left = ov.pad_left or DEFAULT_PADDING.pad_left
  local right = ov.pad_right or DEFAULT_PADDING.pad_right
  local top, cellH, source
  local reject = {}
  if ov.pad_top ~= nil or ov.pad_bottom ~= nil or ov.cell_h ~= nil then
    top = ov.pad_top or DEFAULT_PADDING.pad_top
    local bottom = ov.pad_bottom or DEFAULT_PADDING.pad_bottom
    cellH = ov.cell_h or ((frame.h - top - bottom) / grid.rows)
    source = "override"
  else
    local dynamic
    dynamic, reject.ax = verticalFromAccessibility(frame, grid, axCalibration, sessionId, metrics)
    source = "ax"
    if not dynamic then
      dynamic, reject.metrics = verticalFromMetrics(frame, grid, metrics)
      source = "metrics"
    end
    if not dynamic then
      dynamic, reject.last_good = verticalFromLastGood(frame, grid, lastGood, metrics)
      source = "last_good"
    end
    if dynamic then
      top, cellH = dynamic.top, dynamic.cellH
    else
      -- 最后防线(见 DEFAULT_PADDING 注释): 命中即该查, 诊断记 warn
      top = DEFAULT_PADDING.pad_top
      cellH = (frame.h - top - DEFAULT_PADDING.pad_bottom) / grid.rows
      source = "default"
    end
  end
  return {
    left = left,
    top = top,
    cols = grid.cols,
    cellW = (frame.w - left - right) / grid.cols,
    cellH = cellH,
    source = source,
    reject = reject,
  }
end

local function trackingDelta(tracking)
  return tonumber(type(tracking) == "table" and tracking.visible_delta) or 0
end

local function shiftedCoord(coord, delta)
  if delta == 0 or type(coord) ~= "table" then return coord end
  local function shiftEndpoint(endpoint)
    if endpoint.col ~= nil then
      return {
        col = endpoint.col,
        visible_row = (tonumber(endpoint.visible_row) or 0) + delta,
      }
    end
    return { endpoint[1], (tonumber(endpoint[2]) or 0) + delta }
  end
  return {
    start = shiftEndpoint(coord.start),
    ["end"] = shiftEndpoint(coord["end"]),
  }
end

local function anchorRows(anchor, geometry, tracking)
  local coord = shiftedCoord(anchor.coord, trackingDelta(tracking))
  local startCol, startRow = endpointCoord(coord.start)
  local endCol, endRow = endpointCoord(coord["end"])
  if not tonumber(startCol) or not tonumber(startRow)
      or not tonumber(endCol) or not tonumber(endRow) then
    return nil, nil
  end
  local firstRow = math.max(0, math.floor(math.min(startRow, endRow)))
  local lastRow = math.min(geometry.rows - 1, math.floor(math.max(startRow, endRow)))
  if lastRow < firstRow then return nil, nil end
  return firstRow, lastRow
end

local function fullRowSpans(anchor, geometry, tracking)
  local firstRow, lastRow = anchorRows(anchor, geometry, tracking)
  if not firstRow then return nil end
  local spans = {}
  for row = firstRow, lastRow do
    table.insert(spans, {
      visible_row = row,
      x = geometry.left,
      w = geometry.cols * geometry.cellW,
      source = "legacy-full-row",
    })
  end
  return spans
end

local function selectionSpansForRender(anchor, windowFrame, geometry, tracking)
  local stored = anchor.selection_spans
  if type(stored) ~= "table" or type(stored.rows) ~= "table" then
    return fullRowSpans(anchor, geometry, tracking)
  end

  local delta = trackingDelta(tracking)

  local size = stored.window_size
  local sizeMatches = type(size) == "table" and tonumber(size.w) and tonumber(size.h)
      and math.abs(windowFrame.w - tonumber(size.w)) <= 2
      and math.abs(windowFrame.h - tonumber(size.h)) <= 2
  if sizeMatches then
    local spans = {}
    for _, raw in ipairs(stored.rows) do
      local row = tonumber(raw.visible_row)
      if row then row = row + delta end
      local x, width = tonumber(raw.x), tonumber(raw.w)
      if row and x and width and width > 0
          and row >= 0 and row < geometry.rows then
        x = math.max(0, math.min(x, windowFrame.w - 1))
        width = math.max(1, math.min(width, windowFrame.w - x))
        table.insert(spans, {
          visible_row = math.floor(row),
          x = x,
          w = width,
          source = raw.source or "stored-span",
        })
      end
    end
    if #spans > 0 then return spans end
  end

  -- A new-format anchor whose pixel evidence went stale still has exact
  -- terminal endpoints. Rebuild the Google-Docs-style first/middle/last-row
  -- spans against the current grid rather than expanding back to whole rows.
  local right = windowFrame.w - geometry.left - geometry.cols * geometry.cellW
  return gridSelectionSpans(
    shiftedCoord(anchor.coord, delta), windowFrame,
    { cols = geometry.cols, rows = geometry.rows },
    { pad_left = geometry.left, pad_right = right }
  ) or fullRowSpans(anchor, geometry, tracking)
end

-- UX#9: 旧版是 0.12s **尾沿防抖**(每来一次就重置)。tracker 提到 ~14Hz 后
-- 判决间隔 0.07s < 0.12s, 持续滚动期间会一帧都不画。改为节流: 已有待办就
-- 合并; 距上一帧不足 K.REFRESH_MIN_GAP 才等, 否则下一拍立即画。
K.REFRESH_MIN_GAP = 0.05
local function clockNow()
  local f = hs.timer and hs.timer.secondsSinceEpoch
  return f and f() or os.time()
end

-- UX#14 (2026-12-03): 点本方 canvas(高亮/卡片)会让 iTerm 短暂丢焦点, 两条清屏路
-- (windowUnfocused→applyUnfocus / M.refresh 找不到焦点窗) 随即把高亮+便签全清。
-- 本方点击后 K.OWN_CLICK_WINDOW 内、且前台仍是 HS/iTerm → 视为"自己点的", 不清。
-- 真点外面(前台别的 app 或超时)照清。另记一笔清屏诊断(只有枚举和数字)。
K.OWN_CLICK_WINDOW = 0.6
K.FOCUS_SETTLE = 0.15
K.FOCUS_SETTLE_TRIES = 2
K.FOCUS_CLEAR_PATH = RUNTIME .. "/diag/focus_clear.jsonl"
function K.noteOwnClick() state.ownClickAt = clockNow() end
-- 流程回调错误详文: 只落本机 runtime/flow_errors.log(不在 diag/ 下, 不随导出)
K.FLOW_ERROR_LOG = RUNTIME .. "/flow_errors.log"
-- 测试口: 指定回调在执行前/后抛错(生产里恒为 nil, 一次比较)
function K.fault(name, when)
  local f = K.testFault
  if f and f.name == name and f.when == when then K.testFault = nil; error("injected-" .. name .. "-" .. when) end
end
function K.flowErrorLog(err)
  pcall(function()
    local f = io.open(K.FLOW_ERROR_LOG, "a")
    if not f then return end
    f:write(os.date("%Y-%m-%d %H:%M:%S "), tostring(err), "\n")
    f:close()
  end)
  pcall(function() print("[bianqian] flow error: " .. tostring(err)) end)
end
function K.frontKind(bundle)
  if bundle == nil then
    local ok, app = pcall(function() return hs.application.frontmostApplication() end)
    bundle = ok and app and app:bundleID() or nil
  end
  if bundle == ITERM_BUNDLE_ID then return "iterm" end
  if bundle == HAMMERSPOON_BUNDLE_ID then return "hammerspoon" end
  return bundle and "other" or "none"
end
function K.sinceOwnClick()
  return state.ownClickAt and (clockNow() - state.ownClickAt) or nil
end
function K.ownClickHolds(kind)
  local since = K.sinceOwnClick()
  return since ~= nil and since <= K.OWN_CLICK_WINDOW and (kind == "iterm" or kind == "hammerspoon")
end
-- 还焦点是一次对 iTerm 的同步 AX: 建签流程里(probe 在途/窗口期/输入窗开着)一律不还(评审裁)
function K.focusReturnBlocked()
  return state.refreshHold or state.dialogGuard -- 输入窗开着必有 dialogGuard
end
function K.focusClearDiag(path, kind)
  local since = K.sinceOwnClick()
  local line = string.format('{"v":1,"t":%d,"path":"%s","front":"%s","since_click_ms":%s}\n',
    math.floor(clockNow()), path, kind,
    since and string.format("%d", math.floor(since * 1000 + 0.5)) or "null")
  pcall(function()
    local f = io.open(K.FOCUS_CLEAR_PATH, "a")
    if not f then return end
    f:write(line)
    local size = f:seek("end")
    f:close()
    if size and size > 16 * 1024 then -- 只留最近 50 条
      local lines = {}
      for l in io.lines(K.FOCUS_CLEAR_PATH) do table.insert(lines, l) end
      local out = io.open(K.FOCUS_CLEAR_PATH, "w")
      if out then
        for i = math.max(1, #lines - 49), #lines do out:write(lines[i], "\n") end
        out:close()
      end
    end
  end)
end

-- UX#10d: probe 在途时 iTerm 可能正忙着给冷连接发 cookie, 此时任何对 iTerm
-- 的 AX(refresh 里的 window:frame() 等)都会同步挂住 HS 整个主线程。所以建签
-- 流程把 refresh 挂起(state.refreshHold), 只记"欠一次", probe 落定/窗关再补。
local function scheduleRefresh()
  if state.refreshHold then state.refreshOwed = true; return end
  if state.refreshTimer then return end
  local wait = math.max(0, (state.lastRefreshAt or 0) + K.REFRESH_MIN_GAP - clockNow())
  state.refreshTimer = hs.timer.doAfter(wait, function()
    state.refreshTimer = nil
    local t0 = clockNow()
    state.lastRefreshAt = t0
    M.refresh()
    if state.refreshCostSink then state.refreshCostSink(clockNow() - t0) end
  end)
end

-- UX#10e: 挂起覆盖整个便签窗口期(probe 发出 → 流程终结)。保险丝 30s: 只释放
-- hold + 记账(hold_fuse_fired), 不碰流程其他状态; 触发 = 终结路径漏了一条。
-- 每次正常释放都拆掉保险丝, 不许残留定时器。—— 2026-12-03
K.REFRESH_HOLD_FUSE = 30
local function releaseRefreshHold()
  if state.refreshHoldFuse then state.refreshHoldFuse:stop(); state.refreshHoldFuse = nil end
  if not state.refreshHold then return end
  state.refreshHold = false
  if state.refreshOwed then
    state.refreshOwed = false
    scheduleRefresh() -- M.refresh 自己重新取窗口帧: 补画用的是新鲜帧
  end
end
-- 10e-fuse 追缉(12/03): 用户 12:02:27 那单写了 >30s, 保险丝在窗开着时放闸
-- (refresh_max_ms=2 即窗口期里跑了一次 refresh)。窗开着 = 她在写, 合法;
-- 保险丝只认"没有输入窗的悬空 hold", 窗在就重装, 不计数。
function K.armHoldFuse()
  state.refreshHoldFuse = hs.timer.doAfter(K.REFRESH_HOLD_FUSE, function()
    state.refreshHoldFuse = nil
    if not state.refreshHold then return end
    if state.notePrompt then K.armHoldFuse(); return end
    state.holdFuseFired = (state.holdFuseFired or 0) + 1
    releaseRefreshHold()
  end)
end
function K.holdRefresh()
  if state.refreshHoldFuse then state.refreshHoldFuse:stop() end
  state.refreshHold = true
  K.armHoldFuse()
end

local setHotkeysEnabled
local closeSettings -- WP10, 定义在菜单栏小面板段; addHotkey 先用到

local function stopTracker()
  state.trackerGeneration = state.trackerGeneration + 1
  if state.trackerTask and state.trackerTask:isRunning() then
    state.trackerTask:terminate()
  end
  state.trackerTask = nil
  state.trackerSessionId = nil
end

local function ensureTracker(sessionId, anchors)
  if not PYTHON or not sessionId or #anchors == 0 then
    stopTracker()
    return false
  end
  if state.trackerTask and state.trackerTask:isRunning()
      and state.trackerSessionId == sessionId then
    return true
  end
  stopTracker()
  state.trackerGeneration = state.trackerGeneration + 1
  local generation = state.trackerGeneration
  state.trackerSessionId = sessionId
  state.trackerTask = hs.task.new(PYTHON, function()
    if generation ~= state.trackerGeneration then return end
    state.trackerTask = nil
    state.trackerSessionId = nil
    -- Recover from an iTerm API reconnect without spinning. Empty-ledger
    -- exits are harmless: refresh sees zero anchors and leaves it stopped.
    if state.running then
      hs.timer.doAfter(1.0, function()
        if state.running and generation == state.trackerGeneration then
          scheduleRefresh()
        end
      end)
    end
  end, { BRIDGE_PATH, "watch", sessionId })
  if not state.trackerTask or not state.trackerTask:start() then
    state.trackerTask = nil
    state.trackerSessionId = nil
    return false
  end
  return true
end

local function toggleAnchor(anchorId)
  state.expanded[anchorId] = not (state.expanded[anchorId] == true)
  scheduleRefresh()
end

local function anchorsChanged(paths)
  for _, path in ipairs(paths or {}) do
    if path == ANCHORS_PATH or path == STATE_PATH then
      scheduleRefresh()
      return
    end
  end
end

-- UX#6 层级案 A 案(评审裁 11/30): 锚 canvas 在 overlay(102) 层, 比输入窗
-- 和 IME 候选窗都高。层级一根手指不碰, 改为输入窗开着时与其相交的锚
-- canvas 不画——它们本来就该被窗盖住, 视觉零损失, IME 红线零风险。
local function hiddenByNotePrompt(rect)
  local prompt = state.notePrompt
  local f = prompt and prompt.frame
  if not f or type(rect) ~= "table" then return false end
  return rect.x < f.x + f.w and rect.x + rect.w > f.x
      and rect.y < f.y + f.h and rect.y + rect.h > f.y
end

local function colorKey(color)
  if type(color) ~= "table" then return tostring(color) end
  local parts = {}
  for k, v in pairs(color) do table.insert(parts, tostring(k) .. "=" .. tostring(v)) end
  table.sort(parts)
  return table.concat(parts, ",")
end

-- UX#9: 先算"画什么"(plan), 再决定新建还是平移复用已有 canvas。
local function planHighlights(anchor, windowFrame, geometry, marker, tracking)
  local spans = selectionSpansForRender(anchor, windowFrame, geometry, tracking)
  if not spans then return nil end
  local items = {}
  for _, span in ipairs(spans) do
    local visualX = tonumber(span.x)
    local visualW = tonumber(span.w)
    local row = tonumber(span.visible_row)
    if visualX and visualW and row then
      visualW = math.max(1, math.min(visualW, windowFrame.w - visualX))
      local hitW = math.min(math.max(visualW, MIN_HIGHLIGHT_HIT_WIDTH), windowFrame.w)
      local hitX = visualX - (hitW - visualW) / 2
      hitX = math.max(0, math.min(hitX, windowFrame.w - hitW))
      local visualOffset = visualX - hitX
      local elements = {
        {
          type = "rectangle",
          id = "hit-" .. anchor.id .. "-" .. tostring(row),
          frame = { x = 0, y = 0, w = hitW, h = geometry.cellH },
          action = "fill",
          fillColor = { white = 1, alpha = 0.001 },
          trackMouseDown = true,
          trackMouseByBounds = true,
        },
      }
      local element = {
      type = "rectangle",
      id = "highlight-" .. anchor.id .. "-" .. tostring(row),
      frame = {
        x = visualOffset,
        y = 1,
        w = visualW,
        h = geometry.cellH - 2,
      },
      trackMouseDown = true,
      trackMouseByBounds = true,
      }
      if marker.mode == "fill" then
        element.action = "fill"
        element.fillColor = marker.color
      else
        element.action = "stroke"
        element.strokeColor = marker.color
        element.strokeWidth = marker.stroke_width
      end
      table.insert(elements, element)
      local rect = {
        x = windowFrame.x + hitX,
        y = windowFrame.y + geometry.top + row * geometry.cellH,
        w = hitW,
        h = geometry.cellH,
      }
      if hiddenByNotePrompt(rect) then goto continue end
      table.insert(items, {
        rect = rect, elements = elements,
        -- 除 y 以外的一切外观: 相同才允许平移复用
        sig = table.concat({
          string.format("%.2f|%.2f|%.2f|%.2f|%.2f", rect.x, rect.w, rect.h,
            visualOffset, visualW),
          tostring(marker.mode), tostring(marker.stroke_width),
          colorKey(marker.color),
        }, "#"),
      })
    end
    ::continue::
  end
  if #items == 0 then return nil end
  return items
end

local function createHighlightCanvases(anchor, items)
  local canvases = {}
  for _, item in ipairs(items) do
    local canvas = hs.canvas.new(item.rect)
      :level(hs.canvas.windowLevels.overlay)
      :behavior({ "canJoinAllSpaces", "stationary" })
      :appendElements(table.unpack(item.elements))
      :mouseCallback(function(_, message)
        if message == "mouseDown" then K.noteOwnClick(); toggleAnchor(anchor.id) end
      end)
      :clickActivating(false)
      :show()
    table.insert(canvases, canvas)
  end
  return canvases
end

-- 外观完全相同、每行位移一致 → 把已有 canvas 平移过去(不删不建)。
local function reuseShifted(previous, items)
  if type(previous) ~= "table" or type(previous.items) ~= "table"
      or #previous.items ~= #items or #previous.canvases ~= #items then
    return false
  end
  local dy = nil
  for i, item in ipairs(items) do
    local old = previous.items[i]
    if old.sig ~= item.sig then return false end
    local step = item.rect.y - old.rect.y
    if dy == nil then dy = step elseif math.abs(step - dy) > 0.01 then return false end
  end
  local ok = pcall(function()
    for i, canvas in ipairs(previous.canvases) do
      if dy ~= 0 or previous.shifted then
        canvas:topLeft({ x = items[i].rect.x, y = items[i].rect.y })
      end
      if previous.hidden then canvas:show() end
    end
  end)
  return ok
end

-- UX#8 (2026-12-01, 评审批): 卡片摆放。旧版"摆下方, 放不下就夹到窗底":
-- 卡片高 148pt≈7 行, 正好罩住 CC 常用的屏底选区带 → 高亮上移几行, 卡片仍
-- 被夹紧线钉在窗底(还压住高亮)。现在: 下方放得下 → 贴最后一个 span 下沿;
-- 放不下 → 翻到第一个 span 上方; 都放不下(窗太矮)才夹紧。四边一律夹在窗内。
-- spans: 窗口相对 x/w + visible_row(只含当前可见行, partial 时锚可见部分)。
local NOTE_CARD_SIZE = { w = 320, h = 148 }
local NOTE_CARD_MARGIN = 4
local NOTE_CARD_GAP = 2

local function noteCardFrame(spans, windowFrame, geometry, size)
  size = size or NOTE_CARD_SIZE
  if type(spans) ~= "table" or #spans == 0 then return nil end
  local first, last = spans[1], spans[#spans]
  for _, span in ipairs(spans) do
    if span.visible_row < first.visible_row then first = span end
    if span.visible_row > last.visible_row then last = span end
  end
  local wf, m = windowFrame, NOTE_CARD_MARGIN
  local minX, maxX = wf.x + m, wf.x + wf.w - size.w - m
  local minY, maxY = wf.y + m, wf.y + wf.h - size.h - m
  local function clampX(x) return math.max(minX, math.min(x, math.max(minX, maxX))) end
  local belowY = wf.y + geometry.top + (last.visible_row + 1) * geometry.cellH + NOTE_CARD_GAP
  if belowY <= maxY then
    return { x = clampX(wf.x + last.x + last.w), y = belowY,
             w = size.w, h = size.h, placement = "below" }
  end
  local aboveY = wf.y + geometry.top + first.visible_row * geometry.cellH
      - NOTE_CARD_GAP - size.h
  if aboveY >= minY then
    return { x = clampX(wf.x + first.x), y = aboveY,
             w = size.w, h = size.h, placement = "above" }
  end
  return { x = clampX(wf.x + last.x + last.w),
           y = math.max(minY, math.min(belowY, math.max(minY, maxY))),
           w = size.w, h = size.h, placement = "clamped" }
end

-- UX#13 (2026-12-02, 评审批): 收起与删除分家。旧版右上角实心红 × 一点即删、无确认,
-- 长得像关窗干的是毁灭性的事。现在: 右上角中性 "−" = 收起(内容原样, 点高亮再展开);
-- 右下角描边垃圾桶 = 删除, 两步确认——第一次点原地变红色"删除？"胶囊, 3 秒内再点
-- 才删, 超时复原。两态共用同一个固定框, 卡片和正文区尺寸不跳。悬停时底部一行说明。
K.DELETE_CONFIRM_SECONDS = 3
state.deleteArmed = {}
-- 元素下标(elementAttribute 按下标改): 1 底 2 正文 3 收起底 4 收起字 5 删除底 6 删除字 7 说明
K.CARD = { bg = 1, content = 2, minimize = 3, minimizeLabel = 4, delete = 5, deleteLabel = 6, hint = 7 }

function K.deleteArmedNow(anchorId)
  local deadline = state.deleteArmed[anchorId]
  return deadline ~= nil and clockNow() < deadline
end

function K.paintDelete(canvas, armed)
  if not canvas then return end
  pcall(function()
    canvas:elementAttribute(K.CARD.delete, "fillColor", armed and COLORS.delete or COLORS.paper)
    canvas:elementAttribute(K.CARD.delete, "strokeColor", armed and COLORS.delete or COLORS.paperStroke)
    canvas:elementAttribute(K.CARD.deleteLabel, "text", armed and T("card.delete_confirm") or "🗑")
    canvas:elementAttribute(K.CARD.deleteLabel, "textColor", armed and { white = 1 } or COLORS.ink)
    canvas:elementAttribute(K.CARD.hint, "text", armed and T("card.delete_again") or "")
  end)
end

local function makeNoteCanvas(anchor, sessionId, windowFrame, geometry, tracking)
  local spans = selectionSpansForRender(anchor, windowFrame, geometry, tracking)
  if not spans or #spans == 0 then
    -- 没有像素证据: 用终点格子拼一个零宽 span, 走同一套摆放
    local endCol, endRow = endpointCoord(shiftedCoord(anchor.coord, trackingDelta(tracking))["end"])
    spans = { { visible_row = endRow, x = geometry.left + endCol * geometry.cellW, w = 0 } }
  end
  local card = noteCardFrame(spans, windowFrame, geometry)
  if not card then return nil end
  local width, height, x, y = card.w, card.h, card.x, card.y

  local quote = tostring(anchor.quote or ""):gsub("\n", " ")
  local note = tostring(anchor.note or "")
  local armed = K.deleteArmedNow(anchor.id)
  local deleteFrame = { x = width - 96, y = height - 34, w = 84, h = 24 } -- 两态同框
  local elements = {
    {
      type = "rectangle", id = "toggle", action = "strokeAndFill",
      fillColor = COLORS.paper, strokeColor = COLORS.paperStroke,
      strokeWidth = 2, roundedRectRadii = { xRadius = 12, yRadius = 12 },
      trackMouseDown = true, trackMouseByBounds = true,
    },
    {
      type = "text", id = "content", frame = { x = 16, y = 12, w = width - 56, h = height - 52 },
      text = "“" .. quote .. "”\n\n" .. note, textColor = COLORS.ink,
      textSize = 14, textFont = ".AppleSystemUIFont",
    },
    {
      type = "rectangle", id = "minimize", frame = { x = width - 42, y = 9, w = 30, h = 30 },
      action = "fill", fillColor = COLORS.button,
      roundedRectRadii = { xRadius = 8, yRadius = 8 },
      trackMouseDown = true, trackMouseByBounds = true, trackMouseEnterExit = true,
    },
    {
      type = "text", id = "minimizeLabel", frame = { x = width - 42, y = 9, w = 30, h = 26 },
      text = "−", textAlignment = "center", textColor = COLORS.ink, textSize = 20,
    },
    {
      type = "rectangle", id = "delete", frame = deleteFrame, action = "strokeAndFill",
      fillColor = armed and COLORS.delete or COLORS.paper,
      strokeColor = armed and COLORS.delete or COLORS.paperStroke, strokeWidth = 1,
      roundedRectRadii = { xRadius = 12, yRadius = 12 },
      trackMouseDown = true, trackMouseByBounds = true, trackMouseEnterExit = true,
    },
    {
      type = "text", id = "deleteLabel",
      frame = { x = deleteFrame.x, y = deleteFrame.y + 3, w = deleteFrame.w, h = deleteFrame.h - 4 },
      text = armed and T("card.delete_confirm") or "🗑", textAlignment = "center",
      textColor = armed and { white = 1 } or COLORS.ink, textSize = 13,
    },
    {
      type = "text", id = "hint", frame = { x = 16, y = height - 30, w = width - 124, h = 20 },
      text = armed and T("card.delete_again") or "", textColor = COLORS.muted, textSize = 11,
    },
  }

  if hiddenByNotePrompt({ x = x, y = y, w = width, h = height }) then return nil end
  local canvas
  canvas = hs.canvas.new({ x = x, y = y, w = width, h = height })
    :level(hs.canvas.windowLevels.overlay)
    :behavior({ "canJoinAllSpaces", "stationary" })
    :appendElements(table.unpack(elements))
    :mouseCallback(function(_, message, id)
      if message == "mouseEnter" or message == "mouseExit" then
        if K.deleteArmedNow(anchor.id) then return end -- 胶囊态说明不被覆盖
        local text = ""
        if message == "mouseEnter" and id == "minimize" then text = T("card.minimize_hint")
        elseif message == "mouseEnter" and id == "delete" then text = T("card.delete_hint") end
        pcall(function() canvas:elementAttribute(K.CARD.hint, "text", text) end)
        return
      end
      if message ~= "mouseDown" then return end
      K.noteOwnClick()
      if id == "delete" then
        if not K.deleteArmedNow(anchor.id) then
          -- 第一次: 原地变"删除？"胶囊, 3 秒内再点才删; 超时复原
          local deadline = clockNow() + K.DELETE_CONFIRM_SECONDS
          state.deleteArmed[anchor.id] = deadline
          K.paintDelete(canvas, true)
          hs.timer.doAfter(K.DELETE_CONFIRM_SECONDS, function()
            if state.deleteArmed[anchor.id] ~= deadline then return end
            state.deleteArmed[anchor.id] = nil
            local current = state.noteCanvases[anchor.id]
            K.paintDelete(current, false)
          end)
          return
        end
        state.deleteArmed[anchor.id] = nil
        runBridge({ "delete", sessionId, anchor.id }, function(result)
          if result.ok then state.expanded[anchor.id] = nil; scheduleRefresh()
          else reportError(result) end
        end)
      elseif id == "minimize" or id == "toggle" then
        state.deleteArmed[anchor.id] = nil
        toggleAnchor(anchor.id)
      end
    end)
    :clickActivating(false)
    :show()
  return canvas
end

-- UX#7 (2026-12-01): 落锚时重定位结论是否允许画。
-- unchanged/moved = 坐标已对准当前屏; legacy/skipped/缺省 = 无从判断, 维持旧行为。
local function relocationDrawable(anchor)
  local relocation = type(anchor) == "table" and anchor.capture_relocation or nil
  local status = type(relocation) == "table" and relocation.status or nil
  return not (status == "stale" or status == "hidden" or status == "dead")
end

local onVerdict, applyPrediction, benchRecord -- UX#9, 定义见下

local function renderAnchors(frame, stateData, anchors)
  local started = clockNow()
  -- 留住上一帧的高亮 canvas 以便平移复用; 卡片/展示层照旧重建
  local previous = {}
  for id, canvases in pairs(state.highlightCanvases) do
    previous[id] = { canvases = canvases, items = state.highlightItems[id],
                     shifted = state.predictedDy ~= 0, hidden = state.predictHidden }
  end
  destroyCanvas(state.displayCanvas)
  state.displayCanvas = nil
  for _, canvas in pairs(state.noteCanvases) do destroyCanvas(canvas) end
  state.noteCanvases = {}
  state.highlightCanvases = {}
  state.highlightItems = {}
  state.dyBeforeRender = state.predictedDy -- 9c: 墙刹回位幅度(vp_snap_max)
  state.predictedDy = 0
  state.predictHidden = false
  local reused, created = 0, 0
  local function finish()
    for _, old in pairs(previous) do
      for _, canvas in ipairs(old.canvases) do destroyCanvas(canvas) end
    end
    if benchRecord then benchRecord(stateData, started, reused, created) end
  end
  if #anchors == 0 then state.renderGeometry = nil; finish(); return true end
  local geometry = cellGeometry(
    frame, stateData.grid, stateData.padding_override, stateData.metrics,
    stateData.ax_calibration, stateData.session_id, stateData.last_good_vertical
  )
  geometry.rows = stateData.grid.rows
  local marker = markerAppearance()
  local tracker = stateData.scroll_tracking
  local tracked = type(tracker) == "table"
      and tracker.session_id == stateData.session_id
      and type(tracker.anchors) == "table"
  state.renderGeometry = { frame = frame, top = geometry.top, cellH = geometry.cellH,
                           rows = geometry.rows }
  if onVerdict then onVerdict(tracked and tracker or nil, geometry) end
  for _, anchor in ipairs(anchors) do
    local tracking = tracked and tracker.anchors[anchor.id] or nil
    local status = type(tracking) == "table" and tracking.status or nil
    local mayRender = status == nil or status == "legacy"
        or status == "visible" or status == "partial"
    -- UX#7: tracker 尚未判过这条新锚(nil)时, 以落锚时重定位的结论为准——
    -- 当时就认不出原文(stale/hidden/dead)的, 宁不画, 不按捕获坐标画错位条。
    if status == nil and not relocationDrawable(anchor) then mayRender = false end
    local items = mayRender and planHighlights(anchor, frame, geometry, marker, tracking) or nil
    local highlights = nil
    if items then
      local old = previous[anchor.id]
      if old and reuseShifted(old, items) then
        highlights = old.canvases
        previous[anchor.id] = nil
        reused = reused + #items
      else
        highlights = createHighlightCanvases(anchor, items)
        created = created + #items
      end
      state.highlightCanvases[anchor.id] = highlights
      state.highlightItems[anchor.id] = items
    end
    if highlights and state.expanded[anchor.id] == true then
      state.noteCanvases[anchor.id] = makeNoteCanvas(
        anchor, stateData.session_id, frame, geometry, tracking
      )
      local card = state.noteCanvases[anchor.id]
      if card and card.frame then
        local ok, f = pcall(function() return card:frame() end)
        if ok and type(f) == "table" then
          state.noteBase = state.noteBase or {}
          state.noteBase[anchor.id] = { x = f.x, y = f.y, w = f.w, h = f.h }
        end
      end
    end
  end
  finish()
  -- 判决之后仍在路上的滚轮(采样时刻之后的)接着预测, 不丢不重
  if applyPrediction then applyPrediction() end
  return true
end

-- —— UX#9 滚轮本地预测 + 轮询校准 ————————————————————————————————
-- 滚轮一到, 按"累计滚动量 × 自校准增益"把已画好的高亮/卡片整行平移(只挪
-- canvas, 零 RPC); tracker 判决一到就按权威位置重画, 预测清零, 只把**采样
-- 时刻之后**的滚轮接着预测(不丢不重)。护栏: 只在锚在画、tracker active、非
-- alternate/viewport_search 时预测; 撞历史顶/底不猜; 末次滚轮后
-- K.PREDICT_TIMEOUT 内没等到判决就回权威位置; 增益夹在默认值 1/4~4 倍。
K.PREDICT_TIMEOUT = 0.4
K.SCROLL_HINT_PATH = RUNTIME .. "/scroll_hint"
K.SCROLL_HINT_GAP = 0.2
K.BENCH_FLAG_PATH = RUNTIME .. "/diag/bench"
K.RENDER_TIMING_PATH = RUNTIME .. "/diag/render_timing.jsonl"
K.GAIN_SPAN = 4

state.scrollEvents = {}
state.scrollGain = { line = nil, point = nil, sign = 1, flips = 0 }
-- UX#9b (12/03): CC 全屏渲染(alternate screen)下 tracker 走 viewport 整屏搜,
-- first_visible 永远不动, CC 自己在同一批物理行上重绘。这里另开一桶增益, 观测改用
-- "两次判决间同时可见的锚 visible_delta 变化(全体一致才算)"; 冷启动 ≥2 次一致观测
-- 才出手; 没有 room_up/down, 改为"吃了滚轮锚却没动 = 该方向撞墙, 反向解除"。
-- 嵌套 vim/less(alternate_screen)、split 照拦不动。
state.scrollGainVp = { line = nil, point = nil, sign = 1, flips = 0, obs = 0 }
K.VP_COLD_OBS = 2
-- UX#9c (12/03): 到底连滚漂移有界。判决间预测位移封顶 = 近 K.VP_RECENT 秒判决实测
-- 最大位移 × K.VP_DRIFT_K, 夹在 [K.VP_DRIFT_MIN, 视口行数 × K.VP_DRIFT_FRAC];
-- 实测只走了预期的 K.VP_UNDER 以下 = 贴墙(欠冲预判), 与真墙一样即刻刹车。
K.VP_DRIFT_MIN = 3
K.VP_DRIFT_K = 1.5
K.VP_DRIFT_FRAC = 0.25
K.VP_RECENT = 1.0
K.VP_UNDER = 1 / 3
state.vpRecent = {}
function K.vpCap()
  local t, peak, keep = clockNow(), 0, {}
  for _, r in ipairs(state.vpRecent) do
    if t - r.t <= K.VP_RECENT then
      table.insert(keep, r)
      if r.rows > peak then peak = r.rows end
    end
  end
  state.vpRecent = keep
  local g = state.renderGeometry
  local hi = math.max(K.VP_DRIFT_MIN, math.floor(((g and g.rows) or 0) * K.VP_DRIFT_FRAC))
  return math.max(K.VP_DRIFT_MIN, math.min(hi, math.ceil(peak * K.VP_DRIFT_K - 1e-6)))
end
function K.vpMode()
  local t = state.lastTracker
  return type(t) == "table" and t.viewport_search == true
end
function K.gainBucket() return K.vpMode() and state.scrollGainVp or state.scrollGain end
-- 两次判决间锚的整体位移(行, 文字下移为正); 锚间不一致 / 没有共同可见锚 → nil
function K.vpObserved(prevDeltas, tracker)
  if type(prevDeltas) ~= "table" or type(tracker) ~= "table" or type(tracker.anchors) ~= "table" then return nil end
  local shift = nil
  for id, prev in pairs(prevDeltas) do
    local cur = tracker.anchors[id]
    local d = type(cur) == "table" and (cur.status == "visible" or cur.status == "partial")
        and tonumber(cur.visible_delta) or nil
    if d then
      if shift == nil then shift = d - prev elseif d - prev ~= shift then return nil end
    end
  end
  return shift
end
function K.visibleDeltas(tracker)
  local out = {}
  if type(tracker) ~= "table" or type(tracker.anchors) ~= "table" then return out end
  for id, a in pairs(tracker.anchors) do
    if type(a) == "table" and (a.status == "visible" or a.status == "partial") and tonumber(a.visible_delta) then
      out[id] = tonumber(a.visible_delta)
    end
  end
  return out
end

local now = clockNow

local function defaultGain(kind)
  local g = state.renderGeometry
  if kind == "point" then return 1 / ((g and g.cellH and g.cellH > 0) and g.cellH or 21) end
  return 1
end

local function gainFor(kind, b)
  return (b or state.scrollGain)[kind] or defaultGain(kind)
end

-- 观测: 上一判决→本判决之间 tracker 实测文字下移 observed 行, 同期滚轮 units
local function learnGain(kind, observed, units, b)
  b = b or state.scrollGain
  if units == 0 or observed == 0 then return end
  local ratio = observed / units * b.sign
  if ratio < 0 then
    -- 方向反了(自然滚动/驱动差异): 连续三次才翻, 防推屏混入的偶发反号
    b.flips = b.flips + 1
    if b.flips >= 3 then
      b.sign = -b.sign
      b.flips = 0
      state.predictStats.flips = state.predictStats.flips + 1
    end
    return
  end
  b.flips = 0
  local d = defaultGain(kind)
  if ratio < d / K.GAIN_SPAN or ratio > d * K.GAIN_SPAN then return end
  -- 9b: viewport 桶首个观测直接采信(CC 每格行数与 iTerm 无关, 从默认值慢爬会长期滞后)
  local g = (b.obs == 0) and ratio or (gainFor(kind, b) * 0.7 + ratio * 0.3)
  b[kind] = math.max(d / K.GAIN_SPAN, math.min(d * K.GAIN_SPAN, g))
  if b.obs then b.obs = b.obs + 1 end
  state.predictStats.learned = state.predictStats.learned + 1
end

local function predictedRows()
  local b = K.gainBucket()
  local vp = b == state.scrollGainVp
  state.vpCapped = false
  if vp and b.obs < K.VP_COLD_OBS then return 0 end -- 冷启动: 只学不挪
  local rows = 0
  for _, e in ipairs(state.scrollEvents) do
    rows = rows + e.units * gainFor(e.kind, b) * b.sign
  end
  -- iTerm 按整行滚: 向零截断(攒够一行才动)
  -- 1e-6: EMA 浮点(3×0.7+3×0.3=2.999…)不许截成少一行
  rows = rows >= 0 and math.floor(rows + 1e-6) or -math.floor(-rows + 1e-6)
  if vp then -- 9c: 判决间漂移封顶
    local cap = K.vpCap()
    if math.abs(rows) > cap then
      rows = rows > 0 and cap or -cap
      state.vpCapped = true
    end
  end
  local v = state.lastVerdict
  if v and not vp then -- alternate 里没有 scrollback, room 恒为 0, 不能拿来夹
    if rows > 0 and tonumber(v.room_up) then rows = math.min(rows, v.room_up) end
    if rows < 0 and tonumber(v.room_down) then rows = math.max(rows, -v.room_down) end
  end
  return rows
end

local function placeCanvas(canvas, base, dy, area)
  local y = base.y + dy
  canvas:topLeft({ x = base.x, y = y })
  if area and (y < area.top - 0.5 or y + base.h > area.bottom + 0.5) then
    canvas:hide()
    return true
  end
  canvas:show()
  return false
end

applyPrediction = function()
  local g = state.renderGeometry
  if not g then return false end
  local dy = predictedRows() * g.cellH
  if math.abs(dy - (state.predictedDy or 0)) < 0.01 then return false end
  local area = { top = g.frame.y + g.top, bottom = g.frame.y + g.top + g.rows * g.cellH }
  local anyHidden = false
  pcall(function()
    for id, canvases in pairs(state.highlightCanvases) do
      local items = state.highlightItems[id]
      for i, canvas in ipairs(canvases) do
        if items and items[i] then
          anyHidden = placeCanvas(canvas, items[i].rect, dy, area) or anyHidden
        end
      end
    end
    for id, card in pairs(state.noteCanvases) do
      local base = state.noteBase and state.noteBase[id]
      if base then anyHidden = placeCanvas(card, base, dy, area) or anyHidden end
    end
  end)
  state.predictedDy = dy
  state.predictHidden = anyHidden
  return true
end

-- UX#9 回访补灯: 每道保险各自计数, 随导出诊断带走(只数字/枚举)
K.PREDICT_STATS_PATH = RUNTIME .. "/diag/predict_stats.json"
state.predictStats = { wheel = 0, moved = 0, hints = 0, timeouts = 0, learned = 0,
                       flips = 0, blocked = {},
                       vp_cap_hits = 0, vp_wall_hard = 0, vp_wall_under = 0, vp_snap_max = 0 }

local function savePredictStats(force)
  local t = now()
  if not force and state.predictStatsSavedAt and t - state.predictStatsSavedAt < 5 then return end
  state.predictStatsSavedAt = t
  local st = state.predictStats
  pcall(hs.json.write, {
    v = 1, wheel = st.wheel, moved = st.moved, hints = st.hints, timeouts = st.timeouts,
    learned = st.learned, flips = st.flips, blocked = st.blocked,
    gain_line = state.scrollGain.line or -1, gain_point = state.scrollGain.point or -1,
    gain_sign = state.scrollGain.sign, tap_running = state.scrollTap and 1 or 0,
    gain_vp_line = state.scrollGainVp.line or -1, gain_vp_point = state.scrollGainVp.point or -1,
    gain_vp_sign = state.scrollGainVp.sign, vp_obs = state.scrollGainVp.obs,
    vp_cap_hits = st.vp_cap_hits, vp_wall_hard = st.vp_wall_hard,
    vp_wall_under = st.vp_wall_under, vp_snap_max = st.vp_snap_max,
    updated = math.floor(t),
  }, K.PREDICT_STATS_PATH, false, true)
end

local function predictionAllowed()
  if not state.running then return false, "not-running" end
  if not state.renderGeometry then return false, "no-geometry" end
  if next(state.highlightCanvases) == nil then return false, "no-highlight" end
  local t = state.lastTracker
  if type(t) ~= "table" then return false, "no-tracker" end
  if t.active ~= true then return false, "tracker-inactive" end
  if t.alternate_screen == true then return false, "alternate" end
  if t.split == true then return false, "split" end
  return true
end

onVerdict = function(tracker, geometry)
  state.lastTracker = tracker
  if type(tracker) ~= "table" then
    state.scrollEvents = {}
    state.lastVerdict = nil
    return
  end
  local sampled = tonumber(tracker.sampled_at)
  local fv = tonumber(tracker.first_visible)
  local prev = state.lastVerdict
  if prev and sampled and prev.sampled_at and sampled <= prev.sampled_at then
    return -- 同一份判决(焦点等原因重画): 不重复消费滚轮
  end
  local consumed, keep = { line = 0, point = 0 }, {}
  for _, e in ipairs(state.scrollEvents) do
    if sampled and e.t <= sampled then
      consumed[e.kind] = consumed[e.kind] + e.units
    else
      table.insert(keep, e)
    end
  end
  local vp = tracker.viewport_search == true
  local observed = nil
  if prev and prev.vp == vp then
    if vp then observed = K.vpObserved(prev.deltas, tracker)
    elseif prev.first_visible and fv then observed = prev.first_visible - fv end -- 文字下移行数
  end
  local wallKind = nil
  if observed then
    local b = vp and state.scrollGainVp or state.scrollGain
    -- 9c: 预期位移要按学习前的增益算(本次观测还没混进去)
    local expected = 0
    if vp and b.obs >= K.VP_COLD_OBS then
      expected = (consumed.line * gainFor("line", b) + consumed.point * gainFor("point", b)) * b.sign
    end
    if consumed.line ~= 0 and consumed.point == 0 then learnGain("line", observed, consumed.line, b)
    elseif consumed.point ~= 0 and consumed.line == 0 then learnGain("point", observed, consumed.point, b) end
    if vp then
      local units = consumed.line + consumed.point
      -- 封顶只看滚轮驱动的实测(CC 自己出字推屏不算, 免得把封顶撑开)
      if observed ~= 0 and units ~= 0 then table.insert(state.vpRecent, { t = clockNow(), rows = math.abs(observed) }) end
      if observed == 0 and units ~= 0 then
        wallKind = "hard" -- 吃了滚轮没动: 撞墙
      elseif observed ~= 0 and units ~= 0 and observed * expected > 0
          and math.abs(observed) <= math.abs(expected) * K.VP_UNDER + 1e-6 then
        wallKind = "under" -- 9c: 只走了预期的零头 = 贴墙, 不白等下一拍
      elseif observed ~= 0 then
        state.vpWall = nil
      end
      if wallKind then
        local dir = units > 0 and 1 or -1
        state.vpWall = dir
        local st = state.predictStats
        st["vp_wall_" .. wallKind] = st["vp_wall_" .. wallKind] + 1
        -- 即刻刹车: 采样后还在路上的同向滚轮一并丢掉, 回位与手指同步, 不等 0.4s 超时
        local rest = {}
        for _, e in ipairs(keep) do
          if (e.units > 0 and 1 or -1) ~= dir then table.insert(rest, e) end
        end
        keep = rest
        local g = state.renderGeometry
        local snap = (g and g.cellH and g.cellH > 0) and math.floor(math.abs(state.dyBeforeRender or 0) / g.cellH + 0.5) or 0
        if snap > st.vp_snap_max then st.vp_snap_max = snap end
      end
    end
  end
  state.scrollEvents = sampled and keep or {}
  state.lastVerdict = { first_visible = fv, sampled_at = sampled, vp = vp,
                        deltas = vp and K.visibleDeltas(tracker) or nil,
                        room_up = tonumber(tracker.room_up), room_down = tonumber(tracker.room_down) }
end

local function touchScrollHint(t)
  if state.lastHintAt and t - state.lastHintAt < K.SCROLL_HINT_GAP then return end
  state.lastHintAt = t
  state.predictStats.hints = state.predictStats.hints + 1
  local f = io.open(K.SCROLL_HINT_PATH, "w")
  if f then f:close() end
end

local function predictTimeout()
  state.predictTimer = nil
  if #state.scrollEvents == 0 then return end
  state.predictStats.timeouts = state.predictStats.timeouts + 1
  -- 等不到判决: 猜的可能不对(撞底/应用吃了滚轮), 回权威位置
  state.scrollEvents = {}
  applyPrediction()
end

local function handleScroll(event)
  local stats = state.predictStats
  stats.wheel = stats.wheel + 1
  -- 回访修: 滚轮先导(scroll_hint)不再跟着预测闸走——预测被拦时 tracker 也该提频
  if state.running and state.trackerTask then touchScrollHint(now()) end
  local allowed, reason = predictionAllowed()
  if not allowed then
    stats.blocked[reason] = (stats.blocked[reason] or 0) + 1
    savePredictStats()
    return
  end
  local props = hs.eventtap.event.properties
  local continuous = (event:getProperty(props.scrollWheelEventIsContinuous) or 0) ~= 0
  local units = continuous and event:getProperty(props.scrollWheelEventPointDeltaAxis1)
      or event:getProperty(props.scrollWheelEventDeltaAxis1)
  units = tonumber(units) or 0
  if units == 0 then
    stats.blocked["zero-units"] = (stats.blocked["zero-units"] or 0) + 1
    return
  end
  local f = state.renderGeometry.frame
  local point = event:location()
  if not point or point.x < f.x or point.x >= f.x + f.w
      or point.y < f.y or point.y >= f.y + f.h then
    stats.blocked["outside-window"] = (stats.blocked["outside-window"] or 0) + 1
    return
  end
  local t = now()
  if K.vpMode() then
    local dir = units > 0 and 1 or -1
    if state.vpWall == dir then
      stats.blocked["vp-wall"] = (stats.blocked["vp-wall"] or 0) + 1
      savePredictStats()
      return
    end
    state.vpWall = nil -- 反向滚: 解除
  end
  table.insert(state.scrollEvents, { t = t, kind = continuous and "point" or "line", units = units })
  touchScrollHint(t)
  if K.vpMode() and state.scrollGainVp.obs < K.VP_COLD_OBS then
    -- 冷启动: 事件留着给下一次判决学增益, 不挪
    stats.blocked["vp-cold"] = (stats.blocked["vp-cold"] or 0) + 1
  elseif applyPrediction() then stats.moved = stats.moved + 1 end
  if state.vpCapped then stats.vp_cap_hits = stats.vp_cap_hits + 1 end
  savePredictStats()
  if state.predictTimer then state.predictTimer:stop() end
  state.predictTimer = hs.timer.doAfter(K.PREDICT_TIMEOUT, predictTimeout)
end

-- 被动监听: 只读, 永远放行(return false), 与 UX#5 划拉 tap 分开
local function scrollEventCallback(event)
  pcall(handleScroll, event)
  return false
end

local function startScrollTap()
  if state.scrollTap then return true end
  local et = hs.eventtap
  if not et or not et.new or not et.event or not et.event.types
      or not et.event.types.scrollWheel then
    return false
  end
  state.scrollTap = et.new({ et.event.types.scrollWheel }, scrollEventCallback):start()
  return state.scrollTap ~= nil
end

local function stopScrollTap()
  pcall(savePredictStats, true)
  if state.scrollTap then state.scrollTap:stop(); state.scrollTap = nil end
  if state.predictTimer then state.predictTimer:stop(); state.predictTimer = nil end
  state.scrollEvents = {}
end

-- bench 模式(runtime/diag/bench 存在时)才记每帧时刻; 平时只多一次缓存的 stat
benchRecord = function(stateData, started, reused, created)
  local t = now()
  if not state.benchCheckedAt or t - state.benchCheckedAt > 1 then
    state.benchCheckedAt = t
    local f = io.open(K.BENCH_FLAG_PATH, "r")
    state.benchOn = f ~= nil
    if f then f:close() end
  end
  if not state.benchOn then return end
  local tracker = type(stateData) == "table" and stateData.scroll_tracking or nil
  local line = string.format(
    '{"sampled_at":%s,"render_start":%.4f,"render_end":%.4f,"reused":%d,"created":%d}\n',
    tostring(tonumber(type(tracker) == "table" and tracker.sampled_at) or "null"),
    started, t, reused, created)
  local f = io.open(K.RENDER_TIMING_PATH, "a")
  if f then f:write(line); f:close() end
end

function M.refresh()
  if not state.running then return false end
  local stateData = readJson(STATE_PATH)
  local allAnchors = readJson(ANCHORS_PATH) or {}
  if not stateData or not stateData.grid or not stateData.session_id then
    stopTracker()
    clearDrawing()
    return false
  end
  local anchors = allAnchors[stateData.session_id] or {}
  ensureTracker(stateData.session_id, anchors)
  local window = focusedITermWindow()
  -- hs.dialog temporarily makes Hammerspoon frontmost. During that guarded
  -- interval, refresh the originating iTerm window instead of erasing notes.
  if not window and state.dialogGuard and validITermWindow(state.targetWindow) then
    window = state.targetWindow
  end
  if not window then
    local kind = K.frontKind()
    if K.ownClickHolds(kind) and validITermWindow(state.targetWindow) then
      window = state.targetWindow -- UX#14: 点本方 canvas 引起的焦点抖动, 照原窗画
    elseif (kind == "iterm" or kind == "hammerspoon")
        and (state.focusSettleTries or 0) < K.FOCUS_SETTLE_TRIES then
      -- 10e-fuse 旁证(用户 12:01-12:02 五条 refresh 清屏, front=iterm/HS): 输入窗刚关、
      -- 前台还在过户, focusedWindow 暂时为空。缓一拍再看, 不先清屏(免闪)。
      state.focusSettleTries = (state.focusSettleTries or 0) + 1
      hs.timer.doAfter(K.FOCUS_SETTLE, scheduleRefresh)
      return false
    else
      state.focusSettleTries = 0
      K.focusClearDiag("refresh", kind)
      clearDrawing()
      return false
    end
  end
  state.focusSettleTries = 0
  local frame = window:frame()
  writeWindowFrame(frame)
  return renderAnchors(frame, stateData, anchors)
end

local function restoreOriginAndRefresh(origin)
  if not validITermWindow(origin) then
    state.dialogGuard = false
    scheduleRefresh()
    return
  end
  state.targetWindow = origin
  origin:focus()
  setHotkeysEnabled(true)
  -- Draw once from the known origin even if macOS posts the focus event late.
  hs.timer.doAfter(0.08, function()
    local stateData = readJson(STATE_PATH)
    local allAnchors = readJson(ANCHORS_PATH) or {}
    if stateData and stateData.grid and stateData.session_id and validITermWindow(origin) then
      writeWindowFrame(origin:frame())
      renderAnchors(origin:frame(), stateData, allAnchors[stateData.session_id] or {})
    else
      M.refresh()
    end
  end)
  -- Keep the guard through the delayed focus/redraw callbacks, then return to
  -- normal "hide when switching apps" behavior.
  hs.timer.doAfter(0.35, function() state.dialogGuard = false end)
end

-- ===== UX#6 输入框跟随选区 (2026-11-30, 用户点单 / 评审立项 A 案 / 实装) =====
-- 原生 hs.dialog.textPrompt 没有位置参数且是阻塞 modal, 定位需求推翻了
-- UX#2"保住原生 prompt"的前提: 载体换成 hs.webview 小输入窗, UX#2 的
-- 聚焦语义(whenDialogHostFocused)原样保留。铁律: 无论如何都会弹——
-- 坐标拿不到→屏幕居中; webview 建不起来→退回原 textPrompt。
local PROMPT_SIZE = { w = 380, h = 78 }
local PROMPT_GAP = 6
local DRAG_RECT_PAD = 10 -- 手势两点在行中间, 上下各扩半行免压字
local PROMPT_KEYS_PATH = ROOT .. "/note_prompt_keys.js"

local function validRect(rect)
  return type(rect) == "table" and tonumber(rect.x) and tonumber(rect.y)
      and tonumber(rect.w) and tonumber(rect.h)
      and tonumber(rect.w) >= 0 and tonumber(rect.h) >= 0
end

-- 纯函数: 选区矩形 + 屏幕可用区(已扣 Dock/菜单栏) → 输入窗 frame。
-- placement: below / above / clamped(上下都放不下) / center(无选区坐标)。
local function promptFrameFor(selRect, screenFrame, size, gap)
  size = size or PROMPT_SIZE
  gap = gap or PROMPT_GAP
  if not validRect(screenFrame) or tonumber(screenFrame.w) <= 0
      or tonumber(screenFrame.h) <= 0 then
    return nil
  end
  local sx, sy = screenFrame.x, screenFrame.y
  local sw, sh = screenFrame.w, screenFrame.h
  local w, h = math.min(size.w, sw), math.min(size.h, sh)
  local function clampX(x) return math.max(sx, math.min(x, sx + sw - w)) end
  if not validRect(selRect) then
    return { x = sx + (sw - w) / 2, y = sy + (sh - h) / 2, w = w, h = h,
             placement = "center" }
  end
  local x = clampX(selRect.x)
  local below = selRect.y + selRect.h + gap
  if below + h <= sy + sh then
    return { x = x, y = below, w = w, h = h, placement = "below" }
  end
  local above = selRect.y - gap - h
  if above >= sy then
    return { x = x, y = above, w = w, h = h, placement = "above" }
  end
  return { x = x, y = math.max(sy, math.min(below, sy + sh - h)), w = w, h = h,
           placement = "clamped" }
end

local function dragEnvelope(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return nil end
  local x1, x2 = math.min(a.x, b.x), math.max(a.x, b.x)
  local y1, y2 = math.min(a.y, b.y), math.max(a.y, b.y)
  return { x = x1, y = y1 - DRAG_RECT_PAD, w = x2 - x1,
           h = (y2 - y1) + 2 * DRAG_RECT_PAD }
end

local function freshDragRect()
  local last = state.lastDragRect
  if not last then return nil end
  if hs.timer.secondsSinceEpoch() - (last.ts or 0)
      > SELECTION_CONFIRM_SECONDS + 2 then
    return nil
  end
  return last.rect
end

-- 诊断证据: 最近一次划拉的起止行(按当前几何从像素换算)与距今毫秒, 外加
-- tracker 最后公布的 first_visible。纯数字, 不含任何文字; 拿不到就 nil。
local function dragGestureEvidence(origin)
  local last = state.lastDragRect
  if not last or not last.down_y or not freshDragRect() then return nil end
  local ok, evidence = pcall(function()
    local now = hs.timer.secondsSinceEpoch()
    local out = {
      up_ago_ms = math.floor((now - last.ts) * 1000 + 0.5),
      down_ago_ms = last.down_t and math.floor((now - last.down_t) * 1000 + 0.5) or nil,
    }
    local frame = origin and origin:frame()
    local data = readJson(STATE_PATH)
    if frame and data and data.grid then
      local geometry = cellGeometry(frame, data.grid, data.padding_override,
        data.metrics, data.ax_calibration, data.session_id, data.last_good_vertical)
      if geometry and geometry.cellH and geometry.cellH > 0 then
        out.down_row = math.floor((last.down_y - frame.y - geometry.top) / geometry.cellH)
        out.up_row = math.floor((last.up_y - frame.y - geometry.top) / geometry.cellH)
      end
      local tracker = data.scroll_tracking
      if type(tracker) == "table" and tracker.active == true then
        out.tracker_first_visible = tonumber(tracker.first_visible)
      end
    end
    return out
  end)
  return ok and evidence or nil
end

-- 诊断证据(commit 带走): 当下纵向几何走的哪一路、各路拒收原因、本次 AX 标定
-- 量没量到。只有数字和枚举, 没有文字。
local function round1(value)
  value = tonumber(value)
  return value and math.floor(value * 10 + 0.5) / 10 or nil
end

local function geometryEvidence(origin)
  local ok, evidence = pcall(function()
    local frame = origin and origin:frame()
    local data = readJson(STATE_PATH)
    if not frame or not data or type(data.grid) ~= "table" then return nil end
    local g = cellGeometry(frame, data.grid, data.padding_override, data.metrics,
      data.ax_calibration, data.session_id, data.last_good_vertical)
    local m = verticalFromMetrics(frame, data.grid, data.metrics)
    local out = {
      vsource = g.source, top = round1(g.top), cell_h = round1(g.cellH),
      grid_rows = tonumber(data.grid.rows), window_h = round1(frame.h),
      ax_capture = state.lastCalibrationMiss,
      ax_reject = g.reject.ax, metrics_reject = g.reject.metrics,
      last_good_reject = g.reject.last_good,
      metrics_top = m and round1(m.top) or nil,
      metrics_cell_h = m and round1(m.cellH) or nil,
      ax_top = type(data.ax_calibration) == "table" and round1(data.ax_calibration.top) or nil,
    }
    if g.source == "default" then out.warn = "default-geometry" end
    return out
  end)
  return ok and evidence or nil
end

local function screenFrameFor(window)
  local ok, frame = pcall(function()
    local screen = (window and window:screen()) or hs.screen.mainScreen()
    local f = screen:frame()
    return { x = f.x, y = f.y, w = f.w, h = f.h }
  end)
  if ok then return frame end
  return nil
end

local function readPromptKeysJs()
  local file = io.open(PROMPT_KEYS_PATH, "r")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return text
end

local function promptHtml(quote, keysJs)
  -- UX#10: quote 可为 nil(probe 还在路上) → 先显示 "…", 回来再 setQuote
  local payload = hs.json.encode({ quote = quote or "…", placeholder = T("prompt.placeholder") }) or "{}"
  payload = payload:gsub("<", "\\u003c")
  return [[<!doctype html><html><head><meta charset="utf-8"><style>
:root{--bg:#FCF3DF;--fg:#3a2a1a;--muted:#8a6a4a;--accent:#B85C1E;--field:#fffaf0}
@media (prefers-color-scheme: dark){:root{--bg:#2a211b;--fg:#f2e6d8;--muted:#b49a80;--field:#1f1914}}
html,body{margin:0;height:100%;background:var(--bg);color:var(--fg);
font:13px -apple-system,"PingFang SC",sans-serif;overflow:hidden}
.box{box-sizing:border-box;height:100%;padding:8px 10px;border-left:3px solid var(--accent);
display:flex;flex-direction:column;gap:6px}
.quote{color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.quote.err{color:#B94A48}
input{box-sizing:border-box;width:100%;padding:6px 8px;border:1px solid var(--accent);
border-radius:4px;background:var(--field);color:var(--fg);font:inherit;outline:none}
</style></head><body><div class="box"><div class="quote" id="q"></div>
<input id="n" autofocus></div><script>
]] .. keysJs .. [[

var data = ]] .. payload .. [[;
document.getElementById("q").textContent = "“" + data.quote + "”";
document.getElementById("n").placeholder = data.placeholder || "";
var input = document.getElementById("n"), lastEnd = null;
function post(m){ try{ webkit.messageHandlers.bianqianPrompt.postMessage(m); }catch(e){} }
// UX#10 对账(只数数, 不发字): keydown / 组字起止 / 当前字数
var stats = {keydown: 0, cstart: 0, cend: 0, len: 0};
function postStats(){ stats.len = input.value.length; post({action:"stats", stats: stats}); }
input.addEventListener("compositionstart", function(){ stats.cstart++; postStats(); });
input.addEventListener("compositionend", function(){ lastEnd = Date.now(); stats.cend++; postStats(); });
// 点外取消保险丝: 有字(含选字中的候选)就不许点外丢弃, 只认 Esc
input.addEventListener("input", function(){ post({action:"text", hasText: input.value.length > 0}); });
input.addEventListener("keydown", function(e){
  stats.keydown++;
  var act = noteKeyAction(e, lastEnd, Date.now());
  if (act === "submit"){ e.preventDefault(); postStats(); post({action:"submit", note: input.value}); }
  else if (act === "cancel"){ e.preventDefault(); postStats(); post({action:"cancel"}); }
});
function setQuote(q){ var el = document.getElementById("q"); el.className = "quote"; el.textContent = "“" + q + "”"; }
function setError(msg){ var el = document.getElementById("q"); el.className = "quote err"; el.textContent = msg; input.readOnly = false; }
function setWaiting(on){ input.readOnly = !!on; input.style.opacity = on ? "0.6" : ""; }
// UX#10: 聚焦后报 ready, Lua 才把缓冲的键击按序重放进来
// 加固 a: 真聚焦(窗口有焦点且光标在输入框)并隔一帧再确认才报 ready;
// 不满足就请 Lua 重新 focus 窗口, 30ms 后再试, 最多 10 次后带 unfocused 照报。
// 10c: rAF 在页面还没出帧时不回调(10b 的白窗就卡在这), 50ms setTimeout 兜底, 谁先到用谁
function nextFrame(fn){ var done = false; function go(){ if (!done){ done = true; fn(); } }
  requestAnimationFrame(go); setTimeout(go, 50); }
function tryReady(n){
  input.focus();
  nextFrame(function(){
    var ok = document.hasFocus() && document.activeElement === input;
    if (ok || n >= 10){ post({action:"ready", attempts: n, focused: ok}); return; }
    post({action:"refocus", attempts: n});
    setTimeout(function(){ tryReady(n + 1); }, 30);
  });
}
setTimeout(function(){ tryReady(0); }, 0);
</script></body></html>]]
end

-- 原生兜底输入框: 显示本地化按钮, 返回值映射回协议常量(BUTTON_SAVE/CANCEL)。
local function nativeNotePrompt(quote, prefill)
  local save = T("prompt.save")
  local button, note = hs.dialog.textPrompt(
    T("app.name"), T("prompt.fallback_message", string.sub(quote or "…", 1, 120)),
    prefill or "", save, T("prompt.cancel")
  )
  return button == save and BUTTON_SAVE or BUTTON_CANCEL, note
end

-- 显示输入窗; done(button, note) 语义与旧 textPrompt 返回值一致
-- ("记下"/"取消")。返回实际载体: "webview" / "textPrompt"。
-- gate(可选, UX#10): { status = fn() -> "pending"|"ok"|"failed", onReady = fn() }。
-- 有 gate 时: probe 未回就按 Enter → 记下排队, 窗不关; probe 失败 → 窗不关字不丢。
local function showNotePrompt(quote, anchorRect, origin, done, gate)
  local finished = false
  local queued = nil
  local readySeen, kicks, kickTimer = false, 0, nil
  local view, content
  local function finish(button, note, reason)
    if finished then return end
    finished = true
    if kickTimer then kickTimer:stop(); kickTimer = nil end
    state.notePrompt = nil
    if view then
      local v = view
      view = nil
      pcall(function() v:windowCallback(nil) end)
      pcall(function() v:delete() end)
    end
    done(button, note, reason)
  end
  local function fallback(reason)
    state.ux6Last = { carrier = "textPrompt", reason = reason }
    -- UX#10: 原生框是阻塞的、没有 ready 信号: 先收掉键击缓冲, 能预填的预填
    local prefill = gate and gate.beforeNative and gate.beforeNative() or nil
    local button, note = nativeNotePrompt(quote, prefill)
    finish(button, note)
    return "textPrompt"
  end

  local keysJs = readPromptKeysJs()
  if not keysJs then return fallback("keys-js-missing") end
  if not hs.webview or not hs.webview.new or not hs.webview.usercontent then
    return fallback("no-webview")
  end
  -- 10d: 屏幕帧用触发瞬间(probe 发出前)缓存的, 开窗不再对 iTerm 做 AX
  local frame = promptFrameFor(anchorRect, (gate and gate.screenFrame) or screenFrameFor(origin))
  if not frame then return fallback("no-screen") end
  local ok, err = pcall(function()
    content = hs.webview.usercontent.new("bianqianPrompt")
    content:setCallback(function(message)
      local body = type(message) == "table" and message.body or nil
      if type(body) ~= "table" then return end
      if body.action == "submit" then
        local note = tostring(body.note or "")
        local status = gate and gate.status() or "ok"
        if status == "pending" and not note:match("^%s*$") then
          queued = note -- probe 回来再落账; 先冻住输入框
          pcall(function() view:evaluateJavaScript("setWaiting(true)") end)
        elseif status == "failed" then
          return -- 错误已显示在框里; 字留着, 只认 Esc
        else
          finish(BUTTON_SAVE, note)
        end
      elseif body.action == "cancel" then finish(BUTTON_CANCEL, "")
      elseif body.action == "ready" then
        readySeen = true
        if kickTimer then kickTimer:stop(); kickTimer = nil end
        -- 10d: key_window 采样拔掉——hs.window.focusedWindow() 是对 HS 自己的 AX,
        -- 恒为 -1 且可能挂主线程。焦点以 JS 的 hasFocus(focused) 为准。
        local info = { attempts = tonumber(body.attempts) or 0,
                       focused = body.focused == true and 1 or 0, kicks = kicks }
        if gate and gate.onReady then gate.onReady(info) end
      elseif body.action == "refocus" then
        -- 重试聚焦; 窗已关(含 Esc 取消)就什么都不做, 不跟取消赛跑
        if not finished and view then
          pcall(function() local w = view:hswindow(); if w then w:focus() end end)
        end
      elseif body.action == "stats" then
        if gate and gate.onStats and type(body.stats) == "table" then gate.onStats(body.stats) end
      elseif body.action == "text" and state.notePrompt then
        state.notePrompt.hasText = body.hasText == true
      end
    end)
    view = hs.webview.new(
      { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
      { developerExtrasEnabled = false }, content
    )
    if not view then error("webview-new-nil") end
    view:windowStyle({ "borderless" })
    view:allowTextEntry(true)
    view:shadow(true)
    view:deleteOnClose(true)
    view:windowCallback(function(action)
      if action == "closing" then finish(BUTTON_CANCEL, "") end
    end)
    view:html(promptHtml(quote, keysJs))
    view:show()
    -- 层级钉 floating: 浮在 iTerm 之上, 但必须低于输入法候选窗。
    -- bringToFront(true) = "above everything"(屏保级), 会把中文候选窗压在
    -- 底下 → 用户 IME 盲打(11/30 首测实锤)。bringToFront 自己也改 level,
    -- 所以先它后 level。
    view:bringToFront(false)
    local levels = hs.drawing and hs.drawing.windowLevels
    view:level((levels and levels.floating) or 3)
    local win = view:hswindow()
    if win then win:focus() end
  end)
  if not ok then
    if view then pcall(function() view:delete() end); view = nil end
    return fallback("webview-error: " .. tostring(err))
  end
  local function js(fn, arg)
    if not view or not (hs.json and hs.json.encode) then return end
    local ok, encoded = pcall(hs.json.encode, { v = arg })
    if ok and encoded then
      pcall(function() view:evaluateJavaScript(fn .. "((" .. encoded .. ").v)") end)
    end
  end
  state.notePrompt = {
    finish = finish,
    frame = { x = frame.x, y = frame.y, w = frame.w, h = frame.h },
    hasText = false,
    setQuote = function(q) js("setQuote", q) end,
    -- probe 落定: 排队中的 Enter 就此落账; 失败则解冻 + 框内报错, 字一个不丢
    resolve = function(message)
      if finished then return end
      if message then
        js("setWaiting", false)
        js("setError", message)
        queued = nil
      elseif queued then
        local note = queued
        queued = nil
        finish(BUTTON_SAVE, note)
      end
    end,
  }
  -- 立刻收起被窗盖住的锚 canvas: 按已画位置直接藏, 不走 refresh/AX
  for id, canvases in pairs(state.highlightCanvases) do
    local items = state.highlightItems[id]
    for i, canvas in ipairs(canvases) do
      local rect = items and items[i] and items[i].rect
      if rect and hiddenByNotePrompt(rect) then pcall(function() canvas:hide() end) end
    end
  end
  scheduleRefresh() -- 流程挂起期间只记欠账
  state.ux6Last = { carrier = "webview", placement = frame.placement }
  -- 10c 戳醒: 窗弹在 HS 激活过程中时, WebKit 可能一直不出帧(白窗), 直到有人
  -- evaluateJavaScript 才活过来(用户数据: ready≈probe 回来那次 setQuote)。
  -- ready 之前每 50ms 戳一次, 拿到 ready / 关窗 / 满 3s 即停。
  local function kick()
    kickTimer = nil
    if finished or readySeen or not view or kicks >= 60 then return end
    kicks = kicks + 1
    pcall(function() view:evaluateJavaScript("0") end)
    kickTimer = hs.timer.doAfter(0.05, kick)
  end
  kickTimer = hs.timer.doAfter(0.05, kick)
  -- 健康检查: 页面脚本没跑起来(按键判定缺失)= 无 Enter/Esc 的死窗, 关掉换原生。
  hs.timer.doAfter(0.4, function()
    if finished or not view then return end
    pcall(function()
      view:evaluateJavaScript("typeof noteKeyAction", function(result)
        if finished or result == "function" then return end
        if view then local v = view; view = nil; pcall(function() v:delete() end) end
        finished = false
        state.notePrompt = nil
        local prefill = gate and gate.beforeNative and gate.beforeNative() or nil
        local button, note = nativeNotePrompt(quote, prefill)
        state.ux6Last = { carrier = "textPrompt", reason = "js-health-failed" }
        finish(button, note)
      end)
    end)
  end)
  return "webview"
end

-- —— UX#10 建签零丢字 ——————————————————————————————————————————
-- 定性(评审 12/02): 旧链路串行(probe 起 python ≈270ms → 等 HS 前台 → 新建
-- webview), 输入框出现前的键击**没丢, 是打进了 iTerm/CC 输入框**, 比丢更糟。
-- 现在: ① 触发即开窗, probe 并行, 引文异步补; ② 触发瞬间起键击缓冲,
-- 页面 ready(已聚焦)按序重放原始键事件(中文 IME 自然接手, 不拼字符串)。
-- 缓冲只在触发→ready 之间存在; ⌘/⌃ 组合键放行; Esc = 取消本次建签(不转发
-- iTerm, 免得打断 CC), 取消后 tap 立刻关, 后续键原样归 iTerm。
K.KEYBUF_FUSE = 2.0
K.KEYBUF_MARK = 0x42514B42 -- "BQKB": 重放事件打标, 防自己回收
K.ESC_KEYCODE = 53
K.PROMPT_TIMING_PATH = RUNTIME .. "/diag/prompt_timing.jsonl"

-- 唯一调用者是 endFlow(幂等闸在那里); 原 t.written 冗余已拆, 由"恰一行"用例钉住
local function promptTimingWrite(t)
  if not t then return end
  local function ms(v) return v and string.format("%d", math.floor((v - t.trigger) * 1000 + 0.5)) or "null" end
  local extras = {}
  -- UX#10 回访补灯: 盲区①tap 是否挂上 ②回调出错数 ③ready 是否真聚焦 ④JS 侧对账
  for _, k in ipairs({ "tap_ok", "tap_enabled", "cb_errors", "keys_seen", "lost",
                       "ready_attempts", "ready_focused", "kicks",
                       "stall_ms", "show_cost_ms", "refresh_max_ms", "tap_alive", "deferred_open",
                       "daemon_restarts",
                       "js_keydown", "js_cstart", "js_cend", "final_len",
                       "store_deferred", "hold_fuse_fired", "flow_errors" }) do
    local v = tonumber(t[k])
    if v then table.insert(extras, string.format(',"%s":%d', k, math.floor(v))) end
  end
  local line = string.format(
    '{"v":7,"trigger":%.3f,"probe_ms":%s,"focus_ms":%s,"shown_ms":%s,"ready_ms":%s,'
      .. '"buffered":%d,"replayed":%d,"outcome":"%s","carrier":"%s","stall_phase":"%s","probe_via":"%s","clip":"%s"%s}\n',
    t.trigger, ms(t.probe), ms(t.focus), ms(t.shown), ms(t.ready),
    t.buffered or 0, t.replayed or 0, (tostring(t.outcome or "unknown"):gsub("[^%w_-]", "")),
    (tostring(t.carrier or "none"):gsub("[^%w_-]", "")),
    (tostring(t.stall_phase or "none"):gsub("[^%w_-]", "")),
    (tostring(t.probe_via or "none"):gsub("[^%w_-]", "")),
    (tostring(t.clip or "none"):gsub("[^%w_-]", "")), table.concat(extras))
  pcall(function()
    local f = io.open(K.PROMPT_TIMING_PATH, "a")
    if not f then return end
    f:write(line)
    local size = f:seek("end")
    f:close()
    if size and size > 64 * 1024 then -- 只留最近 50 条
      local lines = {}
      for l in io.lines(K.PROMPT_TIMING_PATH) do table.insert(lines, l) end
      local out = io.open(K.PROMPT_TIMING_PATH, "w")
      if out then
        for i = math.max(1, #lines - 49), #lines do out:write(lines[i], "\n") end
        out:close()
      end
    end
  end)
end

local function stopKeyBuffer()
  local buf = state.keyBuffer
  if not buf then return nil end
  state.keyBuffer = nil
  if buf.tap then pcall(function() buf.tap:stop() end) end
  if buf.fuse then buf.fuse:stop() end
  return buf
end

local function replayKeyBuffer()
  local buf = stopKeyBuffer()
  if not buf then return 0 end
  local props = hs.eventtap.event.properties
  local n = 0
  for _, ev in ipairs(buf.events) do
    pcall(function()
      ev:setProperty(props.eventSourceUserData, K.KEYBUF_MARK)
      ev:post()
      n = n + 1
    end)
  end
  return n
end

local function startKeyBuffer(onEsc, onFuse)
  stopKeyBuffer()
  local et = hs.eventtap
  if not et or not et.new or not et.event or not et.event.types then return nil end
  local types, props = et.event.types, et.event.properties
  local buf = { events = {}, down = {}, keys = 0, errors = 0 }
  buf.tap = et.new({ types.keyDown, types.keyUp }, function(event)
    local ok, swallow = pcall(function()
      if state.keyBuffer ~= buf then return false end
      if event:getProperty(props.eventSourceUserData) == K.KEYBUF_MARK then return false end
      local code = event:getKeyCode()
      if event:getType() == types.keyUp then
        if buf.down[code] then
          buf.down[code] = nil
          table.insert(buf.events, event:copy())
          return true
        end
        return false
      end
      local flags = event:getFlags() or {}
      if flags.cmd or flags.ctrl then return false end -- 快捷键原样放行
      if code == K.ESC_KEYCODE then
        stopKeyBuffer()
        onEsc(buf)
        return true -- 冲着"取消批注"去的, 不转发 iTerm
      end
      buf.down[code] = true
      buf.keys = buf.keys + 1
      table.insert(buf.events, event:copy())
      return true
    end)
    if not ok then buf.errors = buf.errors + 1 end -- 放行但计数(盲区②点灯)
    return ok and swallow == true
  end)
  if not buf.tap then return nil end
  buf.tap:start()
  buf.enabled = true
  pcall(function() if buf.tap.isEnabled then buf.enabled = buf.tap:isEnabled() == true end end)
  buf.fuse = hs.timer.doAfter(K.KEYBUF_FUSE, function()
    if state.keyBuffer == buf then onFuse(stopKeyBuffer()) end
  end)
  state.keyBuffer = buf
  return buf
end

-- 原生兜底框只能吃字符串: 缓冲里全是可打印 ASCII(含退格)就拼成预填文本;
-- 有任何非 ASCII/IME 组字的键就整批不拼(拼了也是错字), 如实报丢了几个键。
local function asciiFromKeys(events)
  local types = hs.eventtap.event.types
  local chars, keys = {}, 0
  for _, ev in ipairs(events) do
    local okType, kind = pcall(function() return ev:getType() end)
    if okType and kind == types.keyDown then
      keys = keys + 1
      local code = ev:getKeyCode()
      if code == 51 then
        table.remove(chars)
      elseif code ~= 36 and code ~= 76 then
        local okChar, c = pcall(function() return ev:getCharacters(true) end)
        if not okChar or type(c) ~= "string" or not c:match("^[\32-\126]$") then
          return nil, keys
        end
        table.insert(chars, c)
      end
    end
  end
  return table.concat(chars), 0
end

local function commitNote(origin, note)
  -- Restore focus immediately; commit completion also redraws explicitly.
  if validITermWindow(origin) then origin:focus() end
  -- "--" 之后才是批注: 以 "-" 开头的批注不会被当成参数
  local commitArgs = { "commit", "--", note }
  local geom = geometryEvidence(origin)
  if geom and hs.json and hs.json.encode then
    local okJson, encoded = pcall(hs.json.encode, geom)
    if okJson and encoded then commitArgs = { "commit", "--geom", encoded, "--", note } end
  end
  runBridgeFast(commitArgs, function(commitResult)
    if commitResult.error == "commit-uncertain" then
      -- 守护进程中途失联: 不知道落没落账, 不重放(防重复), 字进剪贴板
      if hs.pasteboard then pcall(hs.pasteboard.setContents, note) end
      notify(T("commit.uncertain"))
      restoreOriginAndRefresh(origin)
      return
    end
    if commitResult.ok then
      -- UX#7: 落锚时原文已被推走 → 便签照记, 只是暂不画; 明说, 免得以为丢了
      local relocation = commitResult.relocation
      if type(relocation) == "table" and not relocationDrawable({ capture_relocation = relocation }) then
        notify(T("note.saved_unanchored"))
      end
    else
      reportError(commitResult)
    end
    restoreOriginAndRefresh(origin)
  end)
end

local function errorText(result)
  local key = result and result.error or "unknown"
  if KNOWN_ERRORS[key] then return T("error." .. key) end
  return T("error.generic", tostring(result and (result.detail or result.error) or "?"))
end

-- —— UX#12 建签不留剪贴板痕迹 ——————————————————————————————————
-- 真凶是 iTerm 的 copy-on-select(选中即复制)。划拉真正开始(过拖拽阈值)那一刻
-- 在**内存里**快照剪贴板(全部类型), 不落盘不入诊断; 窗关时仅当:
--   ① 从快照到现在剪贴板只变过一次, 且那一次发生在松手后的取证窗口内(=iTerm
--      自动复制那一下; 之后她再 ⌘C 计数就对不上), 并且
--   ② 剪贴板文字与本次捕获的引文一致(空白归一后前缀相符),
-- 才把快照写回去。⌥+划拉不经 UX#5 tap(带修饰键直接放行), 天然不快照 = 当主动
-- 复制对待, 永不归还。copy-on-select 关着时计数不变 → 无事可做(两态通吃)。
-- 函数挂在 K 表上: 主块 local 已逼近 Lua 200 上限。
function K.snapshotClipboard()
  if not hs.pasteboard or not hs.pasteboard.changeCount then return nil end
  local ok, snap = pcall(function()
    local data = hs.pasteboard.readAllData and hs.pasteboard.readAllData() or nil
    return { count = hs.pasteboard.changeCount(), data = data }
  end)
  if not ok or type(snap) ~= "table" or snap.count == nil or type(snap.data) ~= "table" then
    return nil
  end
  return snap
end

function K.collapseText(value)
  return (tostring(value or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

-- 返回枚举: restored / none / not-copied / changed / mismatch / unavailable
function K.restoreClipboard(snap, quote)
  if type(snap) ~= "table" then return "none" end
  local okCount, now = pcall(hs.pasteboard.changeCount)
  if not okCount or now == nil then return "unavailable" end
  if snap.after == nil or snap.after == snap.count then return "not-copied" end
  if snap.after ~= snap.count + 1 or now ~= snap.after then return "changed" end
  if type(quote) ~= "string" or quote == "" then return "mismatch" end
  local okText, text = pcall(hs.pasteboard.getContents)
  if not okText or type(text) ~= "string" then return "mismatch" end
  local want = K.collapseText((quote:gsub("…$", "")))
  local have = K.collapseText(text)
  if want == "" or have:sub(1, #want) ~= want then return "mismatch" end
  local okWrite = pcall(function()
    if next(snap.data) == nil then
      hs.pasteboard.clearContents()
    else
      hs.pasteboard.writeAllData(snap.data)
    end
  end)
  return okWrite and "restored" or "unavailable"
end

local function addHotkey()
  local origin = focusedITermWindow()
  if not origin then return end
  -- 非 modal 输入窗可能被晾着: 新一轮建签先把旧窗按取消收掉
  if state.notePrompt then state.notePrompt.finish(BUTTON_CANCEL, "") end
  -- WP10 互斥: 设置窗开着就先关(模版随之 flush), 同屏只留输入窗
  closeSettings()
  local timing = { trigger = clockNow() }
  local probe = { status = "pending", result = nil }
  local flow = { cancelled = false, done = false, savedNote = nil }
  -- UX#12: 只认本次划拉的快照(⌘⇧A 路径没有 → 不动剪贴板); 取走即从 state 摘掉
  if freshDragRect() and state.lastDragRect.clip then
    flow.clip = state.lastDragRect.clip
    state.lastDragRect.clip = nil
  end
  -- 选区失败时没有引文, restoreClipboard 必判 mismatch 不写——要把批注放进
  -- 剪贴板的那几条路因此天然不会被快照覆盖, 不需要额外开关。
  local function giveBackClipboard()
    if flow.clipDone then return end
    flow.clipDone = true
    local snap = flow.clip
    flow.clip = nil -- 内存快照用完即弃
    timing.clip = K.restoreClipboard(snap, probe.status == "ok" and probe.result.quote or nil)
  end

  -- 10d 心跳: 流程期间每 20ms 一跳, 记最大停顿及其所在阶段(主线程被同步挂住的直接证据)
  local hb = { last = clockNow(), phase = "trigger", on = true, timer = nil }
  local function beat()
    hb.timer = nil
    if not hb.on then return end
    local t = clockNow()
    local gap = t - hb.last
    if gap > (timing.stall or 0) then timing.stall, timing.stall_phase = gap, hb.phase end
    hb.last = t
    hb.timer = hs.timer.doAfter(0.02, beat)
  end
  hb.timer = hs.timer.doAfter(0.02, beat)
  local function stopHeartbeat()
    if not hb.on then return end
    beat() -- 把最后一段停顿也算进去
    hb.on = false
    if hb.timer then hb.timer:stop(); hb.timer = nil end
  end
  -- 10e: 上一单还在开窗途中又按热键时 hold 已在; 本单起不来就不许替上一单放闸
  local heldBefore = state.refreshHold
  K.holdRefresh() -- probe 在途 + 窗口期: 不对 iTerm 做 AX(10d/10e)
  state.refreshCostSink = function(d) timing.refresh_max = math.max(timing.refresh_max or 0, d) end
  local function endFlow()
    -- 幂等唯一闸: 护甲收尾与正常收尾可能先后到, timing 只许写一行
    if flow.ended then return end
    flow.ended = true
    stopHeartbeat()
    if state.refreshCostSink then state.refreshCostSink = nil end
    releaseRefreshHold()
    if timing.stall then
      timing.stall_ms = timing.stall * 1000
      if timing.stall < 0.1 then timing.stall_phase = "none" end -- 正常节拍不算停顿
    end
    if timing.refresh_max then timing.refresh_max_ms = timing.refresh_max * 1000 end
    timing.hold_fuse_fired = state.holdFuseFired or 0
    timing.flow_errors = state.flowErrors or 0
    promptTimingWrite(timing)
  end
  -- 10e 护甲(评审批): 流程回调抛错 → 计数 + 本机 log(详文不进导出); 输入窗还开着就交给
  -- 窗自己的收尾(她的字不丢), 否则就地 endFlow。fuse 仍是最后一道。
  local function flowError(err)
    state.flowErrors = (state.flowErrors or 0) + 1
    K.flowErrorLog(err)
    if state.notePrompt then return end
    flow.done = true
    timing.outcome = "flow-error"
    pcall(stopKeyBuffer)
    state.dialogGuard = false
    endFlow()
  end
  local function guard(name, fn)
    return function(...)
      local args = table.pack(...)
      local ok, err = xpcall(function()
        K.fault(name, "pre")
        fn(table.unpack(args, 1, args.n))
        K.fault(name, "post")
      end, debug.traceback)
      if not ok then flowError(err) end
    end
  end

  local function cancelFlow(outcome, b)
    if flow.done then return end
    flow.cancelled = true
    timing.outcome = outcome
    if b then
      timing.keys_seen = b.keys
      timing.cb_errors = b.errors
    end
    if state.notePrompt then
      state.notePrompt.finish(BUTTON_CANCEL, "") -- done 回调负责还焦点+记时
      return
    end
    flow.done = true
    giveBackClipboard()
    endFlow()
    if state.dialogFocusTimer then state.dialogFocusTimer:stop(); state.dialogFocusTimer = nil end
    restoreOriginAndRefresh(origin)
  end

  local buf = startKeyBuffer(
    function(b) cancelFlow("esc-during-buffer", b) end,
    function(dead)
      -- 2s 还没 ready: 停止监听。窗若已在(只是没报 ready), 照样把键送进去
      if not dead then return end
      timing.keys_seen = dead.keys
      timing.cb_errors = dead.errors
      timing.buffered = dead.keys
      if state.notePrompt and #dead.events > 0 then
        state.keyBuffer = dead
        timing.replayed = replayKeyBuffer()
      elseif dead.keys > 0 then
        timing.lost = dead.keys
        notify(T("prompt.keys_lost", dead.keys))
      end
    end)

  timing.tap_ok = buf and 1 or 0
  timing.tap_enabled = (buf and buf.enabled) and 1 or 0
  local function noteBufferStats(b)
    b = b or buf
    if not b then return end
    timing.keys_seen = math.max(timing.keys_seen or 0, b.keys or 0)
    timing.cb_errors = math.max(timing.cb_errors or 0, b.errors or 0)
  end

  -- 10d: probe 发出前(iTerm 还空)把屏幕帧取好缓存, 开窗不再对 iTerm 做 AX
  local screenCache = screenFrameFor(origin)
  local deferOpen = false
  do
    local config = readJson(APPEARANCE_PATH)
    deferOpen = type(config) == "table" and type(config.ux10) == "table"
        and config.ux10.defer_open == true
  end
  timing.deferred_open = deferOpen and 1 or 0
  local selectionMeasurement = selectedTextMeasurement(origin)
  local anchorRect = (selectionMeasurement and selectionMeasurement.bounds)
      or freshDragRect()
  -- 加固 b: 输入框开着时 probe 回调只补引文; 写 state/pending、触发重画这些
  -- 副作用推迟到窗关(或落账前)——打字途中零副作用, 顺带检验"回调抢焦点"假设。
  local storeDone = false
  local function flushStore()
    if storeDone or probe.status ~= "ok" then return end
    storeDone = true
    storeSelectionCalibration(selectionMeasurement, origin, probe.result.session_id)
  end
  local probeArgs = { "probe" }
  local gesture = dragGestureEvidence(origin)
  if gesture and hs.json and hs.json.encode then
    local okJson, encoded = pcall(hs.json.encode, gesture)
    if okJson and encoded then probeArgs = { "probe", "--gesture", encoded } end
  end

  local openPrompt -- 见下; 第二级拉杆(defer_open)时由 probe 回调来开窗

  local function onProbe(result)
    timing.probe = clockNow()
    hb.phase = "probe-back"
    -- 10e: 这里不补 refresh debt。probe 回来时窗正在开/刚 ready, 用户开始打字;
    -- 此刻一次同步 AX 撞忙碌 iTerm 冻主线程 ~1.5s(12-03 真机)。欠账留到 endFlow。
    if flow.cancelled then return end
    if deferOpen and not flow.opened then
      probe.status, probe.result = result.ok and "ok" or "failed", result
      if not result.ok and not (state.keyBuffer and state.keyBuffer.keys > 0) then
        stopKeyBuffer()
        flow.done = true
        timing.outcome = "probe-failed"
        endFlow()
        reportError(result)
        state.dialogGuard = false
        return
      end
      if result.ok then flushStore() end
      openPrompt()
      return
    end
    if not result.ok then
      probe.status, probe.result = "failed", result
      local prompt = state.notePrompt
      if flow.savedNote then
        -- 原生兜底框已交卷但选区没了: 字放进剪贴板并明说, 不让它凭空消失
        giveBackClipboard()
        if hs.pasteboard then pcall(hs.pasteboard.setContents, flow.savedNote) end
        reportError(result)
        notify(T("prompt.kept_in_clipboard"))
        flow.done = true
        timing.outcome = "kept-in-clipboard"
        endFlow()
        restoreOriginAndRefresh(origin)
      elseif prompt and (prompt.hasText or (state.keyBuffer and state.keyBuffer.keys > 0)) then
        prompt.resolve(errorText(result)) -- 有字: 窗不关, 框内报错, 只认 Esc
      elseif prompt then
        prompt.finish(BUTTON_CANCEL, "")
        reportError(result)
      else
        flow.failedEarly = true -- 窗还没开: 开窗时再定
      end
      return
    end
    probe.status, probe.result = "ok", result
    if state.notePrompt then
      timing.store_deferred = 1
    else
      flushStore()
    end
    if flow.savedNote then
      local note = flow.savedNote
      flow.savedNote = nil
      flow.done = true
      timing.outcome = "saved"
      giveBackClipboard()
      flushStore()
      noteBufferStats()
      endFlow()
      commitNote(origin, note)
      return
    end
    if state.notePrompt then
      state.notePrompt.setQuote(result.quote or "")
      state.notePrompt.resolve(nil)
    end
  end

  if not runBridgeFast(probeArgs, guard("probe", onProbe), function(kind)
    timing.probe_via = kind
    timing.daemon_restarts = state.daemonRestarts
  end) then
    stopKeyBuffer()
    flow.done = true
    stopHeartbeat()
    state.refreshCostSink = nil
    if not heldBefore then releaseRefreshHold() end
    return
  end
  hb.phase = "probe-sent"
  state.targetWindow = origin
  state.dialogGuard = true
  openPrompt = function()
  flow.opened = true
  whenDialogHostFocused(guard("open", function(focusConfirmed, attempts)
    timing.focus = clockNow()
    hb.phase = "focus"
    recordDialogFocus(focusConfirmed, attempts)
    if flow.cancelled then return end
    if flow.failedEarly and not (state.keyBuffer and state.keyBuffer.keys > 0) then
      -- 选区根本没取到且没打字: 跟旧版一样只报错, 不开空窗
      stopKeyBuffer()
      reportError(probe.result)
      flow.done = true
      timing.outcome = "probe-failed"
      giveBackClipboard()
      endFlow()
      state.dialogGuard = false
      restoreOriginAndRefresh(origin)
      return
    end
    local quote = probe.status == "ok" and probe.result.quote or nil
    local gate = {
      screenFrame = screenCache,
      status = function() return probe.status end,
      onReady = function(info)
        timing.ready = timing.ready or clockNow()
        if type(info) == "table" then
          timing.ready_attempts = info.attempts
          timing.ready_focused = info.focused
          timing.kicks = info.kicks
        end
        hb.phase = "ready"
        if state.keyBuffer then
          noteBufferStats(state.keyBuffer)
          local alive = 1
          pcall(function()
            if state.keyBuffer.tap.isEnabled then alive = state.keyBuffer.tap:isEnabled() and 1 or 0 end
          end)
          timing.tap_alive = alive
          timing.buffered = state.keyBuffer.keys
          timing.replayed = replayKeyBuffer()
        end
        if probe.status == "failed" and state.notePrompt then
          state.notePrompt.resolve(errorText(probe.result))
        end
      end,
      onStats = function(st)
        timing.js_keydown = tonumber(st.keydown)
        timing.js_cstart = tonumber(st.cstart)
        timing.js_cend = tonumber(st.cend)
        timing.final_len = tonumber(st.len)
      end,
      beforeNative = function()
        local dead = stopKeyBuffer()
        if not dead or dead.keys == 0 then return nil end
        timing.buffered = dead.keys
        local text, lost = asciiFromKeys(dead.events)
        if lost > 0 then
          timing.lost = lost
          notify(T("prompt.keys_lost", lost))
        end
        return text
      end,
    }
    local showStarted = clockNow()
    local carrier = showNotePrompt(quote, anchorRect, origin, guard("done", function(button, note, reason)
      if flow.done then return end
      noteBufferStats(stopKeyBuffer())
      noteBufferStats()
      flushStore() -- 窗已关: 推迟的副作用此刻补上(落账前 pending 必须先带上 spans)
      giveBackClipboard() -- 窗关即归还 iTerm 自动复制占掉的剪贴板
      if reason == "click-outside" then
        -- 用户点去了别处: 焦点归她点的地方, 不抢回 iTerm
        flow.done = true
        timing.outcome = "click-outside"
        endFlow()
        state.dialogGuard = false
        scheduleRefresh()
        return
      end
      if button ~= BUTTON_SAVE or not note or note:match("^%s*$") then
        flow.done = true
        timing.outcome = timing.outcome or "cancelled"
        endFlow()
        restoreOriginAndRefresh(origin)
        return
      end
      if probe.status == "pending" then
        flow.savedNote = note -- 原生兜底框(阻塞)交卷时 probe 还没回: 等它
        return
      end
      if probe.status == "failed" then
        if hs.pasteboard then pcall(hs.pasteboard.setContents, note) end
        reportError(probe.result)
        notify(T("prompt.kept_in_clipboard"))
        flow.done = true
        timing.outcome = "kept-in-clipboard"
        endFlow()
        restoreOriginAndRefresh(origin)
        return
      end
      flow.done = true
      timing.outcome = "saved"
      endFlow()
      commitNote(origin, note)
    end), gate)
    timing.shown = timing.shown or clockNow()
    timing.show_cost_ms = (clockNow() - showStarted) * 1000
    timing.carrier = carrier
    hb.phase = "shown"
  end))
  end
  if not deferOpen then openPrompt() end
end

local function cancelSelectionConfirm()
  if state.selectionConfirmTimer then
    state.selectionConfirmTimer:stop()
    state.selectionConfirmTimer = nil
  end
  state.selectionConfirm = nil
end

local function rangeChanged(before, after)
  if type(after) ~= "table" or (tonumber(after.length) or 0) <= 0 then
    return false
  end
  if type(before) ~= "table" then return true end
  return tonumber(before.location) ~= tonumber(after.location)
      or tonumber(before.length) ~= tonumber(after.length)
end

local function recordUx5(stage, detail)
  state.ux5Last = {
    stage = stage,
    detail = detail,
    ts = os.time(),
  }
  K.ux5Ring(stage, detail)
end

-- UX#15b (12/03): ux5 诊断盲区——末次 stage 只在内存, 上游被拦现场破不了案。
-- 定长环形缓冲: 只 stage 枚举 + detail 开头的枚举词 + 松手后的 zone + 时刻;
-- 中间态只进环不落盘, 终态才写(每次点击最多一次写盘)。集合用 = 1(= true 会被 i18n 闸当成错误码表)。
K.UX5_RING_SIZE = 20
K.UX5_RING_PATH = RUNTIME .. "/diag/ux5_ring.json"
K.UX5_RING_QUIET = { ["mouse-down-buffered"] = 1, ["drag-injected"] = 1, ["verify-wait"] = 1 }
K.UX5_RING_ZONE = { ["verify-failed"] = 1, ["confirm-armed"] = 1, ["chrome-swipe"] = 1,
                    ["blank-swipe"] = 1 }
state.ux5Ring = {}
function K.ux5Ring(stage, detail)
  local item = { stage = tostring(stage):match("^[%a][%w%-]*") or "?",
                 t = math.floor(clockNow() * 1000) / 1000 }
  local word = detail ~= nil and tostring(detail):match("^[%a][%w%-]*") or nil
  if word then item.detail = word:sub(1, 32) end
  if K.UX5_RING_ZONE[item.stage] and K.ux15Zone then item.zone = K.ux15Zone() end
  table.insert(state.ux5Ring, item)
  while #state.ux5Ring > K.UX5_RING_SIZE do table.remove(state.ux5Ring, 1) end
  if not K.UX5_RING_QUIET[item.stage] then
    pcall(hs.json.write, { v = 1, ring = state.ux5Ring }, K.UX5_RING_PATH, false, true)
  end
end

local function pasteboardSelectionChanged(beforeCount)
  if beforeCount == nil or not hs.pasteboard
      or not hs.pasteboard.changeCount or not hs.pasteboard.getContents then
    return false
  end
  local ok, changed = pcall(function()
    local count = hs.pasteboard.changeCount()
    local contents = hs.pasteboard.getContents()
    return tonumber(count) and tonumber(count) > tonumber(beforeCount)
        and type(contents) == "string" and #contents > 0
  end)
  return ok and changed == true
end

local function currentPasteboardCount()
  if not hs.pasteboard or not hs.pasteboard.changeCount then return nil end
  local ok, count = pcall(hs.pasteboard.changeCount)
  if ok then return tonumber(count) end
  return nil
end

-- —— UX#15 空划拉贴便签 (2026-12-03) ——————————————————————————
-- 寄生在 UX#5 取证尾巴上: 取证失败(没划出新选区、剪贴板没动)且划拉两端都落在
-- tracker 报的 CC 输入框带内 → 走 ⌘⇧S 同一条 send(全部在账+清账, 不回车)。
-- 零新 tap、零新 AX(复用末次取证)、剪贴板全程不读不写; 计数只记枚举→数字。
K.UX15_DEBOUNCE = 1.0
K.UX15_DIAG_PATH = RUNTIME .. "/diag/ux15.json"
state.ux15Counts = {}
function K.ux15Count(kind)
  state.ux15Counts[kind] = (state.ux15Counts[kind] or 0) + 1
  pcall(hs.json.write, { v = 1, counts = state.ux15Counts, updated = math.floor(clockNow()) },
    K.UX15_DIAG_PATH, false, true)
end
-- 划拉两端(lastDragRect 的 down_y/up_y)是否落在输入框带内: in / out / no-input-row / no-geometry
function K.ux15Zone()
  local g, t, d = state.renderGeometry, state.lastTracker, state.lastDragRect
  if not g or not g.cellH or g.cellH <= 0 or type(d) ~= "table" then return "no-geometry" end
  local top = type(t) == "table" and tonumber(t.input_top)
  local bottom = type(t) == "table" and tonumber(t.input_bottom)
  if not top or not bottom or bottom < top then return "no-input-row" end
  local y0 = g.frame.y + g.top + top * g.cellH
  local y1 = g.frame.y + g.top + (bottom + 1) * g.cellH
  local function inside(y) return tonumber(y) and y >= y0 and y < y1 end
  return (inside(d.down_y) and inside(d.up_y)) and "in" or "out"
end
function K.ux15ChromeOnly()
  local t = state.lastTracker
  return K.ux15Zone() == "in" and type(t) == "table" and t.input_empty == true
end
-- 剥掉 CC 外框字符与空白后为空 = 只复制了外框
function K.ux15ChromeText(text)
  if type(text) ~= "string" then return false end
  local rest = text:gsub("\226\157\175", ""):gsub("\226\128\186", ""):gsub(">", "")
      :gsub("\226\148\128", ""):gsub("\194\160", ""):gsub("%z", "")
  return K.collapseText(rest) == ""
end

-- UX#15e: 读一次"选中的文本"只为做白条鉴定(是不是纯空白/框线), 判完即弃,
-- 不入 state 不入日志。AX 读不到时, copy-on-select 恰好多一次的剪贴板文本可代判。
local function selectedTextString(window)
  if state.ux15SelectedTextProvider then
    return state.ux15SelectedTextProvider(window)
  end
  if not window or type(hs.accessibilityState) ~= "function"
      or not hs.accessibilityState() then return nil end
  local ok, text = pcall(function()
    local textArea = focusedTextArea(window)
    if not textArea then return nil end
    return textArea:attributeValue("AXSelectedText")
  end)
  if ok and type(text) == "string" then return text end
  return nil
end

function K.ux15BlankSelection(window, pasteboardCount)
  local text = selectedTextString(window)
  if type(text) == "string" then return K.ux15ChromeText(text) end
  local count = currentPasteboardCount()
  if pasteboardCount and count == pasteboardCount + 1 then
    local okClip, clip = pcall(hs.pasteboard.getContents)
    if okClip and type(clip) == "string" then return K.ux15ChromeText(clip) end
  end
  return false
end
-- copy-on-select 若恰好自动复制了一次外框 → 写回划拉起点时的内存快照(UX#12 同一闸);
-- 复制可能晚到, 没见到就 0.25s 后再看一眼。结果只记枚举。
function K.ux15GiveBack(late)
  local d = state.lastDragRect
  local snap = type(d) == "table" and d.clip or nil
  if type(snap) ~= "table" then return K.ux15Count("clip-none") end
  local ok, now = pcall(hs.pasteboard.changeCount)
  if not ok or now == nil then return K.ux15Count("clip-unavailable") end
  if now == snap.count then
    if not late then hs.timer.doAfter(0.25, function() K.ux15GiveBack(true) end) end
    return late and K.ux15Count("clip-not-copied") or nil
  end
  d.clip = nil -- 快照只用一次; UX#12 建签路径不会再拿它
  if now ~= snap.count + 1 then return K.ux15Count("clip-changed") end
  local okText, text = pcall(hs.pasteboard.getContents)
  if not okText or not K.ux15ChromeText(text) then return K.ux15Count("clip-mismatch") end
  local okWrite = pcall(function()
    if next(snap.data) == nil then hs.pasteboard.clearContents() else hs.pasteboard.writeAllData(snap.data) end
  end)
  K.ux15Count(okWrite and "clip-restored" or "clip-unavailable")
end
function K.ux15Try(window, pasteboardCount, chromeOnly)
  if state.notePrompt or state.refreshHold or state.dialogGuard then return K.ux15Count("busy") end
  local t = state.lastTracker
  if type(t) ~= "table" or type(t.anchors) ~= "table" or next(t.anchors) == nil then
    return K.ux15Count("no-notes") -- 账里没锚(tracker 只跟在账锚)
  end
  local zone = K.ux15Zone()
  if zone == "no-geometry" then return K.ux15Count("no-notes") end
  if zone == "no-input-row" then return K.ux15Count("no-input-row") end
  if zone ~= "in" then return K.ux15Count("outside-zone") end
  if not chromeOnly then -- 框里有她的字: 严格判空(AX 无选区且剪贴板计数没动)
    local count = currentPasteboardCount()
    if pasteboardCount == nil or count == nil or count ~= pasteboardCount then
      return K.ux15Count("not-empty-pb")
    end
    local after = state.ux15After
    if type(after) ~= "table" then return K.ux15Count("ax-unknown") end
    if (tonumber(after.length) or 0) > 0 then return K.ux15Count("not-empty-ax") end
  end
  local now = clockNow()
  if state.ux15LastFire and now - state.ux15LastFire < K.UX15_DEBOUNCE then
    return K.ux15Count("debounce")
  end
  local front = focusedITermWindow()
  if not front or front:id() ~= window:id() then return K.ux15Count("busy") end
  state.ux15LastFire = now
  K.ux15Count("fired")
  if state.ux15Send then state.ux15Send() else K.ux15Send() end
end

local function armSelectionConfirm(window, before, point, pasteboardCount)
  local after = selectedTextEvidence(window, point)
  state.ux15After = after -- UX#15: 末次取证留给空划拉判定, 不再多读一次 AX
  local axChanged = rangeChanged(before, after)
  local pasteboardChanged = pasteboardSelectionChanged(pasteboardCount)
  if not axChanged and not pasteboardChanged then return false end
  -- UX#15b: 框带内且框里没有她的字 → 能选中的只有 CC 外框(❯/横线), 不可能是内容:
  -- 不武装 Enter(遮断误建签), copy-on-select 自动复制的那一下按快照还回去, 按空划拉处理。
  if K.ux15ChromeOnly() then
    cancelSelectionConfirm()
    recordUx5("chrome-swipe", axChanged and "ax" or "pasteboard")
    K.ux15GiveBack()
    K.ux15Try(window, pasteboardCount, true)
    return true
  end
  -- UX#15e (用户截图案 12/07): 框带内+框里有草稿时, 划空白格照样产生"非空选区"
  -- (空格/NUL 格), 原先被保守拒掉(正是 not-empty-ax 桶攒的误伤)。白条鉴定:
  -- 选中文本剥壳(空白/NUL/框线字符)后为空 = 划的是空白不是字 → 按空划拉贴,
  -- 贴进光标处接在草稿后, 剪贴板按 UX#12 同闸归还。选中真字 → 走正常选字, 零回归。
  if K.ux15Zone() == "in" and K.ux15BlankSelection(window, pasteboardCount) then
    cancelSelectionConfirm()
    recordUx5("blank-swipe", axChanged and "ax" or "pasteboard")
    K.ux15GiveBack()
    K.ux15Try(window, pasteboardCount, true)
    return true
  end
  -- UX#15 攒数据: 输入带里划出了非空选区(真字, 正常选字)
  if K.ux15Zone() == "in" then K.ux15Count(axChanged and "not-empty-ax" or "not-empty-pb") end
  cancelSelectionConfirm()
  state.selectionConfirm = {
    windowId = window:id(),
    deadline = hs.timer.secondsSinceEpoch() + SELECTION_CONFIRM_SECONDS,
  }
  state.selectionConfirmTimer = hs.timer.doAfter(
    SELECTION_CONFIRM_SECONDS, function()
      recordUx5("confirm-cancelled", "timeout")
      cancelSelectionConfirm()
    end
  )
  recordUx5("confirm-armed", axChanged and "ax" or "pasteboard")
  local clip = state.lastDragRect and state.lastDragRect.clip
  if clip then
    clip.after = currentPasteboardCount()
    hs.timer.doAfter(0.25, function()
      -- 自动复制晚到: 只认"恰好多出一次"; 再往后的变化都算她自己的
      local count = currentPasteboardCount()
      if clip.after == clip.count and count == clip.count + 1 then clip.after = count end
    end)
  end
  -- 无显式 cue(评审 UX#5 二审裁定, 用户 11/30 亲点砍掉原中央 alert)
  return true
end

local function verifyDraggedSelection(
    window, before, point, pasteboardCount, attempt)
  attempt = attempt or 1
  if armSelectionConfirm(window, before, point, pasteboardCount) then return end
  -- UX#15d 快路(协作者方案, 评审补剪贴板条款): 框带内+空框时不存在真选区竞态,
  -- 首次取证失败即贴, 不等满 6 拍; 必须走 chromeOnly+GiveBack 组合拳——
  -- copy-on-select 可能在贴入后才把外框字符送进剪贴板, GiveBack 的 0.25s
  -- 晚到复查窗负责按 UX#12 契约还回去。known-edge: input_empty 是 tracker
  -- ~8Hz 快照, "打完字 160ms 内立刻空划拉"理论上会误贴进草稿, 物理上不可及。
  if K.ux15ChromeOnly() and validITermWindow(window) then
    recordUx5("verify-failed", "fast-empty attempts=" .. tostring(attempt))
    K.ux15GiveBack()
    K.ux15Try(window, pasteboardCount, true)
    return
  end
  if attempt >= 6 or not validITermWindow(window) then
    recordUx5("verify-failed", "attempts=" .. tostring(attempt))
    if attempt >= 6 and validITermWindow(window) then K.ux15Try(window, pasteboardCount) end
    return
  end
  hs.timer.doAfter(0.04, function()
    verifyDraggedSelection(
      window, before, point, pasteboardCount, attempt + 1
    )
  end)
end

local function modifierList(flags, forceAlt)
  flags = type(flags) == "table" and flags or {}
  local result = {}
  for _, name in ipairs({ "cmd", "alt", "shift", "ctrl", "fn" }) do
    if flags[name] or (name == "alt" and forceAlt) then
      table.insert(result, name)
    end
  end
  return result
end

local function postMouseEvent(eventType, point, flags, forceAlt)
  local synthetic = hs.eventtap.event.newMouseEvent(
    eventType, point, modifierList(flags, forceAlt)
  )
  if not synthetic then return false end
  synthetic:setProperty(
    hs.eventtap.event.properties.eventSourceUserData, UX5_EVENT_MARKER
  )
  synthetic:setProperty(
    hs.eventtap.event.properties.mouseEventClickState, 1
  )
  synthetic:post()
  return true
end

local function unmodifiedMouseFlags(flags)
  flags = type(flags) == "table" and flags or {}
  return not flags.cmd and not flags.alt and not flags.shift
      and not flags.ctrl and not flags.fn
end

local function pointInFrame(point, frame)
  if type(point) ~= "table" or type(frame) ~= "table" then return false end
  local x, y = tonumber(point.x), tonumber(point.y)
  local fx, fy = tonumber(frame.x), tonumber(frame.y)
  local fw, fh = tonumber(frame.w), tonumber(frame.h)
  if not (x and y and fx and fy and fw and fh) then return false end
  return x >= fx and x < fx + fw and y >= fy and y < fy + fh
end

-- 几何放行的唯一例外: 指针下那扇窗能被 hs.window 认出、且属于 iTerm 和
-- Hammerspoon 以外的 app(真有别的 app 窗口盖在 iTerm 上)→ 仍按原生处理。
-- 我们自己的 canvas 认不出(nil)或认成 Hammerspoon, 都不算外来窗。
local function foreignWindowOwns(windowId)
  if not windowId or not hs.window or not hs.window.get then return false end
  local ok, other = pcall(hs.window.get, windowId)
  if not ok or not other then return false end
  local okApp, app = pcall(function() return other:application() end)
  if not okApp or not app then return false end
  local bundle = app:bundleID()
  return bundle ~= ITERM_BUNDLE_ID and bundle ~= HAMMERSPOON_BUNDLE_ID
end

local function handleSelectionMouseEvent(event, eventType)
  local properties = hs.eventtap.event.properties
  if event:getProperty(properties.eventSourceUserData) == UX5_EVENT_MARKER then
    return false
  end

  local types = hs.eventtap.event.types
  if eventType == types.leftMouseDown and state.notePrompt then
    -- UX#6 点外取消(用户 11/30 点单): 空窗点外即弃, 有字只认 Esc;
    -- 点击本身一律放行, 照常落到她点的地方。
    local prompt = state.notePrompt
    if not pointInFrame(event:location(), prompt.frame) then
      if prompt.hasText then
        state.ux6Last = { carrier = "webview", outside = "kept-has-text" }
      else
        prompt.finish(BUTTON_CANCEL, "", "click-outside")
        state.ux6Last = { carrier = "webview", outside = "cancelled" }
      end
    end
    return false
  end
  if eventType == types.leftMouseDown then
    cancelSelectionConfirm()
    local window = focusedITermWindow()
    local point = event:location()
    local eventWindowId = event:getProperty(
      properties.mouseEventWindowUnderMousePointer
    )
    local clickState = tonumber(event:getProperty(properties.mouseEventClickState)) or 1
    local flags = event:getFlags() or {}
    if not window then
      state.dragGesture = nil
      recordUx5("mouse-down-rejected", "no-frontmost-iterm")
      return false
    end
    -- 门卫: id 相等走快速通道; 否则按几何判定。WP3 锚点 canvas 浮在 iTerm
    -- 上方, 即便点击穿透, 窗口服务器仍把它报成指针下窗口, 只比 id 会让
    -- "屏上有锚就划拉必拒"。(评审确诊 / 修, 2026-11-30)
    local expectedId = window:id()
    if eventWindowId ~= expectedId
        and (not pointInFrame(point, window:frame())
             or foreignWindowOwns(eventWindowId)) then
      state.dragGesture = nil
      recordUx5("mouse-down-rejected", string.format(
        "window-id-mismatch event=%s expected=%s point=%s,%s",
        tostring(eventWindowId), tostring(expectedId),
        tostring(point and point.x), tostring(point and point.y)
      ))
      return false
    end
    if clickState ~= 1 then
      state.dragGesture = nil
      recordUx5("mouse-down-rejected", "not-single-click")
      return false
    end
    if not unmodifiedMouseFlags(flags) then
      state.dragGesture = nil
      recordUx5("mouse-down-rejected", "modifier-present")
      return false
    end
    local before = selectedTextEvidence(window, point)
    if not before then
      recordUx5("mouse-down-rejected", "ax-evidence-nil")
      return false -- AX doubt: preserve native mouse path.
    end
    state.dragGesture = {
      window = window,
      windowId = window:id(),
      origin = { x = point.x, y = point.y },
      last = { x = point.x, y = point.y },
      flags = flags,
      t0 = hs.timer.secondsSinceEpoch(),
      before = before,
      pasteboardCount = currentPasteboardCount(),
      dragged = false,
    }
    recordUx5("mouse-down-buffered", nil)
    return true -- buffer down until click-vs-drag is known
  end

  local gesture = state.dragGesture
  if not gesture then return false end
  local point = event:location()
  gesture.last = { x = point.x, y = point.y }
  if eventType == types.leftMouseDragged then
    local dx = point.x - gesture.origin.x
    local dy = point.y - gesture.origin.y
    if not gesture.dragged and math.sqrt(dx * dx + dy * dy) >= DRAG_THRESHOLD then
      gesture.dragged = true
      gesture.clip = K.snapshotClipboard() -- UX#12: iTerm 还没选中, 剪贴板还是她的
      postMouseEvent(types.leftMouseDown, gesture.origin, gesture.flags, true)
      recordUx5("drag-injected", nil)
    end
    if gesture.dragged then
      postMouseEvent(types.leftMouseDragged, point, gesture.flags, true)
    end
    return true
  end

  if eventType == types.leftMouseUp then
    state.dragGesture = nil
    if not gesture.dragged then
      -- A plain click was only delayed, never changed: replay it verbatim.
      postMouseEvent(types.leftMouseDown, gesture.origin, gesture.flags, false)
      postMouseEvent(types.leftMouseUp, point, gesture.flags, false)
      return true
    end
    postMouseEvent(types.leftMouseUp, point, gesture.flags, true)
    state.lastDragRect = {
      rect = dragEnvelope(gesture.origin, point),
      ts = hs.timer.secondsSinceEpoch(),
      -- UX#7 第二病因诊断: 只留像素 y 与时刻, 建签时换算成行号随 probe 落日志
      down_y = gesture.origin.y, up_y = point.y, down_t = gesture.t0,
      clip = gesture.clip,
    }
    recordUx5("verify-wait", nil)
    hs.timer.doAfter(0.06, function()
      if validITermWindow(gesture.window) then
        verifyDraggedSelection(
          gesture.window, gesture.before, point, gesture.pasteboardCount, 1
        )
      end
    end)
    return true
  end
  return false
end

local function plainKey(flags)
  return unmodifiedMouseFlags(flags)
end

local function handleSelectionKeyEvent(event, eventType)
  local types = hs.eventtap.event.types
  local keyCode = event:getKeyCode()
  if eventType == types.keyUp and state.suppressedConfirmKey == keyCode then
    state.suppressedConfirmKey = nil
    return true
  end
  if eventType ~= types.keyDown then return false end
  if not state.selectionConfirm then
    state.suppressedConfirmKey = nil
    return false
  end

  local confirm = state.selectionConfirm
  local window = focusedITermWindow()
  if hs.timer.secondsSinceEpoch() > confirm.deadline
      or not window or window:id() ~= confirm.windowId then
    recordUx5("confirm-cancelled", "expired-or-window-changed")
    cancelSelectionConfirm()
    return false
  end
  if not plainKey(event:getFlags() or {}) then
    recordUx5("confirm-cancelled", "modified-key")
    cancelSelectionConfirm()
    return false
  end
  if keyCode == 36 or keyCode == 76 then -- Return or keypad Enter
    recordUx5("enter-confirmed", tostring(keyCode))
    cancelSelectionConfirm()
    state.suppressedConfirmKey = keyCode
    hs.timer.doAfter(0, function()
      if state.ux5TriggerAdd then state.ux5TriggerAdd() else addHotkey() end
    end)
    return true
  end
  if keyCode == 53 then -- Escape cancels without leaking into the TUI.
    recordUx5("confirm-cancelled", "escape")
    cancelSelectionConfirm()
    state.suppressedConfirmKey = keyCode
    return true
  end
  recordUx5("confirm-cancelled", "other-key=" .. tostring(keyCode))
  cancelSelectionConfirm() -- any other key keeps its normal meaning
  return false
end

local function selectionEventCallback(event)
  local eventType = event:getType()
  local types = hs.eventtap.event.types
  if eventType == types.leftMouseDown or eventType == types.leftMouseDragged
      or eventType == types.leftMouseUp then
    return handleSelectionMouseEvent(event, eventType)
  end
  return handleSelectionKeyEvent(event, eventType)
end

local function isUx5Enabled()
  local config = readJson(APPEARANCE_PATH)
  if type(config) ~= "table" then return false end
  local ux5 = config.ux5
  if type(ux5) ~= "table" then return false end
  return ux5.enabled == true
end

local function startSelectionTap()
  if state.selectionTap then return true end
  -- rev D: opt-in only. UX#5 selection tap can intercept mouse events; any
  -- bug here (including subtle ones in future diagnostics patches) must not
  -- swallow a click. Default is off until the user explicitly opts in via
  -- appearance.json {"ux5": {"enabled": true}}. option+⌘⇧A path is unaffected.
  if not isUx5Enabled() then return false end
  if not hs.eventtap or not hs.eventtap.event or not hs.eventtap.new then
    return false
  end
  local types = hs.eventtap.event.types
  state.selectionTap = hs.eventtap.new({
    types.leftMouseDown, types.leftMouseDragged, types.leftMouseUp,
    types.keyDown, types.keyUp,
  }, selectionEventCallback):start()
  return state.selectionTap ~= nil
end

local function stopSelectionTap()
  cancelSelectionConfirm()
  state.dragGesture = nil
  state.suppressedConfirmKey = nil
  if state.selectionTap then state.selectionTap:stop(); state.selectionTap = nil end
end

-- WP10: 链路本体只此一份, ⌘⇧S/X 热键与菜单栏共用(调用方负责前台判定)。
local function doSend()
  runBridge({ "send" }, function(result)
    if result.ok then notify(T("send.done", tonumber(result.sent) or 0)); scheduleRefresh()
    else reportError(result) end
  end)
end

local function doClear()
  runBridge({ "clear" }, function(result)
    if result.ok then
      state.expanded = {}
      notify(T("clear.done", tonumber(result.cleared) or 0))
      scheduleRefresh()
    else reportError(result) end
  end)
end

local function sendHotkey()
  if not focusedITermWindow() then return end
  doSend()
end

-- UX#15: 与 ⌘⇧S 同一条 send; 账空(竞态)静默, 不弹报错
function K.ux15Send()
  runBridge({ "send" }, function(result)
    if result.ok then notify(T("send.done", tonumber(result.sent) or 0)); scheduleRefresh()
    elseif result.error ~= "empty-ledger" then reportError(result) end
  end)
end

local function clearHotkey()
  if not focusedITermWindow() then return end
  doClear()
end

setHotkeysEnabled = function(enabled)
  for _, hotkey in pairs(state.hotkeys) do
    if enabled then hotkey:enable() else hotkey:disable() end
  end
end

local function applyUnfocus(frontBundleID)
  local kind = K.frontKind(frontBundleID)
  if K.ownClickHolds(kind) then
    -- UX#14: 本方点击引起的焦点抖动。热键不关, 不清屏; HS 抢了前台就把焦点还给 iTerm
    if kind == "hammerspoon" and not K.focusReturnBlocked() and validITermWindow(state.targetWindow) then
      state.targetWindow:focus()
      return "preserved-refocused"
    end
    return "preserved-own-click"
  end
  setHotkeysEnabled(false)
  if state.dialogGuard then
    return "preserved"
  end
  K.focusClearDiag("unfocus", kind)
  clearDrawing()
  return "cleared"
end

local function retryStartupFocus()
  if not state.running then return false end
  if not focusedITermWindow() then return false end
  setHotkeysEnabled(true)
  scheduleRefresh()
  return true
end

local function scheduleStartupFocusRetries()
  state.startupFocusTimers = {}
  for _, delay in ipairs({ 0.5, 1.5 }) do
    local timer = hs.timer.doAfter(delay, function()
      -- A callback from a controller instance that has since been stopped or
      -- reloaded must never resurrect its hotkeys.
      if state.running then retryStartupFocus() end
    end)
    table.insert(state.startupFocusTimers, timer)
  end
end

-- —— WP10 菜单栏小面板 (2026-12-01) ——————————————————————————
-- 纯函数/IO/外壳在 menubar_panel.lua; 这里只做与 controller 状态相连的接线。

local function readFile(path)
  local file = io.open(path, "r")
  if not file then return nil end
  local text = file:read("a")
  file:close()
  return text
end

local function configDeps()
  return {
    readJson = readJson,
    encode = function(t) return hs.json.encode(t, true) end,
  }
end

-- 划拉建签热切换: 写 appearance.json 后立刻起/停 tap, 免 reload。
-- 评审 12/1 刺2: 输入窗开着时关掉 tap——输入窗的 finish 回调挂在窗自身
-- (state.notePrompt), 不挂 tap, 所以不会悬空; 只是"点外取消"随 tap 一起
-- 消失, 该窗退化为 Esc/↵-only, 属设计内。再打开 tap, 点外取消即恢复。
local function setUx5Enabled(on)
  if not Panel then return false, "no-panel" end
  local ok, info = Panel.updateConfig(APPEARANCE_PATH,
    function(config) return Panel.withUx5(config, on) end, configDeps())
  if not ok then notify(T("config.write_failed_ux5", tostring(info))); return false, info end
  if info then notify(T("config.backed_up", info:match("[^/]+$") or info)) end
  if on == true then startSelectionTap() else stopSelectionTap() end
  return true
end

local function setMarker(hex, alpha)
  if not Panel then return false, "no-panel" end
  if not Panel.withMarker({}, hex, alpha) then return false, "invalid-value" end
  local ok, info = Panel.updateConfig(APPEARANCE_PATH,
    function(config) return Panel.withMarker(config, hex, alpha) end, configDeps())
  if not ok then notify(T("config.write_failed_marker", tostring(info))); return false, info end
  if info then notify(T("config.backed_up", info:match("[^/]+$") or info)) end
  scheduleRefresh()
  return true
end

-- 回灌模版: 页面每次输入都发全文, 这里 debounce 落盘; 关窗/卸载时 flush。
-- 半成品模版落盘无妨: bridge 坏模版回退默认是既有契约(评审 12/1 口径)。
local function flushTemplate()
  if state.templateTimer then state.templateTimer:stop(); state.templateTimer = nil end
  local text = state.pendingTemplate
  if text == nil or not Panel then return true end
  state.pendingTemplate = nil
  local ok, err = Panel.writeTemplate(TEMPLATE_PATH, text)
  if not ok then notify(T("config.write_failed_template", tostring(err))) end
  return ok
end

local function queueTemplate(text)
  state.pendingTemplate = tostring(text or "")
  if state.templateTimer then state.templateTimer:stop() end
  state.templateTimer = hs.timer.doAfter(Panel.TEMPLATE_DEBOUNCE, flushTemplate)
end

local function setLanguage(language)
  if not Panel then return false, "no-panel" end
  local lang = Strings.normalize(language)
  local ok, info = Panel.updateConfig(APPEARANCE_PATH, function(config)
    local out = {}
    for k, v in pairs(config) do out[k] = v end
    out.language = lang
    return out
  end, configDeps())
  if not ok then notify(T("config.write_failed_language", tostring(info))); return false, info end
  if info then notify(T("config.backed_up", info:match("[^/]+$") or info)) end
  return true
end

local function settingsBoot()
  local config = Panel.readConfig(APPEARANCE_PATH, configDeps())
  local marker = markerAppearanceFromConfig(config)
  local language = currentLanguage()
  return {
    template = Panel.readTemplate(TEMPLATE_PATH),
    ux5 = isUx5Enabled(),
    color = marker.color.hex,
    mode = marker.mode,
    alphaRange = Panel.alphaRange(marker.mode),
    alpha = Panel.clampAlpha(marker.color.alpha, marker.mode),
    presets = Panel.MARKER_PRESETS,
    language = language,
    languages = { { id = "en", label = "English" }, { id = "zh", label = "中文" } }, -- i18n-ok: endonyms
    strings = Strings.page(language),
  }
end

local function settingsMessage(body)
  if body.action == "language" then
    flushTemplate() -- 重渲染会以磁盘上的模版为初值, 先落盘, 一字不丢
    if setLanguage(body.lang) and state.settings and state.settings.rerender then
      state.settings.rerender(settingsBoot(), T("settings.title"))
    end
  elseif body.action == "ux5" then setUx5Enabled(body.on == true)
  elseif body.action == "marker" then setMarker(body.hex, body.alpha)
  elseif body.action == "template" then queueTemplate(body.text)
  end
end

-- 评审 12/1 刺1 · 设置窗与输入窗互斥(同屏最多一个 webview, Esc 归属不靠运气):
--   开设置时输入窗有字 → 不开, 提示; 字一个不丢。空输入窗 → 按取消收掉再开。
--   反向: ⌘⇧A/划拉建签时设置窗开着 → 先关设置(模版 flush), 再弹输入窗。
local function openSettings()
  if not Panel then notify(T("settings.unavailable")); return "no-panel" end
  if state.settings then
    local view = state.settings.view
    local win = view and view:hswindow()
    if win then win:focus() end
    return "focused"
  end
  if state.notePrompt then
    if state.notePrompt.hasText then
      notify(T("settings.blocked_by_prompt"))
      return "blocked-by-prompt"
    end
    state.notePrompt.finish(BUTTON_CANCEL, "")
  end
  local screen = hs.screen and hs.screen.mainScreen and hs.screen.mainScreen()
  local handle, reason = Panel.openSettings({
    htmlTemplate = readFile(SETTINGS_HTML_PATH),
    keysJs = readPromptKeysJs(),
    boot = settingsBoot(),
    title = T("settings.title"),
    frame = Panel.settingsFrame(screen and screen:frame()),
    onMessage = settingsMessage,
    onClose = function()
      state.settings = nil
      flushTemplate()
    end,
  })
  if not handle then notify(T("settings.open_failed", tostring(reason))); return reason end
  state.settings = handle
  return "opened"
end

closeSettings = function()
  if state.settings then state.settings.close() end
end

local function menuInput()
  local stateData = readJson(STATE_PATH)
  local anchors, tracking = nil, nil
  if type(stateData) == "table" and stateData.session_id then
    anchors = (readJson(ANCHORS_PATH) or {})[stateData.session_id] or {}
    local tracker = stateData.scroll_tracking
    if type(tracker) == "table" and tracker.session_id == stateData.session_id
        and type(tracker.anchors) == "table" then
      tracking = tracker.anchors
    end
  end
  return {
    anchors = anchors,
    tracking = tracking,
    ux5 = isUx5Enabled(),
    itermFocused = focusedITermWindow() ~= nil,
    t = T,
  }
end

-- 清单点击 = 置开(不 toggle: 点它就是想看)。iTerm 不在前台先把它叫回来,
-- 卡片随下一次 refresh 画出。
local function expandFromMenu(anchorId)
  if not focusedITermWindow() then
    local window = validITermWindow(state.targetWindow) and state.targetWindow or nil
    if not window then
      local app = hs.application.get(ITERM_BUNDLE_ID)
      window = app and app:mainWindow() or nil
    end
    if window then window:focus() end
  end
  state.expanded[anchorId] = true
  scheduleRefresh()
  return true
end

local function sendFromMenu()
  if not focusedITermWindow() then return "not-focused" end
  doSend()
  return "sent"
end

-- blockAlert 会把 Hammerspoon 拉到前台: 期间 dialogGuard 保住已画的锚,
-- 确认后先把焦点还给原 iTerm 窗口再走 clear。
local function clearFromMenu()
  local origin = focusedITermWindow()
  if not origin then return "not-focused" end
  state.dialogGuard = true
  local confirm = T("clear.confirm_button")
  local answer = hs.dialog.blockAlert(
    T("clear.confirm_title"), T("clear.confirm_body"), confirm, T("prompt.cancel"), "warning")
  state.dialogGuard = false
  if validITermWindow(origin) then origin:focus() end
  if answer ~= confirm then scheduleRefresh(); return "cancelled" end
  doClear()
  return "cleared"
end

local function openReadme()
  if hs.open then hs.open(README_PATH)
  else hs.execute("open " .. string.format("%q", README_PATH)) end
end

-- UX#7 第二病因: 一键导出脱敏诊断(行号/hash/状态, 无正文), 存桌面并在 Finder 里点出来
local function exportDiagnostics()
  runBridge({ "diag", "export" }, function(result)
    if not result.ok then
      notify(T("diag.export_failed", tostring(result.detail or result.error or "?")))
      return
    end
    local path = tostring(result.path or "")
    notify(T("diag.exported", tonumber(result.records) or 0, path:match("[^/]+$") or path))
    if path ~= "" and hs.task and hs.task.new then
      local task = hs.task.new("/usr/bin/open", nil, { "-R", path })
      if task then task:start() end
    end
  end)
end

local menuHandlers = {
  t = T,
  menuInput = menuInput,
  expand = expandFromMenu,
  send = sendFromMenu,
  clear = clearFromMenu,
  toggleUx5 = function() return setUx5Enabled(not isUx5Enabled()) end,
  settings = openSettings,
  reload = function() hs.reload() end,
  readme = openReadme,
  exportDiag = exportDiagnostics,
}

function M.start()
  if state.running then return true end
  state.running = true
  state.hotkeys.add = hs.hotkey.new({ "cmd", "shift" }, "A", addHotkey)
  state.hotkeys.send = hs.hotkey.new({ "cmd", "shift" }, "S", sendHotkey)
  state.hotkeys.clear = hs.hotkey.new({ "cmd", "shift" }, "X", clearHotkey)
  startSelectionTap()
  state.windowFilter = hs.window.filter.new("iTerm2")
  state.windowFilter:subscribe(hs.window.filter.windowFocused, function()
    setHotkeysEnabled(true); scheduleRefresh()
  end)
  state.windowFilter:subscribe(hs.window.filter.windowUnfocused, function()
    -- Give macOS time to report which app received focus. The Hammerspoon
    -- text prompt is an intentional exception: keep existing overlays drawn.
    hs.timer.doAfter(0.05, function()
      local app = hs.application.frontmostApplication()
      applyUnfocus(app and app:bundleID() or nil)
    end)
  end)
  -- WP3 also watches tracker snapshots. writeWindowFrame() is change-only,
  -- so reacting to state writes cannot create the old refresh loop.
  state.watcher = hs.pathwatcher.new(RUNTIME, anchorsChanged):start()
  pcall(startScrollTap) -- UX#9 滚轮预测; 失败只是不预测
  pcall(startDaemon) -- UX#11 常驻 bridge; 起不来就一直走一次性(=旧行为)
  local active = focusedITermWindow() ~= nil
  setHotkeysEnabled(active)
  if active then scheduleRefresh() end
  -- Right after hs.reload(), macOS may not have repopulated Hammerspoon's
  -- focused-window/AX view yet. If iTerm was already frontmost there will be
  -- no new windowFocused event, so retry twice after the subsystems settle.
  scheduleStartupFocusRetries()
  -- WP10: 安装即加载——HS 配置 dofile+start 即见菜单栏图标。失败只少图标, 不拖垮热键。
  if Panel and not state.menubar then
    local ok, bar = pcall(Panel.createMenubar, menuHandlers)
    state.menubar = ok and bar or nil
  end
  return true
end

function M.stop()
  state.running = false
  stopSelectionTap()
  stopScrollTap()
  stopDaemon()
  clearDrawing()
  if state.refreshTimer then state.refreshTimer:stop(); state.refreshTimer = nil end
  for _, timer in ipairs(state.startupFocusTimers) do timer:stop() end
  state.startupFocusTimers = {}
  if state.dialogFocusTimer then state.dialogFocusTimer:stop(); state.dialogFocusTimer = nil end
  if state.taskTimeout then state.taskTimeout:stop(); state.taskTimeout = nil end
  if state.activeTask and state.activeTask:isRunning() then state.activeTask:terminate() end
  state.activeTask = nil
  stopTracker()
  state.taskTimedOut = false
  state.dialogGuard = false
  state.targetWindow = nil
  if state.notePrompt then state.notePrompt.finish(BUTTON_CANCEL, "") end
  closeSettings()
  flushTemplate()
  if state.menubar then pcall(function() state.menubar:delete() end); state.menubar = nil end
  state.lastDragRect = nil
  if state.watcher then state.watcher:stop(); state.watcher = nil end
  if state.windowFilter then state.windowFilter:unsubscribeAll(); state.windowFilter = nil end
  for _, hotkey in pairs(state.hotkeys) do hotkey:delete() end
  state.hotkeys = {}
  return true
end

function M.status()
  local highlightCount = 0
  local highlightFrames = {}
  local highlightSpanFrames = {}
  for id, canvases in pairs(state.highlightCanvases) do
    highlightCount = highlightCount + 1
    highlightSpanFrames[id] = {}
    for _, canvas in ipairs(canvases) do
      local frame = canvas:frame()
      local stored = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
      table.insert(highlightSpanFrames[id], stored)
      if not highlightFrames[id] then highlightFrames[id] = stored end
    end
  end
  local popupCount = 0
  local popupFrames = {}
  local noteFrames = {}
  for id, canvas in pairs(state.noteCanvases) do
    popupCount = popupCount + 1
    local frame = canvas:frame()
    popupFrames[id] = { x = frame.x, y = frame.y, w = frame.w, h = frame.h }
  end
  -- Keep the old status names as aliases for marker count/frames so external
  -- diagnostics do not break when the envelope marker becomes a highlight.
  noteFrames = highlightFrames
  return {
    running = state.running,
    focused = focusedITermWindow() ~= nil,
    notesDrawn = highlightCount,
    noteFrames = noteFrames,
    highlightsDrawn = highlightCount,
    highlightFrames = highlightFrames,
    highlightSpanFrames = highlightSpanFrames,
    popupsDrawn = popupCount,
    popupFrames = popupFrames,
    displayCanvas = state.displayCanvas ~= nil,
    lastError = state.lastError,
    dialogGuard = state.dialogGuard,
    hasTargetWindow = validITermWindow(state.targetWindow),
    trackerRunning = state.trackerTask ~= nil and state.trackerTask:isRunning(),
    trackerSessionId = state.trackerSessionId,
    selectionTapRunning = state.selectionTap ~= nil,
    selectionConfirmArmed = state.selectionConfirm ~= nil,
    ux5Last = state.ux5Last,
  }
end

-- Isolated WP4 evidence hooks. They never read or write the user's live ledger and
-- are deliberately underscored so normal use stays on start/stop/refresh.
function M._testRender(frame, stateData, anchors, expanded)
  if expanded ~= nil then state.expanded = expanded end
  return renderAnchors(frame, stateData, anchors)
end

function M._testExpanded() return state.expanded end

-- UX#11 测试口
function M._testUx11()
  return {
    startDaemon = startDaemon, stopDaemon = stopDaemon, runBridgeFast = runBridgeFast,
    setRunning = function(on) state.running = on end,
    daemon = function() return state.daemon end,
    restarts = function() return state.daemonRestarts, state.daemonBackoff end,
  }
end

-- UX#10 测试口
function M._testUx10()
  return {
    addHotkey = addHotkey,
    keyBuffer = function() return state.keyBuffer end,
    prompt = function() return state.notePrompt end,
    setRunning = function(on) state.running = on end,
  }
end

-- UX#9 测试口
function M._testUx9()
  return {
    scroll = scrollEventCallback,
    anchorsChanged = anchorsChanged,
    startScrollTap = startScrollTap,
    stopScrollTap = stopScrollTap,
    predictedRows = predictedRows,
    setRunning = function(on) state.running = on end,
    setTracker = function(task) state.trackerTask = task end,
    stats = function() return state.predictStats end,
    vp = function() return { gain = state.scrollGainVp, wall = state.vpWall } end,
    state = function()
      return { events = state.scrollEvents, gain = state.scrollGain,
               predictedDy = state.predictedDy, predictTimer = state.predictTimer,
               lastVerdict = state.lastVerdict, scrollTap = state.scrollTap,
               canvases = state.highlightCanvases, items = state.highlightItems }
    end,
  }
end

function M._testNoteCardFrame(spans, windowFrame, geometry, size)
  return noteCardFrame(spans, windowFrame, geometry, size)
end

function M._testSaveNote(anchorId, path)
  local highlights = state.highlightCanvases[anchorId]
  local canvas = state.noteCanvases[anchorId]
      or (highlights and highlights[1] or nil)
  if not canvas then return false end
  return canvas:imageFromCanvas():saveToFile(path)
end

function M._testToggleHighlight(anchorId)
  if not state.highlightCanvases[anchorId] then return false end
  toggleAnchor(anchorId)
  return state.expanded[anchorId] == true
end

function M._testMarkerAppearance(config)
  return markerAppearanceFromConfig(config)
end

function M._testClear()
  clearDrawing()
  state.expanded = {}
  state.dialogGuard = false
end

function M._testApplyUnfocus(frontBundleID, dialogGuard)
  state.dialogGuard = dialogGuard == true
  return applyUnfocus(frontBundleID)
end

function M._testUx14SetDiagPath(path) K.FOCUS_CLEAR_PATH = path end
function M._testFlowFault(name, when, logPath)
  K.testFault = name and { name = name, when = when } or nil
  if logPath then K.FLOW_ERROR_LOG = logPath end
end
function M._testUx14()
  return {
    setFlow = function(flow)
      if flow.hold then K.holdRefresh() else releaseRefreshHold() end
      state.dialogGuard = flow.guard == true
    end,
  }
end

function M._testHammerspoonBundleID()
  return HAMMERSPOON_BUNDLE_ID
end

-- UX#7 第二病因几何测试口(纯内存: 测试自己 mock hs.json, 不碰 runtime 真文件)
function M._testGeometry(frame, stateData)
  return cellGeometry(frame, stateData.grid, stateData.padding_override,
    stateData.metrics, stateData.ax_calibration, stateData.session_id,
    stateData.last_good_vertical)
end

function M._testStoreCalibration(measurement, origin, sessionId)
  local result = storeSelectionCalibration(measurement, origin, sessionId)
  return result, state.lastCalibrationMiss
end

function M._testGeometryEvidence(origin)
  return geometryEvidence(origin)
end

function M._testCalibrationFromSelection(measurement, pending, metrics)
  return calibrationFromSelection(measurement, pending, metrics)
end

function M._testSelectionSpansFromCapture(measurement, pending, frame, stateData)
  return selectionSpansFromCapture(measurement, pending, frame, stateData)
end

function M._testRetryStartupFocus()
  return retryStartupFocus()
end

function M._testUx5HandleEvent(event)
  return selectionEventCallback(event)
end

function M._testUx5SetEvidenceProvider(provider)
  state.ux5EvidenceProvider = provider
end

function M._testUx15SetSelectedText(provider)
  state.ux15SelectedTextProvider = provider
end

function M._testUx5SetTrigger(callback)
  state.ux5TriggerAdd = callback
end

function M._testUx5State()
  return {
    dragging = state.dragGesture ~= nil,
    dragged = state.dragGesture and state.dragGesture.dragged == true or false,
    confirmArmed = state.selectionConfirm ~= nil,
    suppressedKey = state.suppressedConfirmKey,
    last = state.ux5Last,
    clip = state.lastDragRect and state.lastDragRect.clip and {
      count = state.lastDragRect.clip.count, after = state.lastDragRect.clip.after,
    } or nil,
  }
end

function M._testUx15()
  return {
    setSend = function(fn) state.ux15Send = fn end,
    setTracker = function(t) state.lastTracker = t end,
    setGeometry = function(g) state.renderGeometry = g end,
    setFlow = function(f) state.notePrompt = f.prompt; state.refreshHold = f.hold; state.dialogGuard = f.guard end,
    counts = function() return state.ux15Counts end,
    setDiagPath = function(p) K.UX15_DIAG_PATH = p end,
    setRingPath = function(p) K.UX5_RING_PATH = p end,
    ring = function() return state.ux5Ring end,
    send = K.ux15Send,
  }
end

function M._testUx12() return { snapshot = K.snapshotClipboard, restore = K.restoreClipboard } end

function M._testPromptFrameFor(selRect, screenFrame, size, gap)
  return promptFrameFor(selRect, screenFrame, size, gap)
end

function M._testDragEnvelope(a, b) return dragEnvelope(a, b) end

function M._testShowNotePrompt(quote, anchorRect, origin, done)
  return showNotePrompt(quote, anchorRect, origin, done)
end

function M._testHiddenByNotePrompt(rect) return hiddenByNotePrompt(rect) end

function M._testUx6State()
  return { last = state.ux6Last, prompt = state.notePrompt,
           lastDragRect = state.lastDragRect }
end

-- WP10 测试口: 测试必须把可写路径指进临时目录——controller 默认指向仓库里
-- 用户活 HS 正在读的 appearance.json/template.txt, 绝不能被测试写。
function M._testWp10SetPaths(paths)
  APPEARANCE_PATH = assert(paths.appearance)
  TEMPLATE_PATH = assert(paths.template)
end

function M._testWp10()
  return {
    panel = Panel,
    handlers = menuHandlers,
    openSettings = openSettings,
    closeSettings = closeSettings,
    setUx5 = setUx5Enabled,
    setMarker = setMarker,
    flushTemplate = flushTemplate,
    addHotkey = addHotkey,
    setLanguage = setLanguage,
    setLastDrag = function(drag) state.lastDragRect = drag end,
    T = T,
    state = function()
      return {
        settings = state.settings, pendingTemplate = state.pendingTemplate,
        menubar = state.menubar, selectionTap = state.selectionTap,
        expanded = state.expanded, notePrompt = state.notePrompt,
        dialogGuard = state.dialogGuard,
      }
    end,
  }
end

function M._testUx5Reset()
  stopSelectionTap()
  state.ux5EvidenceProvider = nil
  state.ux5TriggerAdd = nil
  state.ux15Send = nil
end

return M
