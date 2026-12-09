-- 便签回帖 · WP10 菜单栏小面板 (2026-12-01 用户点单 / 评审立项 / 施工)
--
-- 本文件只放「不碰 controller 内部状态」的部分:
--   · 纯函数: 菜单模型构建 / 引文截断 / 配置变换(ux5、marker) / 模版预检
--   · 小 IO: appearance.json 原子写(坏文件先备份成 .bad) / template.txt 读写
--   · 外壳: 菜单栏图标(hs.canvas 现画, template 模式) / 设置小窗(webview)
-- 动作(发射/清空/展开/划拉热切换)全由 controller 以 handlers 注入, 本文件不复制链路。
-- 只在独立解释器测(tests/run_lua.sh), 绝不进活 Hammerspoon。
-- —— 2026-12-01

local P = {}

P.QUOTE_LIMIT = 40
P.ALPHA_MIN, P.ALPHA_MAX = 0.1, 0.6 -- fill(默认): 透字可读
-- outline 只描边, 默认 0.92; 同一根滑杆按模式换量程, 改色不会把描边压淡。
P.ALPHA_RANGE = { fill = { 0.1, 0.6 }, outline = { 0.3, 1.0 } }
P.TEMPLATE_DEBOUNCE = 0.6
P.SETTINGS_SIZE = { w = 440, h = 520 }
-- 高亮预设色板: 第一个 = DEFAULT_MARKER 焦糖, 其余按奶油纸面上的可读性挑。
-- name 是 strings.lua 里的文案 key, 页面按当前语言翻译。
P.MARKER_PRESETS = {
  { name = "color.caramel", hex = "#B85C1E" },
  { name = "color.honey", hex = "#D9A22E" },
  { name = "color.mint", hex = "#3E9E7A" },
  { name = "color.mist", hex = "#4A7FB5" },
  { name = "color.rose", hex = "#C76B8A" },
  { name = "color.graphite", hex = "#6B6B6B" },
}

-- 文案翻译函数由 controller 注入(input.t / handlers.t); 缺席时显示 key, 绝不崩。
local function keyOnly(key) return key end

-- WP3 跟踪状态 → 清单里能不能点。nil/legacy/visible/partial 可画 = 可展开。
local STATUS_SUFFIX = {
  hidden = "status.hidden",
  stale = "status.stale",
  dead = "status.dead",
  inactive = "status.unavailable",
  alternate = "status.unavailable",
}

local function shallowCopy(t)
  local out = {}
  if type(t) == "table" then for k, v in pairs(t) do out[k] = v end end
  return out
end

-- 按 UTF-8 字符截断(绝不切半个汉字), 换行/连续空白压成一个空格。
function P.truncate(text, limit)
  limit = limit or P.QUOTE_LIMIT
  text = tostring(text or ""):gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
  local count, cut = 0, nil
  for pos in text:gmatch("()[\0-\127\194-\244][\128-\191]*") do
    count = count + 1
    if count == limit + 1 then cut = pos; break end
  end
  if not cut then return text end
  return text:sub(1, cut - 1) .. "…"
end

