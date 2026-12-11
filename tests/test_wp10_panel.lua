-- WP10 菜单栏小面板 · 纯函数与小 IO 契约(menubar_panel.lua)。
-- 只在独立解释器跑(tests/run_lua.sh), 绝不进活 Hammerspoon。
-- —— 2026-12-01

hs = {
  json = { encode = function(t)
    -- 够测试用的极简编码: 只需验证 settingsHtml 的转义与替换
    return '{"template":"' .. tostring(t.template or ""):gsub('"', '\\"') .. '"}'
  end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local P = dofile(root .. "/menubar_panel.lua")
local S = dofile(root .. "/strings.lua")
-- 面板的文案由 controller 注入翻译函数; 这里用中文包跑原有断言, 英文另测
local function tzh(key, ...) return S.text("zh", key, ...) end
local function ten(key, ...) return S.text("en", key, ...) end
local function build(input) input.t = input.t or tzh; return P.buildMenuModel(input) end

-- —— 截断: 按字符, 不切半个汉字, 空白压平 ——
assert(P.truncate("短引文") == "短引文")
local long = string.rep("字", 45)
local cut = P.truncate(long, 40)
assert(cut == string.rep("字", 40) .. "…", cut)
assert(P.truncate("a\n\n  b\tc ") == "a b c")
assert(P.truncate(string.rep("ab", 30), 40) == string.rep("ab", 20) .. "…")
assert(P.truncate(nil) == "")
-- 恰好 40 字不加省略号
assert(P.truncate(string.rep("字", 40), 40) == string.rep("字", 40))

-- —— 跟踪状态 → 可点性 ——
for _, s in ipairs({ "visible", "partial", "legacy" }) do
  assert(P.anchorAvailability({ status = s }) == true, s)
end
assert(P.anchorAvailability(nil) == true)
local ok, suffix = P.anchorAvailability({ status = "hidden" }, nil, tzh)
assert(ok == false and suffix == "（已滚出）")
assert(select(2, P.anchorAvailability({ status = "dead" }, nil, tzh)) == "（失效）")
assert(select(2, P.anchorAvailability({ status = "stale" }, nil, tzh)) == "（已失配）")
assert(select(2, P.anchorAvailability({ status = "weird-new" }, nil, tzh)) == "（暂不可见）")
-- UX#7: tracker 未判时看落锚重定位结论; tracker 判了以 tracker 为准
assert(P.anchorAvailability(nil, { status = "stale" }) == false)
assert(P.anchorAvailability(nil, { status = "moved" }) == true)
assert(P.anchorAvailability({ status = "visible" }, { status = "hidden" }) == true)

-- —— 菜单模型矩阵 ——
local function find(model, prefix)
  for _, item in ipairs(model) do
    if item.title and item.title:sub(1, #prefix) == prefix then return item end
  end
end

-- 无会话状态
local m = build({ anchors = nil, ux5 = false, itermFocused = true })
assert(m[1].disabled and m[1].title:find("未连上", 1, true))
assert(find(m, "批注清单").menu[1].disabled)
assert(find(m, "发射回灌").disabled and find(m, "清空便签").disabled)
assert(find(m, "划拉建签").checked == false)

-- 空账本
m = build({ anchors = {}, ux5 = true, itermFocused = true })
assert(m[1].title == "便签 0 条 · 划拉建签开", m[1].title)
assert(find(m, "批注清单").menu[1].title == "（还没有批注）")
assert(find(m, "发射回灌").disabled, "空账本不许发射")
assert(find(m, "划拉建签").checked == true)

-- 三条锚: 一可见、一滚出、一失效
local anchors = {
  { id = "a1", quote = "第一条" },
  { id = "a2", quote = string.rep("长", 50) },
  { id = "a3", quote = "第三条" },
}
local tracking = { a1 = { status = "visible" }, a2 = { status = "hidden" }, a3 = { status = "dead" } }
m = build({ anchors = anchors, tracking = tracking, ux5 = false, itermFocused = true })
assert(m[1].title == "便签 3 条 · 划拉建签关")
local list = find(m, "批注清单").menu
assert(#list == 3)
assert(list[1].title == "1. 第一条" and not list[1].disabled and list[1].action == "expand" and list[1].arg == "a1")
assert(list[2].disabled and list[2].action == nil and list[2].title:find("（已滚出）", 1, true))
assert(list[2].title:find("…", 1, true), "长引文截断")
assert(list[3].disabled and list[3].title:sub(-#"（失效）") == "（失效）")
assert(not find(m, "发射回灌").disabled and not find(m, "清空便签").disabled)
assert(find(m, "先切回") == nil)

-- iTerm 不在前台: 发射/清空置灰 + 提示行; 清单仍可点
m = build({ anchors = anchors, tracking = tracking, ux5 = false, itermFocused = false })
assert(find(m, "发射回灌").disabled and find(m, "清空便签").disabled)
assert(find(m, "先切回").disabled)
assert(not find(m, "批注清单").menu[1].disabled)

-- 英文(默认语言)同一模型
m = build({ anchors = anchors, tracking = tracking, ux5 = true, itermFocused = false, t = ten })
assert(m[1].title == "3 notes · Drag to Annotate On", m[1].title)
assert(find(m, "Notes").menu[2].title:find("(scrolled away)", 1, true))
assert(find(m, "Send Notes").disabled and find(m, "Switch to iTerm"))
-- 不给翻译函数: 显示 key, 不崩
m = P.buildMenuModel({ anchors = {}, ux5 = false, itermFocused = true })
assert(m[1].title == "menu.status")

-- 模型 → hs 菜单: 回调带 arg; 禁用项没有 fn; 分隔线是 "-"
local calls = {}
local handlers = {
  expand = function(id) table.insert(calls, "expand:" .. id) end,
  send = function() table.insert(calls, "send") end,
  settings = function() table.insert(calls, "settings") end,
}
m = build({ anchors = anchors, tracking = tracking, ux5 = false, itermFocused = true })
local menu = P.toHsMenu(m, handlers)
assert(menu[2].title == "-")
local listMenu
for _, e in ipairs(menu) do if e.title == "批注清单" then listMenu = e.menu end end
listMenu[1].fn()
assert(listMenu[2].fn == nil and listMenu[2].disabled)
for _, e in ipairs(menu) do
  if e.title:find("发射回灌", 1, true) then e.fn() end
  if e.title == "设置…" then e.fn() end
  if e.title == "重载配置" then assert(e.fn == nil, "没给 handler 的项不挂 fn") end
end
assert(table.concat(calls, ",") == "expand:a1,send,settings", table.concat(calls, ","))

-- —— 配置变换 ——
local cfg = { ux5 = { enabled = false, extra = 1 }, marker = { mode = "outline" }, other = "keep" }
local out = P.withUx5(cfg, true)
assert(out.ux5.enabled == true and out.ux5.extra == 1 and out.other == "keep" and out.marker.mode == "outline")
assert(cfg.ux5.enabled == false, "不改原表")
assert(P.withUx5({}, false).ux5.enabled == false)
assert(P.withUx5({ ux5 = "garbage" }, true).ux5.enabled == true)

out = P.withMarker(cfg, "#3e9e7a", 0.4)
assert(out.marker.color == "#3E9E7A" and out.marker.alpha == 0.4 and out.marker.mode == "outline")
assert(out.other == "keep" and out.ux5.enabled == false)
assert(P.withMarker(cfg, "red", 0.4) == nil)
assert(P.withMarker(cfg, "#12345", 0.4) == nil)
assert(P.withMarker(cfg, "#123456", "nope") == nil)
assert(P.withMarker(cfg, "#123456", 0 / 0) == nil, "NaN 不落盘")
-- cfg 是 outline: 量程 0.3–1.0(默认描边 0.92 不被压淡)
assert(P.withMarker(cfg, "#123456", 0.92).marker.alpha == 0.92)
assert(P.withMarker(cfg, "#123456", 5).marker.alpha == 1.0)
assert(P.withMarker(cfg, "#123456", -1).marker.alpha == 0.3)
-- fill(含没写 mode 的默认): 量程 0.1–0.6
assert(P.withMarker({}, "#123456", 5).marker.alpha == P.ALPHA_MAX)
assert(P.withMarker({}, "#123456", -1).marker.alpha == P.ALPHA_MIN)
assert(P.alphaRange("outline")[2] == 1.0 and P.alphaRange(nil)[2] == 0.6)
-- 旧平铺写法迁入 marker 表, mode/stroke 不丢
out = P.withMarker({ mode = "outline", stroke_width = 3, color = "#000000", ux5 = { enabled = true } }, "#B85C1E", 0.3)
assert(out.marker.mode == "outline" and out.marker.stroke_width == 3 and out.marker.color == "#B85C1E")
assert(out.marker.alpha == 0.3, "迁移后按 outline 量程钳")
assert(out.mode == nil and out.color == nil and out.ux5.enabled == true)

-- —— 模版预检(与 python str.format 子集对齐) ——
assert(select(2, P.checkTemplate("")) == "default")
assert(select(2, P.checkTemplate("  ")) == "default")
assert(P.checkTemplate('{i}. "{quote}" - {note}') == true)
assert(P.checkTemplate("{quote!r} {note:>10}") == true)
assert(P.checkTemplate("{{literal}} {note}") == true)
assert(select(2, P.checkTemplate("{who}")) == "unknown-field")
assert(select(2, P.checkTemplate("{}")) == "unknown-field", "python 位置参数这里不给")
assert(select(2, P.checkTemplate("{note")) == "unbalanced")
assert(select(2, P.checkTemplate("note}")) == "unbalanced")

-- —— 小 IO: 临时目录里跑, 绝不碰仓库里的活配置 ——
local tmp = os.tmpname()
os.remove(tmp)
assert(os.execute("mkdir -p '" .. tmp .. "'"))
local path = tmp .. "/appearance.json"
local function slurp(p) local f = io.open(p, "rb"); if not f then return nil end local t = f:read("a"); f:close(); return t end
local function spit(p, t) local f = assert(io.open(p, "wb")); f:write(t); f:close() end
-- 测试用"JSON": Lua 字面量序列化/反序列化, 只为验证读-改-写语义
local function ser(v)
  if type(v) == "table" then
    local parts = {}
    for k, x in pairs(v) do table.insert(parts, "[" .. string.format("%q", k) .. "]=" .. ser(x)) end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
  elseif type(v) == "string" then return string.format("%q", v)
  else return tostring(v) end
end
local deps = {
  encode = function(t) return "return " .. ser(t) end,
  readJson = function(p)
    local text = slurp(p); if not text then return nil end
    local fn = load(text); if not fn then return nil end
    local okv, v = pcall(fn); return okv and type(v) == "table" and v or nil
  end,
}

local c, st = P.readConfig(path, deps)
assert(st == "missing" and next(c) == nil)
assert(P.updateConfig(path, function(x) return P.withUx5(x, true) end, deps))
c, st = P.readConfig(path, deps)
assert(st == "ok" and c.ux5.enabled == true)
assert(slurp(path .. ".tmp") == nil, "tmp 已改名, 不残留")
-- 保留未知键
spit(path, deps.encode({ ux5 = { enabled = true }, future = { x = 1 } }))
assert(P.updateConfig(path, function(x) return P.withMarker(x, "#4A7FB5", 0.2) end, deps))
c = P.readConfig(path, deps)
assert(c.future.x == 1 and c.ux5.enabled == true and c.marker.color == "#4A7FB5")
-- 坏文件: 原文整份备份成 .bad, 再写新值
spit(path, "{ this is not json")
local okw, backup = P.updateConfig(path, function(x) return P.withUx5(x, false) end, deps)
assert(okw and backup == path .. ".bad")
assert(slurp(path .. ".bad") == "{ this is not json", "原文一个字不丢")
c, st = P.readConfig(path, deps)
assert(st == "ok" and c.ux5.enabled == false)
-- 第二次坏: 不覆盖旧 .bad, 换带时间戳的名字
spit(path, "garbage-2")
okw, backup = P.updateConfig(path, function(x) return x end, deps)
assert(okw and backup ~= path .. ".bad" and backup:find(path .. ".bad.", 1, true) == 1)
assert(slurp(path .. ".bad") == "{ this is not json" and slurp(backup) == "garbage-2")
-- 变换返回 nil → 不写盘
local before = slurp(path)
okw, backup = P.updateConfig(path, function() return nil end, deps)
assert(okw == false and backup == "invalid-value" and slurp(path) == before)

-- template.txt: 写/读/清空=删文件
local tpl = tmp .. "/template.txt"
assert(P.readTemplate(tpl) == "")
assert(P.writeTemplate(tpl, "- {quote}: {note}\n\n"))
assert(slurp(tpl) == "- {quote}: {note}\n")
assert(P.readTemplate(tpl) == "- {quote}: {note}")
assert(P.writeTemplate(tpl, "   "))
assert(slurp(tpl) == nil, "空模版 = 删文件 = 回默认")
assert(P.writeTemplate(tpl, ""), "文件不存在时清空也算成功")

-- —— 设置窗位置 + 页面拼装 ——
local f = P.settingsFrame({ x = 0, y = 25, w = 1440, h = 1000 })
assert(f.w == 440 and f.h == 880 and f.x == 500 and f.y == 25 + (1000 - 880) / 3, "整窗宽松化 880: 内容不滚")
f = P.settingsFrame({ x = 0, y = 25, w = 1440, h = 875 })
assert(f.h == 875 and f.y == 25, "13 寸屏放不下: 按屏夹")
f = P.settingsFrame({ x = 0, y = 0, w = 300, h = 400 })
assert(f.w == 300 and f.h == 400)
f = P.settingsFrame(nil)
assert(f.w == 440)

local page = slurp(root .. "/settings_panel.html")
assert(page and page:find("/*__BOOT__*/", 1, true), "设置页必须带 BOOT 占位")
local html = P.settingsHtml(page, { template = "</script><b>" }, "function noteKeyAction(){}")
assert(not html:find("/*__BOOT__*/", 1, true))
assert(html:find("function noteKeyAction", 1, true), "IME 判定内联")
assert(not html:find("</script><b>", 1, true), "模版内容不能闭合 script")
assert(html:find("var BOOT = ", 1, true))
-- keysJs 里带 % 也不能被 gsub 当替换模式吃掉
html = P.settingsHtml(page, {}, "var x = '%1 %%';")
assert(html:find("var x = '%1 %%';", 1, true))

-- 用户 12/10: 设置窗可拉大小的最小一档
assert(P.clampSettingsFrame({ x = 1, y = 2, w = 440, h = 880 }) == nil)
assert(P.clampSettingsFrame({ x = 1, y = 2, w = 360, h = 400 }) == nil, "正好最小不动")
local cf = P.clampSettingsFrame({ x = 1, y = 2, w = 100, h = 900 })
assert(cf.x == 1 and cf.y == 2 and cf.w == 360 and cf.h == 900, "只夹窄的那一维")
cf = P.clampSettingsFrame({ x = 1, y = 2, w = 500, h = 50 })
assert(cf.w == 500 and cf.h == 400)
assert(P.clampSettingsFrame(nil) == nil and P.clampSettingsFrame({}) == nil)

-- 检查更新(v1.1.0 第六件): 版本解析/比较、地址白名单、回包结论
assert(P.VERSION == "1.1.6")
assert(table.concat(P.parseVersion("v1.2.3"), ".") == "1.2.3" and table.concat(P.parseVersion("1.2"), ".") == "1.2.0")
assert(table.concat(P.parseVersion("V2.0.0-rc1"), ".") == "2.0.0", "预发布后缀忽略")
assert(P.parseVersion("latest") == nil and P.parseVersion(nil) == nil and P.parseVersion("") == nil)
assert(P.parseVersion("build 7") == nil and P.parseVersion("release-1.2.0") == nil, "版本号必须打头, 不在字里乱捞数字")
assert(P.compareVersions("v1.10.0", "1.9.0") == 1, "按数字比, 不按字典序")
assert(P.compareVersions("1.1.0", "v1.1") == 0 and P.compareVersions("1.0.9", "1.1.0") == -1)
assert(P.compareVersions("1.1.0.1", "1.1.0") == 1 and P.compareVersions("x", "1.0") == nil)
assert(P.safeReleaseUrl("https://github.com/mu-studio-co/bianqian/releases/tag/v1.2.0")
  == "https://github.com/mu-studio-co/bianqian/releases/tag/v1.2.0")
for _, bad in ipairs({ "http://github.com/a", "https://github.com.evil.io/a", "https://evil.io/github.com/",
                       "javascript:alert(1)", "https://github.com/a?x=1", 42 }) do
  assert(P.safeReleaseUrl(bad) == P.RELEASES_PAGE, tostring(bad))
end
local dec = function(t) local fn = load("return " .. t); return fn and fn() end
local v = P.updateVerdict(200, '{ tag_name = "v1.2.0", html_url = "https://github.com/r/t" }', dec, "1.1.0")
assert(v.kind == "newer" and v.tag == "v1.2.0" and v.url == "https://github.com/r/t")
v = P.updateVerdict(200, '{ tag_name = "1.2", html_url = "https://evil.io" }', dec, "1.1.0")
assert(v.kind == "newer" and v.tag == "v1.2.0" and v.url == P.RELEASES_PAGE, "tag 规整 + 地址兜回")
assert(P.updateVerdict(200, '{ tag_name = "v1.1.0" }', dec, "1.1.0").kind == "latest")
assert(P.updateVerdict(200, '{ tag_name = "v1.0.0" }', dec, "1.1.0").kind == "latest", "远端更旧也算最新")
assert(P.updateVerdict(200, '{ name = "x" }', dec).kind == "network", "没 tag_name")
assert(P.updateVerdict(200, "(", dec).kind == "network", "解析失败")
assert(P.updateVerdict(200, nil, function() error("boom") end).kind == "network", "decode 抛错")
assert(P.updateVerdict(404).kind == "not-found" and P.updateVerdict(403).kind == "rate-limited")
assert(P.updateVerdict(429).kind == "rate-limited" and P.updateVerdict(-1).kind == "network")
assert(P.updateVerdict(500).kind == "network" and P.updateVerdict(nil).kind == "network")
assert(P.updateVerdict(500, '{ tag_name = "v9.0.0" }', dec).kind == "network", "非 200 带正文也不认")
assert(P.updateVerdict(304, '{ tag_name = "v9.0.0" }', dec).kind == "network")
assert(P.updateVerdict(200, '{ tag_name = "v1.1.0" }', dec).kind == "latest", "缺省比 P.VERSION")

-- 图标线稿: 18pt 画布内, 主轮廓闭合
for _, seg in ipairs(P.ICON_SEGMENTS) do
  for _, pt in ipairs(seg) do assert(pt.x >= 1 and pt.x <= 17 and pt.y >= 1 and pt.y <= 17) end
end
assert(P.ICON_SEGMENTS[1].closed == true)

os.execute("rm -rf '" .. tmp .. "'")
-- UX#7 第二病因: 导出诊断入口常驻菜单末尾(无锚/iTerm 不在前台也可用)
do
  local mm = build({ anchors = {}, ux5 = false, itermFocused = false })
  local last = mm[#mm - 2]
  assert(last.action == "exportDiag" and not last.disabled and last.title == tzh("menu.export_diag"))
  -- 用户 12/10 菜单瘦身: 「打开 README」撤, 换灰字热键提示 + 完整说明
  local guide = mm[#mm - 3]
  local hint = mm[#mm - 4]
  assert(guide.action == "guide" and guide.title == tzh("menu.guide"), "完整说明")
  assert(hint.disabled and not hint.action and hint.title == tzh("menu.hint"), "灰字提示, 不可点")
  for _, item in ipairs(mm) do assert(item.action ~= "readme", "本机 README 入口已撤") end
  assert(P.GUIDE_URL == "https://github.com/mu-studio-co/bianqian")
  -- 五期: 分隔线后垫底 Hammerspoon 控制台
  assert(mm[#mm - 1].separator and mm[#mm].action == "console" and mm[#mm].title == tzh("menu.console"))
end
do
  assert(P.hideHsIcon(nil) and P.hideHsIcon({}) and P.hideHsIcon({ hide_hs_icon = true }), "缺省藏")
  assert(not P.hideHsIcon({ hide_hs_icon = false }), "只有显式 false 不藏")
  local src = { ux5 = { enabled = true } }
  local out = P.withHideHsIcon(src, false)
  assert(out.hide_hs_icon == false and out.ux5 == src.ux5 and src.hide_hs_icon == nil, "不改原表")
  assert(P.withHideHsIcon({}, true).hide_hs_icon == true)
end

-- accent-palette(12/09): 撤旧留五 · 预设自带深浅透明度 · 手调优先 · outline 不吃预设
do
  local ids = {}
  for _, p in ipairs(P.MARKER_PRESETS) do table.insert(ids, p.id .. "=" .. p.hex) end
  assert(table.concat(ids, ",") == "caramel=#B85C1E,blue=#0A84FF,violet=#7C6CFF,coral=#FF7A59,teal=#14B8A6",
    table.concat(ids, ","))
  assert(P.presetAlpha("caramel", "#B85C1E", "light") == 0.28 and P.presetAlpha("caramel", "#b85c1e", "dark") == 0.28,
    "焦糖保位保参, 深浅都 0.28")
  assert(P.presetAlpha("blue", "#0A84FF", "light") == 0.20 and P.presetAlpha("blue", "#0A84FF", "dark") == 0.28)
  assert(P.presetAlpha("blue", "#0A84FF", nil) == 0.20, "外观未知按浅色")
  assert(P.presetAlpha("blue", "#7C6CFF", "dark") == nil, "预设名与颜色对不上不认")
  assert(P.presetAlpha("nope", "#0A84FF", "dark") == nil and P.presetAlpha(nil, nil, "dark") == nil)
  -- 点预设: fill 清手调 alpha, 其它键不丢
  local c0 = { marker = { mode = "fill", color = "#B85C1E", alpha = 0.5, stroke_width = 3 }, ux5 = { enabled = true } }
  local o = P.withPreset(c0, "teal")
  assert(o.marker.preset == "teal" and o.marker.color == "#14B8A6" and o.marker.alpha == nil)
  assert(o.marker.stroke_width == 3 and o.ux5.enabled == true and c0.marker.alpha == 0.5, "不改原表")
  -- outline: 手调值保留(并按 outline 量程钳), 没手调就留空走 0.92 默认
  o = P.withPreset({ marker = { mode = "outline", alpha = 0.7 } }, "coral")
  assert(o.marker.mode == "outline" and o.marker.alpha == 0.7 and o.marker.preset == "coral")
  assert(P.withPreset({ marker = { mode = "outline" } }, "coral").marker.alpha == nil)
  -- 旧平铺写法迁入 marker
  o = P.withPreset({ mode = "outline", alpha = 0.6, color = "#000000" }, "blue")
  assert(o.marker.mode == "outline" and o.marker.alpha == 0.6 and o.mode == nil and o.color == nil)
  assert(P.withPreset({}, "honey") == nil and P.withPreset({}, nil) == nil, "未知预设不落盘")
  -- 滑杆手调后 preset 名留着, 但手调 alpha 赢
  o = P.withMarker(P.withPreset({}, "blue"), "#0A84FF", 0.45)
  assert(o.marker.preset == "blue" and o.marker.alpha == 0.45)
end

-- v1.1.2: behavior 一律数值位掩码(真 HS 的 webview:behavior 只收 number)
do
  assert(P.behaviorMask({ "canJoinAllSpaces", "fullScreenAuxiliary" }) == 257, "无 HS 表 → 常量兜底")
  assert(P.behaviorMask({ "canJoinAllSpaces", "stationary", "fullScreenAuxiliary" }) == 273)
  assert(P.behaviorMask({}) == 0 and P.behaviorMask({ "nope" }) == 0, "不认识的标签不加位")
  hs.canvas = { windowBehaviors = { canJoinAllSpaces = 1 << 3, fullScreenAuxiliary = 1 << 5 } }
  assert(P.behaviorMask(P.SETTINGS_BEHAVIOR) == 40, "优先取 HS 自带表")
  hs.canvas = { windowBehaviors = { canJoinAllSpaces = 1 } }
  assert(P.behaviorMask(P.SETTINGS_BEHAVIOR) == 257, "HS 表缺项 → 该项常量兜底")
  hs.canvas = nil
  assert(math.type(P.behaviorMask(P.SETTINGS_BEHAVIOR)) == "integer")
end

print("WP10 panel contract ok")
