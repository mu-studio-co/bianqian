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
-- glass-ui(用户 12/09 批加高): 内容总高 550px; 580 = 550 + 标题栏 ~28 + 余量,
-- 五期(12/10)加「隐藏锤子」一行, headless 实量英文 +84(中文 +59) → 664;
-- 第六件加「版本/检查更新」一节; 用户 点单整窗宽松化 + 锤子开关自立一卡(7 张卡),
-- 实量英文内容底 825(结果行定高, 有无结果不跳) → 880。13" 屏放不下时按屏夹, 少量滚动。
-- 不论 hs.webview 的 frame 是窗框还是内容区都不用滚。小屏仍按屏幕夹, 届时可滚。
P.SETTINGS_SIZE = { w = 440, h = 880 }
-- 用户 12/10: 窗可拉大小(往小拉内容滚动); 最小一档防拉成邮票; 不记尺寸(零状态, 关窗回默认)
P.SETTINGS_MIN = { w = 360, h = 400 }

-- 拉到比最小还小 → 夹回最小(保左上角); 不小于最小 → nil(不动)
function P.clampSettingsFrame(f, min)
  min = min or P.SETTINGS_MIN
  if type(f) ~= "table" or not f.w or not f.h then return nil end
  if f.w >= min.w and f.h >= min.h then return nil end
  return { x = f.x, y = f.y, w = math.max(f.w, min.w), h = math.max(f.h, min.h) }
end

-- 检查更新(v1.1.0 第六件, 用户 定调: 纯主动, 零角标零自查零落盘)。
-- 版本号只住这里; 发版脚本守门: --tag vX.Y.Z 必须等于本常量, 否则中止。
P.VERSION = "1.1.6"
P.RELEASES_API = "https://api.github.com/repos/mu-studio-co/bianqian/releases/latest"
P.RELEASES_PAGE = "https://github.com/mu-studio-co/bianqian/releases"
P.GUIDE_URL = "https://github.com/mu-studio-co/bianqian"
P.UPDATE_TIMEOUT = 8