-- tracking 缺席(tracker 尚未判)时退看落锚重定位结论(UX#7), 与 controller 渲染同口径。
function P.anchorAvailability(tracking, relocation, t)
  t = t or keyOnly
  local status = type(tracking) == "table" and tracking.status or nil
  if status == nil and type(relocation) == "table"
      and (relocation.status == "stale" or relocation.status == "hidden"
           or relocation.status == "dead") then
    status = relocation.status
  end
  if status == nil or status == "legacy" or status == "visible" or status == "partial" then
    return true, ""
  end
  return false, t(STATUS_SUFFIX[status] or "status.unavailable")
end

-- 菜单模型(纯数据, 可测)。input:
--   anchors      当前会话的锚列表(nil = 没有会话状态)
--   tracking     WP3 tracker.anchors(可 nil)
--   ux5          划拉建签是否开着
--   itermFocused iTerm 是否在前台(发射/清空只在前台可用)
-- 每项: { title, disabled, checked, action, arg, menu } / { separator = true }
function P.buildMenuModel(input)
  input = input or {}
  local t = input.t or keyOnly
  local anchors = input.anchors
  local hasSession = type(anchors) == "table"
  anchors = hasSession and anchors or {}
  local n = #anchors
  local model = {}
  local function add(item) table.insert(model, item) end

  local onOff = t(input.ux5 and "menu.on" or "menu.off")
  local status
  if hasSession then
    status = t("menu.status", n, onOff)
  else
    status = t("menu.status_no_session", onOff)
  end
  add({ title = status, disabled = true })
  add({ separator = true })

  local list = {}
  for i, anchor in ipairs(anchors) do
    local ok, suffix = P.anchorAvailability(
      input.tracking and input.tracking[anchor.id], anchor.capture_relocation, t)
    table.insert(list, {
      title = string.format("%d. %s%s", i, P.truncate(anchor.quote), suffix),
      disabled = not ok,
      action = ok and "expand" or nil,
      arg = anchor.id,
    })
  end
  if n == 0 then list = { { title = t("menu.no_notes"), disabled = true } } end
  add({ title = t("menu.notes"), menu = list })

  local canAct = n > 0 and input.itermFocused == true
  add({ title = t("menu.send"), disabled = not canAct, action = "send" })
  add({ title = t("menu.clear"), disabled = not canAct, action = "clear" })
  if n > 0 and input.itermFocused ~= true then
    add({ title = t("menu.focus_iterm"), disabled = true })
  end
  add({ separator = true })
  add({ title = t("menu.drag_toggle"), checked = input.ux5 == true, action = "toggleUx5" })
  add({ title = t("menu.settings"), action = "settings" })
  add({ separator = true })
  add({ title = t("menu.reload"), action = "reload" })
  add({ title = t("menu.readme"), action = "readme" })
  add({ title = t("menu.export_diag"), action = "exportDiag" })
  return model
end

-- 模型 → hs.menubar 菜单表; handlers[action](arg)。未知 action 安全跳过。
function P.toHsMenu(model, handlers)
  local out = {}
  for _, item in ipairs(model) do
    if item.separator then
      table.insert(out, { title = "-" })
    else
      local entry = { title = item.title, disabled = item.disabled == true,
                      checked = item.checked == true }
      if item.menu then entry.menu = P.toHsMenu(item.menu, handlers) end
      local handler = item.action and handlers and handlers[item.action]
      if handler and not item.disabled then
        local arg = item.arg
        entry.fn = function() handler(arg) end
      end
      table.insert(out, entry)
    end
  end
  return out
end

-- —— 配置变换(纯) ——————————————————————————————————————

function P.withUx5(config, enabled)
  local out = shallowCopy(config)
  local ux5 = shallowCopy(type(out.ux5) == "table" and out.ux5 or nil)
  ux5.enabled = enabled == true
  out.ux5 = ux5
  return out
end

function P.alphaRange(mode)
  return P.ALPHA_RANGE[mode] or P.ALPHA_RANGE.fill
end

function P.clampAlpha(alpha, mode)
  alpha = tonumber(alpha)
  if not alpha or alpha ~= alpha then return nil end
  local range = P.alphaRange(mode)
  return math.max(range[1], math.min(alpha, range[2]))
end

-- 只认 #RRGGBB; 坏值返回 nil(调用方不写盘)。旧版平铺写法(颜色键直接在顶层)
-- 迁进 marker 表, 保证 markerAppearanceFromConfig 读到的 mode/stroke 不变。
function P.withMarker(config, hex, alpha)
  if type(hex) ~= "string" or not hex:match("^#%x%x%x%x%x%x$") then return nil end
  if not P.clampAlpha(alpha) then return nil end
  local out = shallowCopy(config)
  local marker
  if type(out.marker) == "table" then
    marker = shallowCopy(out.marker)
  else
    marker = {}
    for _, key in ipairs({ "mode", "stroke_width", "color", "alpha" }) do
      marker[key] = out[key]
      out[key] = nil
    end
  end
  marker.color = hex:upper()
  marker.alpha = P.clampAlpha(alpha, marker.mode == "outline" and "outline" or "fill")
  out.marker = marker
  return out
end

-- 回灌模版预检(只做提示, 真正的兜底在 bridge: 坏模版回退默认)。
-- 与 python str.format 对齐的子集: {{ }} 转义; 字段名只认 i/quote/note。
function P.checkTemplate(text)
  text = tostring(text or "")
  if text:match("^%s*$") then return true, "default" end
  local s = text:gsub("{{", ""):gsub("}}", "")
  local badField = false
  local rest = s:gsub("{([^{}]*)}", function(field)
    local name = field:match("^([%w_]*)")
    if name ~= "i" and name ~= "quote" and name ~= "note" then badField = true end
    return ""
  end)
  if badField then return false, "unknown-field" end
  if rest:find("[{}]") then return false, "unbalanced" end
  return true, "custom"
end

-- —— 小 IO ——————————————————————————————————————————

local function fileExists(path)
  local f = io.open(path, "r")
  if f then f:close(); return true end
  return false
end

local function readAll(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("a")
  f:close()
  return text
end

local function atomicWrite(path, text)
  local tmp = path .. ".tmp"
  local f, err = io.open(tmp, "wb")
  if not f then return false, err end
  local ok, werr = f:write(text)
  f:close()
  if not ok then os.remove(tmp); return false, werr end
  local renamed, rerr = os.rename(tmp, path)
  if not renamed then os.remove(tmp); return false, rerr end
  return true
end
P._atomicWrite = atomicWrite

-- deps: { readJson = fn(path) -> table|nil, encode = fn(table) -> string|nil }
-- 返回 config, status: "ok" / "missing" / "corrupt"
function P.readConfig(path, deps)
  if not fileExists(path) then return {}, "missing" end
  local config = deps.readJson(path)
  if type(config) ~= "table" then return {}, "corrupt" end
  return config, "ok"
end

-- 读-变换-原子写。坏文件先整份另存 .bad(已有就加时间戳), 原文一个字不丢。
function P.updateConfig(path, transform, deps)
  local config, status = P.readConfig(path, deps)
  local backup = nil
  if status == "corrupt" then
    backup = path .. ".bad"
    if fileExists(backup) then backup = backup .. "." .. tostring(os.time()) end
    local raw = readAll(path) or ""
    local ok, err = atomicWrite(backup, raw)
    if not ok then return false, "backup-failed: " .. tostring(err) end
  end
  local updated = transform(config)
  if type(updated) ~= "table" then return false, "invalid-value" end
  local text = deps.encode(updated)
  if type(text) ~= "string" then return false, "encode-failed" end
  local ok, err = atomicWrite(path, text)
  if not ok then return false, tostring(err) end
  return true, backup
end

function P.readTemplate(path)
  local text = readAll(path)
  if not text then return "" end
  return (text:gsub("\n+$", ""))
end

-- 空白 = 删文件 = 回默认格式; 否则原子写(带结尾换行)。
function P.writeTemplate(path, text)
  text = tostring(text or "")
  if text:match("^%s*$") then
    if fileExists(path) then
      local ok, err = os.remove(path)
      if not ok then return false, err end
    end
    return true
  end
  return atomicWrite(path, (text:gsub("\n+$", "")) .. "\n")
end

-- —— 菜单栏图标 ——————————————————————————————————————
-- 折角便签, 18pt 线稿, template 模式交给系统按深浅菜单栏自动着色。
P.ICON_SEGMENTS = {
  { { x = 3, y = 2.5 }, { x = 15, y = 2.5 }, { x = 15, y = 11.5 },
    { x = 10.5, y = 16 }, { x = 3, y = 16 }, closed = true },
  { { x = 15, y = 11.5 }, { x = 10.5, y = 11.5 }, { x = 10.5, y = 16 } },
  { { x = 5.75, y = 6.5 }, { x = 12.25, y = 6.5 } },
  { { x = 5.75, y = 9.5 }, { x = 10, y = 9.5 } },
}

function P.makeIcon()
  if not hs.canvas or not hs.canvas.new then return nil end
  local ok, image = pcall(function()
    local c = hs.canvas.new({ x = 0, y = 0, w = 18, h = 18 })
    for _, seg in ipairs(P.ICON_SEGMENTS) do
      local coords = {}
      for _, pt in ipairs(seg) do table.insert(coords, { x = pt.x, y = pt.y }) end
      c:appendElements({
        type = "segments", coordinates = coords, closed = seg.closed == true,
        action = "stroke", strokeColor = { white = 0, alpha = 1 },
        strokeWidth = 1.4, strokeJoinStyle = "round", strokeCapStyle = "round",
        antialias = true,
      })
    end
    local img = c:imageFromCanvas()
    c:delete()
    return img
  end)
  return ok and image or nil
end

-- handlers.menuInput() -> buildMenuModel 的 input; 其余 handlers 按 action 名
function P.createMenubar(handlers)
  if not hs.menubar or not hs.menubar.new then return nil end
  local bar = hs.menubar.new()
  if not bar then return nil end
  local t = handlers.t or keyOnly
  local icon = P.makeIcon()
  if icon then bar:setIcon(icon, true) else bar:setTitle(t("menu.icon_fallback")) end
  bar:setTooltip(t("menu.tooltip"))
  bar:setMenu(function()
    local ok, menu = pcall(function()
      local input = handlers.menuInput()
      input.t = input.t or t
      return P.toHsMenu(P.buildMenuModel(input), handlers)
    end)
    if ok then return menu end
    return { { title = t("menu.build_failed", tostring(menu)), disabled = true },
             { title = t("menu.reload"), fn = function() if handlers.reload then handlers.reload() end end } }
  end)
  return bar
end

-- —— 设置小窗 ——————————————————————————————————————
-- 页面模版 settings_panel.html 里的 /*__BOOT__*/ 换成初始数据 + IME 按键判定。

function P.settingsHtml(template, boot, keysJs)
  local payload = (hs.json.encode(boot) or "{}"):gsub("<", "\\u003c")
  local script = "var BOOT = " .. payload .. ";\n" .. (keysJs or "")
  local html = template:gsub("/%*__BOOT__%*/", function() return script end)
  return html
end

-- ctx: {
--   htmlTemplate, keysJs, boot,         页面与初始值
--   frame,                              窗口位置
--   onMessage(body),                    ux5/marker/template 消息
--   onClose(),                          关窗(含红叉/Esc)后的收尾, 只调一次
-- }
-- 返回 handle { close(), view } 或 nil, reason
function P.openSettings(ctx)
  if not hs.webview or not hs.webview.new or not hs.webview.usercontent then
    return nil, "no-webview"
  end
  if not ctx.htmlTemplate or not ctx.keysJs then return nil, "page-missing" end
  local handle = { closed = false }
  local view
  function handle.close()
    if handle.closed then return end
    handle.closed = true
    if view then
      local v = view
      view = nil
      pcall(function() v:windowCallback(nil) end)
      pcall(function() v:delete() end)
    end
    ctx.onClose()
  end
  local ok, err = pcall(function()
    local content = hs.webview.usercontent.new("bianqianSettings")
    content:setCallback(function(message)
      local body = type(message) == "table" and message.body or nil
      if type(body) ~= "table" or handle.closed then return end
      if body.action == "close" then handle.close() else ctx.onMessage(body) end
    end)
    local f = ctx.frame
    view = hs.webview.new({ x = f.x, y = f.y, w = f.w, h = f.h },
      { developerExtrasEnabled = false }, content)
    if not view then error("webview-new-nil") end
    view:windowStyle({ "titled", "closable" })
    view:shadow(true)
    view:windowTitle(ctx.title or "Annotate Settings")
    view:allowTextEntry(true)
    view:deleteOnClose(true)
    view:windowCallback(function(action)
      if action == "closing" then
        view = nil -- 窗口自己在拆, 不再 delete
        handle.close()
      end
    end)
    view:html(P.settingsHtml(ctx.htmlTemplate, ctx.boot, ctx.keysJs))
    view:show()
    -- IME 红线(UX#6 同款): floating, 绝不 bringToFront(true)/aboveEverything。
    view:bringToFront(false)
    local levels = hs.drawing and hs.drawing.windowLevels
    view:level((levels and levels.floating) or 3)
    local win = view:hswindow()
    if win then win:focus() end
  end)
  if not ok then
    if view then pcall(function() view:delete() end); view = nil end
    handle.closed = true
    return nil, "webview-error: " .. tostring(err)
  end
  handle.view = view
  -- 语言切换: 同一个窗原地重渲染(位置/焦点不动), 标题跟着换
  function handle.rerender(boot, title)
    if handle.closed or not handle.view then return false end
    ctx.boot = boot
    pcall(function()
      if title then handle.view:windowTitle(title) end
      handle.view:html(P.settingsHtml(ctx.htmlTemplate, boot, ctx.keysJs))
    end)
    return true
  end
  return handle
end

-- 屏幕居中, 小屏不超框。
function P.settingsFrame(screenFrame, size)
  size = size or P.SETTINGS_SIZE
  if type(screenFrame) ~= "table" or not screenFrame.w or screenFrame.w <= 0 then
    return { x = 200, y = 120, w = size.w, h = size.h }
  end
  local w = math.min(size.w, screenFrame.w)
  local h = math.min(size.h, screenFrame.h)
  return { x = screenFrame.x + (screenFrame.w - w) / 2,
           y = screenFrame.y + (screenFrame.h - h) / 3, w = w, h = h }
end

return P
