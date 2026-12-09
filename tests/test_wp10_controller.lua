-- WP10 菜单栏小面板 · controller 接线契约: 菜单真连链路 / 划拉热切换 /
-- 设置窗读写 / 设置窗×输入窗互斥(评审 12/1 刺1) / tap 热切换不悬空(刺2)。
-- 只在独立解释器跑(tests/run_lua.sh), 绝不进活 Hammerspoon。
-- 可写路径全部指进临时目录, 仓库里用户活 HS 读的配置一个字节不碰。
-- —— 2026-12-01

local timers, tasks, alerts, webviews, contents, menubars = {}, {}, {}, {}, {}, {}
local blockAnswer = "cancel" -- "confirm" = 点主按钮
local blockAlerts = 0
local lastBlockAlert = nil
local itermFocused = true
local focusCalls = 0
local jsonFiles = {} -- path -> table(给 STATE/ANCHORS 用)

local tmp = os.tmpname()
os.remove(tmp)
assert(os.execute("mkdir -p '" .. tmp .. "'"))
local APPEARANCE = tmp .. "/appearance.json"
local TEMPLATE = tmp .. "/template.txt"

local function slurp(p) local f = io.open(p, "rb"); if not f then return nil end local t = f:read("a"); f:close(); return t end
local function spit(p, t) local f = assert(io.open(p, "wb")); f:write(t); f:close() end
-- 测试用"JSON": Lua 字面量, 只为验证读-改-写语义
local function ser(v)
  if type(v) == "table" then
    local parts = {}
    for k, x in pairs(v) do table.insert(parts, "[" .. (type(k) == "number" and k or string.format("%q", k)) .. "]=" .. ser(x)) end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
  elseif type(v) == "string" then return string.format("%q", v)
  else return tostring(v) end
end
local function readLit(p)
  if jsonFiles[p] then return jsonFiles[p] end
  local text = slurp(p); if not text then return nil end
  local fn = load(text); if not fn then error("parse error") end
  local ok, v = pcall(fn); if not ok then error("parse error") end
  return v
end

local itermApp = { bundleID = function() return "com.googlecode.iterm2" end,
                   mainWindow = function(self) return nil end,
                   activate = function() end }
local itermWindow = {
  id = function() return 42 end,
  application = function() return itermApp end,
  frame = function() return { x = 0, y = 0, w = 800, h = 600 } end,
  focus = function() focusCalls = focusCalls + 1 end,
}

local function newContent(name)
  local c = { name = name }
  function c:setCallback(fn) self.callback = fn; return self end
  table.insert(contents, c)
  return c
end
local function newWebview(rect, prefs, content)
  local v = { rect = rect, content = content, calls = {} }
  local function rec(name) return function(self, arg) self.calls[name] = arg == nil and true or arg; return self end end
  for _, n in ipairs({ "windowStyle", "windowTitle", "allowTextEntry", "shadow", "deleteOnClose",
                       "show", "bringToFront", "level" }) do v[n] = rec(n) end
  function v:html(text) self.htmlText = text; return self end
  function v:windowCallback(fn) self.winCallback = fn; return self end
  function v:hswindow() return { focus = function() v.focused = (v.focused or 0) + 1 end } end
  function v:delete() self.deleted = (self.deleted or 0) + 1 end
  function v:evaluateJavaScript(script, cb) cb("function") end
  table.insert(webviews, v)
  return v
end
local function lastContent(name)
  for i = #contents, 1, -1 do if contents[i].name == name then return contents[i] end end