-- "v1.2.3" / "1.2" / "1.2.3-rc1" → {1,2,3}; 认不出 → nil(预发布后缀忽略)
function P.parseVersion(text)
  if type(text) ~= "string" then return nil end
  local core = text:match("^%s*[vV]?(%d+[%d%.]*)")
  if not core then return nil end
  local out = {}
  for n in core:gmatch("%d+") do out[#out + 1] = tonumber(n) end
  while #out < 3 do out[#out + 1] = 0 end
  return out
end

function P.compareVersions(a, b)
  local x, y = P.parseVersion(a), P.parseVersion(b)
  if not x or not y then return nil end
  for i = 1, math.max(#x, #y) do
    local m, n = x[i] or 0, y[i] or 0
    if m ~= n then return m < n and -1 or 1 end
  end
  return 0
end

-- 只放行 GitHub 自家页面; 别的一律回固定 Release 页
function P.safeReleaseUrl(url)
  if type(url) == "string" and url:match("^https://github%.com/[%w%-%._/]+$") then return url end
  return P.RELEASES_PAGE
end

-- hs.http 回包 → 结论(只取 tag_name / html_url 两个字段, 正文不留)
-- kind: latest | newer | not-found | rate-limited | network
function P.updateVerdict(status, body, decode, current)
  current = current or P.VERSION
  status = tonumber(status) or -1
  if status == 404 then return { kind = "not-found" } end
  if status == 403 or status == 429 then return { kind = "rate-limited" } end
  if status ~= 200 then return { kind = "network" } end
  local ok, data = pcall(decode, body or "")
  local tag = ok and type(data) == "table" and data.tag_name or nil
  local cmp = P.compareVersions(tag, current)
  if not cmp then return { kind = "network" } end
  if cmp > 0 then
    return { kind = "newer", tag = "v" .. table.concat(P.parseVersion(tag), "."), url = P.safeReleaseUrl(data.html_url) }
  end
  return { kind = "latest" }
end
-- 高亮预设色板(accent-palette, 评审 12/09 批: 撤旧留五, 供 用户 并列实测钦定):
-- 第一个 = DEFAULT_MARKER 焦糖(用户 11/27 奶油底定稿, 深浅都 0.28 保位保参);
-- 其余四色出自 glass-notes 交接稿 §2: 浅色 20% / 深色 28%(跟系统外观)。
-- alpha 只管 fill; outline 沿用自己的量程与默认。name 是 strings.lua 文案 key。
-- 旧色块撤下只撤入口: appearance.json 里任意 #RRGGBB 照读照画。
-- —— 2026-12-09
P.MARKER_PRESETS = {
  { id = "caramel", name = "color.caramel", hex = "#B85C1E", alpha = { light = 0.28, dark = 0.28 } },
  { id = "blue", name = "color.blue", hex = "#0A84FF", alpha = { light = 0.20, dark = 0.28 } },
  { id = "violet", name = "color.violet", hex = "#7C6CFF", alpha = { light = 0.20, dark = 0.28 } },
  { id = "coral", name = "color.coral", hex = "#FF7A59", alpha = { light = 0.20, dark = 0.28 } },
  { id = "teal", name = "color.teal", hex = "#14B8A6", alpha = { light = 0.20, dark = 0.28 } },
}

function P.findPreset(id)
  for _, p in ipairs(P.MARKER_PRESETS) do if p.id == id then return p end end
  return nil
end

-- 预设的 fill 透明度; style = "dark" 取深色, 其余一律浅色。
-- 预设名与颜色对不上(手改过 hex)就不认预设, 返回 nil 走默认。
function P.presetAlpha(id, hex, style)
  local p = P.findPreset(id)
  if not p or type(hex) ~= "string" or hex:upper() ~= p.hex then return nil end
  return style == "dark" and p.alpha.dark or p.alpha.light
end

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
  -- 用户 12/10 瘦身: 菜单只留唯一看不到的热键一行(灰字) + 完整说明链公开库 README
  add({ title = t("menu.hint"), disabled = true })
  add({ title = t("menu.guide"), action = "guide" })
  add({ title = t("menu.export_diag"), action = "exportDiag" })
  -- 五期(12/10): 藏锤后控制台唯一入口, 分隔线后垫底
  add({ separator = true })
  add({ title = t("menu.console"), action = "console" })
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

-- 五期·一签一icon: 缺省藏 HS 锤子(只有显式 false 才不藏)
function P.hideHsIcon(config)
  return not (type(config) == "table" and config.hide_hs_icon == false)
end

function P.withHideHsIcon(config, hide)
  local out = shallowCopy(config)
  out.hide_hs_icon = hide == true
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

-- 点预设色块: 记 preset+color; fill 清掉手调 alpha, 回到预设自己的深浅透明度;
-- outline 保留手调值(预设 alpha 不管描边)。未知 id 返回 nil(调用方不写盘)。
function P.withPreset(config, id)
  local p = P.findPreset(id)
  if not p then return nil end
  local out = P.withMarker(config, p.hex, 0.5)
  local old = type(config) == "table" and (type(config.marker) == "table" and config.marker or config) or {}
  local marker = out.marker
  marker.preset = p.id
  if marker.mode == "outline" then
    marker.alpha = old.alpha ~= nil and P.clampAlpha(old.alpha, "outline") or nil
  else
    marker.alpha = nil
  end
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
    view:windowStyle({ "titled", "closable", "resizable" })
    -- v1.1.1: 全屏 iTerm 时从菜单栏开设置, 窗在当前 Space 弹(不拽桌面)
    if view.behavior then view:behavior(P.behaviorMask(P.SETTINGS_BEHAVIOR)) end
    view:shadow(true)
    view:windowTitle(ctx.title or "Bianqian Settings")
    view:allowTextEntry(true)
    view:deleteOnClose(true)
    view:windowCallback(function(action, _, frame)
      if action == "closing" then
        view = nil -- 窗口自己在拆, 不再 delete
        handle.close()
      elseif action == "frameChange" and view then
        local fixed = P.clampSettingsFrame(frame)
        if fixed then pcall(function() view:frame(fixed) end) end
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

-- v1.1.2: hs.webview:behavior() 只收 number, 传 table 在真 HS 上抛错(设置窗打不开)。
-- 位值取 HS 自带表, 缺了用 NSWindowCollectionBehavior 常量兜底。
P.SETTINGS_BEHAVIOR = { "canJoinAllSpaces", "fullScreenAuxiliary" }
P.BEHAVIOR_BITS = { canJoinAllSpaces = 1, stationary = 16, fullScreenAuxiliary = 256 }
function P.behaviorMask(labels)
  local src = (hs and hs.canvas and type(hs.canvas.windowBehaviors) == "table" and hs.canvas.windowBehaviors) or {}
  local mask = 0
  for _, label in ipairs(labels) do
    mask = mask | (math.tointeger(src[label]) or P.BEHAVIOR_BITS[label] or 0)
  end
  return mask
end

return P