end

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = {
    read = function(p) return readLit(p) end,
    write = function() return true end,
    encode = function(t) return "return " .. ser(t) end,
    decode = function(text)
      local cleared = text:match('"cleared":%s*(%d+)')
      if text:find('"ok":%s*true') then
        return { ok = true, cleared = tonumber(cleared), path = text:match('"path":%s*"([^"]*)"'),
                 records = tonumber(text:match('"records":%s*(%d+)')) }
      end
      return { ok = false, error = "mock" }
    end,
  },
  alert = { show = function(text) table.insert(alerts, tostring(text)) end },
  hotkey = { new = function()
    return { enable = function() end, disable = function() end, delete = function() end }
  end },
  eventtap = {
    new = function(types, cb)
      local tap = { cb = cb }
      function tap:start() self.running = true; return self end
      function tap:stop() self.running = false; return self end
      return tap
    end,
    event = {
      types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 4, keyUp = 5 },
      properties = { eventSourceUserData = 10, mouseEventClickState = 11, mouseEventWindowUnderMousePointer = 12 },
    },
  },
  window = {
    focusedWindow = function() return itermFocused and itermWindow or nil end,
    filter = {
      new = function()
        return { subscribe = function() end, unsubscribeAll = function() end }
      end,
      windowFocused = "focused", windowUnfocused = "unfocused",
    },
  },
  pathwatcher = { new = function() return { start = function(self) return self end, stop = function() end } end },
  application = {
    get = function() return itermApp end,
    frontmostApplication = function() return itermApp end,
  },
  drawing = { windowLevels = { floating = 3, popUpMenu = 101, screenSaver = 1000 } },
  timer = {
    doAfter = function(delay, fn)
      local t = { delay = delay, fn = fn }
      function t:stop() self.stopped = true end
      table.insert(timers, t)
      return t
    end,
    secondsSinceEpoch = function() return 1000 end,
  },
  screen = { mainScreen = function()
    return { frame = function() return { x = 0, y = 25, w = 1440, h = 800 } end }
  end },
  dialog = {
    textPrompt = function() return "取消", "" end,
    blockAlert = function(msg, info, b1, b2)
      blockAlerts = blockAlerts + 1
      lastBlockAlert = { msg, info, b1, b2 }
      return blockAnswer == "confirm" and b1 or b2
    end,
  },
  task = { new = function(path, cb, args)
    local t = { args = args, cb = cb }
    function t:start() return true end
    function t:isRunning() return false end
    table.insert(tasks, t)
    return t
  end },
  canvas = { new = function(frame)
    local c = { elements = {} }
    function c:appendElements(e) table.insert(self.elements, e); return self end
    function c:imageFromCanvas() return { kind = "icon", elements = #self.elements } end
    function c:delete() self.deleted = true end
    return c
  end },
  menubar = { new = function()
    local bar = {}
    function bar:setIcon(img, template) self.icon = img; self.template = template; return self end
    function bar:setTitle(t) self.title = t; return self end
    function bar:setTooltip(t) self.tooltip = t; return self end
    function bar:setMenu(fn) self.menuFn = fn; return self end
    function bar:delete() self.deleted = true end
    table.insert(menubars, bar)
    return bar
  end },
  webview = { new = newWebview, usercontent = { new = newContent } },
  reload = function() end,
  open = function() end,
  accessibilityState = function() return false end, -- addHotkey 测量选区: 无 AX 走拖拽兜底
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
controller._testWp10SetPaths({ appearance = APPEARANCE, template = TEMPLATE })
local W = controller._testWp10()
assert(W.panel, "menubar_panel.lua 必须加载成功")

local STATE_PATH = root .. "/runtime/iterm_state.json"
local ANCHORS_PATH = root .. "/runtime/anchors.json"
jsonFiles[STATE_PATH] = {
  session_id = "s1", grid = { cols = 80, rows = 24 },
  scroll_tracking = { session_id = "s1", anchors = { a1 = { status = "visible" }, a2 = { status = "hidden" } } },
}
jsonFiles[ANCHORS_PATH] = { s1 = { { id = "a1", quote = "第一条引文" }, { id = "a2", quote = "滚走的那条" } } }

local function menuItem(menu, prefix)
  for _, e in ipairs(menu) do
    if e.title:sub(1, #prefix) == prefix then return e end
  end
end
local function readAppearance() return readLit(APPEARANCE) end

-- ① 安装即加载: start 即见菜单栏图标(template 线稿), 默认 ux5 关 → 无 tap
spit(APPEARANCE, "return " .. ser({ ux5 = { enabled = false }, marker = { mode = "fill" } }))
assert(controller.start())
local bar = menubars[1]
assert(bar and bar.icon and bar.icon.kind == "icon" and bar.template == true, "template 图标")
assert(bar.tooltip == "Annotate" and bar.menuFn, "默认英文")
assert(W.state().selectionTap == nil)

-- ② 菜单现读现建: 状态行 + 清单(可见可点 / 滚出置灰)
local menu = bar.menuFn()
assert(menu[1].title == "2 notes · Drag to Annotate Off" and menu[1].disabled, menu[1].title)
local list = menuItem(menu, "Notes").menu
assert(list[1].title == "1. 第一条引文" and list[1].fn, "引文原样, 不翻译")
assert(list[2].disabled and list[2].fn == nil and list[2].title:find("(scrolled away)", 1, true))

-- 清单点击 = 置开(连点两次仍是开, 不 toggle)
list[1].fn(); list[1].fn()
assert(W.state().expanded.a1 == true)

-- ③ 划拉 toggle: 写盘 + 热起/停 tap, 其余键原样保留
menuItem(menu, "Drag to Annotate").fn()
assert(readAppearance().ux5.enabled == true and readAppearance().marker.mode == "fill")
assert(W.state().selectionTap and W.state().selectionTap.running)
menu = bar.menuFn()
assert(menuItem(menu, "Drag to Annotate").checked == true)
menuItem(menu, "Drag to Annotate").fn()
assert(readAppearance().ux5.enabled == false and W.state().selectionTap == nil)

-- ④ 发射走既有链路(bridge send), 不复制逻辑
local before = #tasks
menuItem(bar.menuFn(), "Send Notes").fn()
assert(#tasks == before + 1 and tasks[#tasks].args[2] == "send")

-- ⑤ 清空: 先确认; 取消 → 不动账本; 确认 → bridge clear, 焦点还给 iTerm
before = #tasks
blockAnswer = "cancel"
menuItem(bar.menuFn(), "Clear Notes").fn()
assert(blockAlerts == 1 and #tasks == before and W.state().dialogGuard == false)
blockAnswer = "confirm"
local focusBefore = focusCalls
menuItem(bar.menuFn(), "Clear Notes").fn()
assert(#tasks == before + 1 and tasks[#tasks].args[2] == "clear")
assert(focusCalls > focusBefore and W.state().dialogGuard == false)
tasks[#tasks].cb(0, '{"ok": true, "cleared": 2}', "")
assert(next(W.state().expanded) == nil, "清空后展开态归零")

-- ⑥ iTerm 不在前台: 发射/清空置灰, handler 兜底也拒绝
itermFocused = false
menu = bar.menuFn()
assert(menuItem(menu, "Send Notes").disabled and menuItem(menu, "Send Notes").fn == nil)
assert(menuItem(menu, "Switch to iTerm"))
assert(W.handlers.send() == "not-focused" and W.handlers.clear() == "not-focused")
itermFocused = true

-- ⑦ 设置窗: floating、不 aboveEverything、IME 判定内联、标题栏可关
assert(W.openSettings() == "opened")
local sv = webviews[#webviews]
assert(sv.calls.bringToFront == false and sv.calls.level == 3 and sv.calls.allowTextEntry == true)
assert(sv.calls.windowTitle and sv.htmlText:find("noteKeyAction", 1, true))
assert(sv.htmlText:find("var BOOT = ", 1, true) and not sv.htmlText:find("/*__BOOT__*/", 1, true))
assert(sv.focused == 1)
local settingsCount = #webviews
assert(W.openSettings() == "focused" and #webviews == settingsCount and sv.focused == 2, "二开只拉前不新建")
local sc = lastContent("bianqianSettings")

-- 设置 ①② ③: 划拉开关同源; 色板写 marker 并即时生效; 坏值不落盘
sc.callback({ body = { action = "ux5", on = true } })
assert(readAppearance().ux5.enabled == true and W.state().selectionTap.running)
sc.callback({ body = { action = "marker", hex = "#3E9E7A", alpha = 0.4 } })
assert(readAppearance().marker.color == "#3E9E7A" and readAppearance().marker.alpha == 0.4)
assert(readAppearance().marker.mode == "fill" and readAppearance().ux5.enabled == true)
local snapshot = slurp(APPEARANCE)
sc.callback({ body = { action = "marker", hex = "javascript:alert(1)", alpha = 0.4 } })
assert(slurp(APPEARANCE) == snapshot, "坏色值不写盘")

-- 模版: debounce 只记最后一版; 关窗 flush 落盘
sc.callback({ body = { action = "template", text = "- {quote}" } })
sc.callback({ body = { action = "template", text = "- {quote}: {note}" } })
assert(W.state().pendingTemplate == "- {quote}: {note}" and slurp(TEMPLATE) == nil)
sc.callback({ body = { action = "close" } })
assert(W.state().settings == nil and sv.deleted == 1)
assert(slurp(TEMPLATE) == "- {quote}: {note}\n")
-- 关后迟到的消息不再生效
sc.callback({ body = { action = "ux5", on = false } })
assert(readAppearance().ux5.enabled == true)
-- 定时器到点也能落盘; 清空模版 = 删文件
assert(W.openSettings() == "opened")
lastContent("bianqianSettings").callback({ body = { action = "template", text = "" } })
timers[#timers].fn()
assert(slurp(TEMPLATE) == nil and W.state().pendingTemplate == nil)
-- 红叉关窗走同一收尾
webviews[#webviews].winCallback("closing")
assert(W.state().settings == nil)

-- ⑧ 刺1 · 设置窗 × 输入窗互斥
local got = {}
controller._testShowNotePrompt("q", nil, nil, function(b, n, r) table.insert(got, { b, n, r }) end)
local pc = lastContent("bianqianPrompt")
pc.callback({ body = { action = "text", hasText = true } })
local count = #webviews
assert(W.openSettings() == "blocked-by-prompt", "输入窗有字: 不开设置")
assert(#webviews == count and W.state().notePrompt and #got == 0, "字一个不丢")
pc.callback({ body = { action = "text", hasText = false } })
assert(W.openSettings() == "opened", "空输入窗: 收掉再开")
assert(#got == 1 and got[1][1] == "取消" and W.state().notePrompt == nil)
-- 反向: 设置窗开着时建签 → 先关设置(带 flush)
lastContent("bianqianSettings").callback({ body = { action = "template", text = "{i} {note}" } })
-- UX#7 第二病因: 刚划拉过 → probe 带上拖拽证据(纯数字), 不带任何文字
W.setLastDrag({ rect = { x = 0, y = 100, w = 50, h = 30 }, ts = 999.5,
                           down_y = 125, up_y = 167, down_t = 999.0 })
local probeBefore = #tasks
W.addHotkey()
local probeTask = tasks[#tasks]
assert(#tasks == probeBefore + 1 and probeTask.args[2] == "probe")
assert(probeTask.args[3] == "--gesture", "划拉证据随 probe 走")
local g = load(probeTask.args[4])()
assert(g.up_ago_ms == 500 and g.down_ago_ms == 1000, probeTask.args[4])
assert(type(g.down_row) == "number" and g.up_row > g.down_row, "像素已换算成行号")
for _, v in pairs(g) do assert(type(v) == "number", "证据只许是数字") end
assert(W.state().settings == nil, "建签前设置窗必须收起")
assert(slurp(TEMPLATE) == "{i} {note}\n")

-- ⑨ 刺2 · 输入窗开着时关掉划拉 tap: 关窗回调不悬空
assert(W.setUx5(true) and W.state().selectionTap)
got = {}
controller._testShowNotePrompt("q", nil, nil, function(b, n, r) table.insert(got, { b, n, r }) end)
assert(W.state().notePrompt)
assert(W.setUx5(false) and W.state().selectionTap == nil)
assert(W.state().notePrompt, "tap 关了输入窗还在(退化 Esc-only)")
lastContent("bianqianPrompt").callback({ body = { action = "cancel" } })
assert(#got == 1 and got[1][1] == "取消" and W.state().notePrompt == nil)
-- 红叉路径同样收得掉
got = {}
controller._testShowNotePrompt("q", nil, nil, function(b) table.insert(got, b) end)
W.setUx5(true); W.setUx5(false)
webviews[#webviews].winCallback("closing")
assert(#got == 1 and W.state().notePrompt == nil)

-- ⑩ appearance.json 坏值: 原文备份 .bad 再写, 给出提示
spit(APPEARANCE, "{ broken json")
local alertCount = #alerts
assert(W.setUx5(true))
assert(slurp(APPEARANCE .. ".bad") == "{ broken json")
assert(readAppearance().ux5.enabled == true)
assert(#alerts > alertCount and alerts[#alerts]:find("saved as", 1, true))

-- ⑪ i18n: 默认英文; 切中文后菜单/确认框/设置页即时换语言; 坏值回退英文
assert(lastBlockAlert[3] == "Clear" and lastBlockAlert[4] == "Cancel", "清空确认框英文")
assert(W.setLanguage("zh"))
assert(readAppearance().language == "zh" and readAppearance().ux5.enabled == true, "只加 language 键")
menu = bar.menuFn()
assert(menu[1].title:find("便签 2 条", 1, true), menu[1].title)
assert(menuItem(menu, "批注清单") and menuItem(menu, "划拉建签"))
blockAnswer = "confirm"
before = #tasks
menuItem(menu, "清空便签").fn()
assert(lastBlockAlert[3] == "清空" and #tasks == before + 1, "中文确认框的主按钮仍被认作确认")
-- 设置页: 当前语言字典注入, 切语言原地重渲染(同一个窗, 模版先落盘)
assert(W.openSettings() == "opened")
local lv = webviews[#webviews]
assert(lv.calls.windowTitle == "便签回帖 · 设置")
assert(lv.htmlText:find("回灌行模版", 1, true) and lv.htmlText:find('"zh"', 1, true))
local lc = lastContent("bianqianSettings")
lc.callback({ body = { action = "template", text = "[{i}] {note}" } })
local viewCount = #webviews
lc.callback({ body = { action = "language", lang = "en" } })
assert(#webviews == viewCount, "原地重渲染, 不新开窗")
assert(readAppearance().language == "en")
assert(lv.calls.windowTitle == "Annotate Settings")
assert(lv.htmlText:find("Note line template", 1, true), "页面换成英文")
assert(slurp(TEMPLATE) == "[{i}] {note}\n", "切语言前模版已落盘")
lc.callback({ body = { action = "close" } })
-- 坏语言值: 写进去也只按英文显示
assert(W.setLanguage("klingon"))
assert(readAppearance().language == "en", "normalize 后落盘")
spit(APPEARANCE, "return " .. ser({ language = "fr", ux5 = { enabled = true } }))
assert(bar.menuFn()[1].title:find("2 notes", 1, true), "未知语言 → 英文")
assert(W.T("send.done", 3) == "Sent 3 notes" and W.T("send.done", 1) == "Sent 1 note")

-- UX#7 第二病因: 导出诊断 → bridge diag export; 成功报文件名并在 Finder 点出
before = #tasks
menuItem(bar.menuFn(), "Export Diagnostics").fn()
assert(#tasks == before + 1 and tasks[#tasks].args[2] == "diag" and tasks[#tasks].args[3] == "export")
local alertCount = #alerts
tasks[#tasks].cb(0, '{"ok": true, "path": "/Users/x/Desktop/annotate-diagnostics-1.json", "records": 3}', "")
assert(alerts[#alerts] == "Saved diagnostics (3 records) to the Desktop: annotate-diagnostics-1.json",
       tostring(alerts[#alerts]))
assert(#alerts == alertCount + 1)
assert(tasks[#tasks].args[1] == "-R" and tasks[#tasks].args[2]:find("annotate%-diagnostics"), "Finder 里点出文件")
before = #tasks
menuItem(bar.menuFn(), "Export Diagnostics").fn()
tasks[#tasks].cb(1, '{"ok": false}', "")
assert(alerts[#alerts]:find("Couldn't export diagnostics", 1, true) and #tasks == before + 1)

-- ⑫ stop: 菜单栏图标撤掉, 设置窗关掉
assert(W.openSettings() == "opened")
assert(controller.stop())
assert(bar.deleted and W.state().menubar == nil and W.state().settings == nil)

os.execute("rm -rf '" .. tmp .. "'")
print("WP10 controller wiring ok")
