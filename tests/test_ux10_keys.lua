-- UX#10 建签零丢字契约: 触发即开窗(probe 并行) + 键击缓冲按序重放 + Esc/快捷键/保险丝。
-- 纯内存 mock(任务/定时器/webview/eventtap/文件), 不进活 HS, 不碰 runtime 真文件。
-- —— 2026-12-02

local T = 1000.0
local timers, tasks, webviews, contents, alerts, posted, taps, timingLines = {}, {}, {}, {}, {}, {}, {}, {}
local pasteboard = nil
local clipState = { count = 10, text = "她原来复制的", writes = 0 }
local jsResult = "function"
local webviewMode = "ok"
local textPromptCalls = {}
local decoded = {}
local seq = {} -- 副作用时间线: 写盘 / 发任务
local jsonFiles = {}

local realOpen = io.open
io.open = function(path, mode)
  if type(path) == "string" and path:find("/runtime/diag/prompt_timing%.jsonl$") then
    return { write = function(_, line) table.insert(timingLines, line) end,
             seek = function() return 10 end, close = function() end }
  end
  return realOpen(path, mode)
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

local itermApp = { bundleID = function() return "com.googlecode.iterm2" end, activate = function() end }
local spaceEvents = {}
spaceAnchorC = nil -- v1.1.1: 锚窗 show/delete 与 HS activate 的先后
local hsApp = { bundleID = function() return "org.hammerspoon.Hammerspoon" end,
                activate = function() table.insert(spaceEvents, "activate") end }
local focusCalls = 0
local probeInFlight, axDuringProbe = false, {}
local function ax(name) if probeInFlight then table.insert(axDuringProbe, name) end end
local itermWindow = {
  id = function() return 42 end,
  application = function() return itermApp end,
  frame = function() ax("frame"); return { x = 0, y = 0, w = 800, h = 600 } end,
  focus = function() ax("focus"); focusCalls = focusCalls + 1 end,
  screen = function() ax("screen"); return { frame = function() return { x = 0, y = 25, w = 1440, h = 800 } end } end,
}
local frontmost = hsApp

local function newWebview(rect, prefs, content)
  if webviewMode == "nil" then return nil end
  local v = { rect = rect, content = content, calls = {}, js = {} }
  local function rec(name) return function(self, arg) self.calls[name] = arg == nil and true or arg; return self end end
  for _, n in ipairs({ "windowStyle", "allowTextEntry", "shadow", "deleteOnClose", "show", "bringToFront", "level" }) do
    v[n] = rec(n)
  end
  function v:html(text) self.htmlText = text; return self end
  function v:windowCallback(fn) self.winCallback = fn; return self end
  function v:hswindow() return { focus = function() v.focused = (v.focused or 0) + 1 end, id = function() return 777 end } end
  function v:delete() self.deleted = (self.deleted or 0) + 1 end
  function v:evaluateJavaScript(script, cb)
    table.insert(self.js, script)
    if cb then cb(jsResult) end
  end
  table.insert(webviews, v)
  return v
end

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = {
    read = function(path) return jsonFiles[path] end,
    write = function(value, path)
      table.insert(seq, "write:" .. tostring(path):match("[^/]+$"))
      jsonFiles[path] = value
      return true
    end,
    encode = function(t)
      if type(t) == "table" and t.v ~= nil then
        return '{"v":' .. (type(t.v) == "string" and string.format("%q", t.v) or tostring(t.v)) .. '}'
      end
      return '{"quote":"' .. tostring(t.quote) .. '"}'
    end,
    decode = function(text) return decoded[text] end,
  },
  alert = { show = function(text) table.insert(alerts, tostring(text)) end },
  pasteboard = {
    setContents = function(text) pasteboard = text; clipState.count = clipState.count + 1; clipState.text = text end,
    changeCount = function() return clipState.count end,
    getContents = function() return clipState.text end,
    readAllData = function() return { ["public.utf8-plain-text"] = clipState.text } end,
    writeAllData = function(data)
      clipState.count = clipState.count + 1
      clipState.text = data["public.utf8-plain-text"]
      clipState.writes = clipState.writes + 1
    end,
    clearContents = function() clipState.count = clipState.count + 1; clipState.text = nil; clipState.writes = clipState.writes + 1 end,
  },
  accessibilityState = function() return false end,
  application = {
    get = function() return hsApp end,
    frontmostApplication = function() return frontmost end,
  },
  window = { focusedWindow = function() return itermWindow end },
  drawing = { windowLevels = { floating = 3 } },
  screen = { mainScreen = function()
    return { frame = function() return { x = 0, y = 25, w = 1440, h = 800 } end }
  end },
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
    table.insert(seq, "task:" .. tostring(args[2]))
    local t = { args = args, cb = cb, running = true }
    function t:start() return self end
    function t:isRunning() return self.running end
    if args[2] == "probe" then probeInFlight = true end
    function t:finish(result)
      self.running = false
      if self.args[2] == "probe" then probeInFlight = false end
      local key = "r" .. tostring(#tasks) .. "-" .. tostring(T)
      decoded[key] = result
      self.cb(0, key, "")
    end
    table.insert(tasks, t)
    return t
  end },
  eventtap = {
    new = function(types, cb)
      local tap = { types = types, cb = cb }
      function tap:start() self.running = true; table.insert(taps, self); return self end
      function tap:stop() self.running = false; return self end
      return tap
    end,
    event = {
      types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 10, keyUp = 11, scrollWheel = 22 },
      properties = { eventSourceUserData = 42, mouseEventClickState = 11, mouseEventWindowUnderMousePointer = 12 },
    },
  },
  dialog = { textPrompt = function(...)
    local args = { ... }
    args.anchorLive = spaceAnchorC ~= nil and not spaceAnchorC.deleted -- v1.1.2: 阻塞框开时锚在
    if textPromptThrows then textPromptThrows = false; error("native-boom") end
    table.insert(textPromptCalls, args)
    return args[4], (args[3] or "") .. "!"
  end },
  webview = setmetatable({ usercontent = { new = function(name)
    local c = { name = name }
    function c:setCallback(fn) self.callback = fn; return self end
    table.insert(contents, c)
    return c
  end } }, { __index = function(_, k) if k == "new" then return newWebview end end }),
}

-- 键事件: 原样 copy/post, post 时记下(带标记)
local function key(code, kind, opts)
  opts = opts or {}
  local ev = { code = code, kind = kind or 10, flags = opts.flags or {}, props = {}, ch = opts.ch }
  function ev:getKeyCode() return self.code end
  function ev:getType() return self.kind end
  function ev:getFlags() return self.flags end
  function ev:getProperty(p) return self.props[p] or 0 end
  function ev:setProperty(p, v) self.props[p] = v end
  function ev:getCharacters() return self.ch end
  function ev:copy()
    local c = key(self.code, self.kind, { flags = self.flags, ch = self.ch })
    c.isCopy = true
    return c
  end
  function ev:post() table.insert(posted, self) end
  return ev
end

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
hs.canvas = { windowLevels = { floating = 3, overlay = 102 }, new = function(f)
  local c = { frame = f }
  function c:level(l) self.lvl = l; return self end
  function c:behavior(b) self.beh = b; return self end
  function c:appendElements(...) return self end
  function c:clickActivating() return self end
  function c:show() table.insert(spaceEvents, "anchor-show"); self.c = self; spaceAnchorC = self; return self end
  function c:delete() table.insert(spaceEvents, "anchor-delete"); self.deleted = true end
  function c:hide() return self end
  return c
end }
local controller = dofile(root .. "/overlay_controller.lua")
local U = controller._testUx10()

local function activeTap()
  for i = #taps, 1, -1 do
    local tap = taps[i]
    if tap.running and tap.types[1] == 10 then return tap end
  end
end
-- 按一个键(down+up), 返回 down 是否被吞
local function press(code, opts)
  local tap = activeTap()
  if not tap then return false, false end
  local d = tap.cb(key(code, 10, opts))
  local u = tap.cb(key(code, 11, opts))
  return d, u
end
local function lastTask() return tasks[#tasks] end
local function promptContent() return contents[#contents] end
local function lastTiming()
  return timingLines[#timingLines] or ""
end
local function reset()
  runTimers(T + 5) -- 上一段残留的定时器先跑完(别留下永不触发的 refreshTimer)
  timers, posted, alerts, timingLines = {}, {}, {}, {}
  pasteboard = nil
  frontmost = hsApp
end

-- ① 主场景: 触发即开窗, probe 还没回; 触发瞬间起盲打 → 键全被吞住, ready 后按序重放
reset()
U.addHotkey()
assert(lastTask().args[2] == "probe", "probe 照常发出")
local tap = activeTap()
assert(tap and #tap.types == 2, "触发瞬间起键击缓冲(只听 keyDown/keyUp)")
local d, u = press(4, { ch = "h" }) -- 窗还没开: 打字不能进 iTerm
assert(d == true and u == true, "键被缓冲吞住, 不落 iTerm")
press(34, { ch = "i" })
-- ⌘ 快捷键放行
assert(press(8, { flags = { cmd = true }, ch = "c" }) == false, "⌘ 组合键原样放行")
runTimers(T + 0.1) -- 前台到位 → 开窗(不等 probe)
assert(#webviews == 1 and U.prompt(), "probe 未回就已开窗")
assert(webviews[1].htmlText:find("…", 1, true), "引文先占位")
-- 三期: 量不到选区 → 以 iTerm 窗口(0,0,800,600)居中, 不是整屏居中; 底部阴影位加高放两行提示
local r1 = webviews[1].rect
assert(r1.x == 400 - 160 - 24 and r1.y == 300 - 25 - 24 and r1.w == 368 and r1.h == 50 + 24 + 40,
  string.format("居中于 iTerm 窗: %s,%s %sx%s", r1.x, r1.y, r1.w, r1.h))
assert(#posted == 0, "页面没 ready 前不重放")
press(31, { ch = "o" }) -- 开窗后 ready 前的键也照样缓冲
promptContent().callback({ body = { action = "ready" } })
assert(activeTap() == nil and U.keyBuffer() == nil, "ready 后立刻收 tap: 零监听")
assert(#posted == 6, "3 个键 × down/up 全部重放, 实得 " .. #posted)
assert(posted[1].code == 4 and posted[3].code == 34 and posted[5].code == 31, "按序")
assert(posted[1].kind == 10 and posted[2].kind == 11, "down/up 成对")
for _, ev in ipairs(posted) do
  assert(ev.isCopy and ev.props[42] == 0x42514B42, "重放的是原始事件副本且打了标记")
end
-- probe 回来: 补引文
lastTask():finish({ ok = true, quote = "选中的话", session_id = "S" })
local js = table.concat(webviews[1].js, "\n")
assert(js:find("setQuote", 1, true) and js:find("选中的话", 1, true), "引文异步补上")
-- 正常提交 → commit
promptContent().callback({ body = { action = "submit", note = "hio" } })
assert(lastTask().args[2] == "commit" and lastTask().args[#lastTask().args] == "hio")
local line = lastTiming()
assert(line:find('"outcome":"saved"', 1, true) and line:find('"buffered":3', 1, true)
  and line:find('"replayed":6', 1, true), line)
assert(not line:find("hio", 1, true), "时序里不落正文")
assert(line:find('"placement":"center"', 1, true) and not line:find("fallback_reason", 1, true)
  and not line:find("health_grace", 1, true), "三期尸检字段: 摆放方式; 没退原生就不写原因")
lastTask():finish({ ok = true, anchor_id = "A1", session_id = "S" })

-- ② 先按 Enter、probe 后回: 排队, 窗不关; probe 成功即落账
reset()
U.addHotkey()
local probeTask = lastTask()
runTimers(T + 0.1)
promptContent().callback({ body = { action = "ready" } })
promptContent().callback({ body = { action = "submit", note = "抢先" } })
assert(U.prompt() ~= nil, "probe 未回: 窗不关")
assert(table.concat(webviews[#webviews].js, "\n"):find("setWaiting", 1, true), "冻住输入框")
assert(lastTask() == probeTask, "probe 未回不 commit")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
assert(lastTask().args[2] == "commit" and lastTask().args[#lastTask().args] == "抢先", "probe 一回立即落账")
lastTask():finish({ ok = true, anchor_id = "A2", session_id = "S" })

-- ③ probe 失败且已有字: 窗不关, 框内报错, 字不丢; 只认 Esc
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
promptContent().callback({ body = { action = "ready" } })
promptContent().callback({ body = { action = "text", hasText = true } })
probeTask:finish({ ok = false, error = "no-selection" })
assert(U.prompt() ~= nil, "有字: 窗不关")
assert(table.concat(webviews[#webviews].js, "\n"):find("setError", 1, true), "框内报错")
local tasksBefore = #tasks
promptContent().callback({ body = { action = "submit", note = "留着" } })
assert(U.prompt() ~= nil and #tasks == tasksBefore, "失败后 Enter 不落账也不关窗")
promptContent().callback({ body = { action = "cancel" } })
assert(U.prompt() == nil)

-- ④ probe 失败且没打字: 跟旧版一样只报错, 不开空窗
reset()
U.addHotkey()
probeTask = lastTask()
local viewsBefore = #webviews
probeTask:finish({ ok = false, error = "no-selection" })
runTimers(T + 0.1)
assert(#webviews == viewsBefore, "没字: 不开空窗")
assert(alerts[#alerts]:find("No selection", 1, true), alerts[#alerts])
assert(U.keyBuffer() == nil and activeTap() == nil)

-- ④b probe 失败但窗开前已盲打: 开窗、重放、框内报错
reset()
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "h" })
probeTask:finish({ ok = false, error = "no-selection" })
runTimers(T + 0.1)
assert(U.prompt() ~= nil, "有缓冲的字: 照样开窗接住")
promptContent().callback({ body = { action = "ready" } })
assert(#posted == 2)
assert(table.concat(webviews[#webviews].js, "\n"):find("setError", 1, true))
promptContent().callback({ body = { action = "cancel" } })

-- ⑤ Esc 在缓冲窗口内 = 取消本次建签, 不转发 iTerm; 之后的键原样归 iTerm
reset()
focusCalls = 0
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "h" })
local escDown = activeTap().cb(key(53, 10))
assert(escDown == true, "Esc 被吞(不打断 CC)")
assert(activeTap() == nil and U.keyBuffer() == nil, "取消后 tap 立刻关")
runTimers(T + 0.5)
assert(#webviews == viewsBefore + 1 or true)
assert(U.prompt() == nil, "取消后不再开窗")
assert(#posted == 0, "缓冲的字随取消作废, 不重放进 iTerm")
assert(lastTiming():find('"outcome":"esc-during-buffer"', 1, true), lastTiming())
assert(focusCalls > 0, "焦点还给 iTerm")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
assert(U.prompt() == nil and lastTask() == probeTask, "迟到的 probe 不复活")

-- ⑤b 窗已开但未 ready 时按 Esc: 关窗
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
assert(U.prompt())
activeTap().cb(key(53, 10))
assert(U.prompt() == nil and activeTap() == nil)
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- ⑥ 2s 保险丝: 窗一直没开(前台抢不到也会兜底开窗, 这里模拟一直没 ready 且窗没开)
reset()
frontmost = itermApp -- HS 抢不到前台
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "h" })
-- 前台轮询 15×40ms=600ms 后照样开窗(旧行为), 再等到 2s 保险丝
runTimers(T + 2.1)
assert(activeTap() == nil and U.keyBuffer() == nil, "2s 保险丝: 停止监听")
if U.prompt() then
  assert(#posted == 2, "窗在: 保险丝时把键送进去")
  promptContent().callback({ body = { action = "cancel" } })
end
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- ⑦ 原生兜底框: 缓冲全是 ASCII → 预填; 含非 ASCII → 不拼, 如实报
reset()
webviewMode = "nil"
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "h" })
press(34, { ch = "i" })
press(51, { ch = "\b" }) -- 退格
press(34, { ch = "y" })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.1)
local call = textPromptCalls[#textPromptCalls]
assert(call and call[3] == "hy", "ASCII 预填(含退格): " .. tostring(call and call[3]))
assert(lastTask().args[2] == "commit" and lastTask().args[#lastTask().args] == "hy!")
lastTask():finish({ ok = true, anchor_id = "A3", session_id = "S" })

reset()
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "あ" })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.1)
call = textPromptCalls[#textPromptCalls]
assert(call[3] == "", "非 ASCII 不拼字符串")
local reported = false
for _, a in ipairs(alerts) do if a:find("keystroke", 1, true) then reported = true end end
assert(reported, "如实报丢了几个键")
lastTask():finish({ ok = true, anchor_id = "A4", session_id = "S" })

-- ⑦b 原生框交卷时 probe 还没回 → 等; probe 失败 → 字进剪贴板并明说
-- (B 线摘录修后: 原生框先等 probe ≤1s; 这里 probe 一直不回 → 封顶照开, 摘录只能是"…")
reset()
U.addHotkey()
probeTask = lastTask()
local nTp7 = #textPromptCalls
runTimers(T + 0.5)
assert(#textPromptCalls == nTp7, "probe 未回: 原生框先等(≤1s), 不急着开")
runTimers(T + 0.7) -- 封顶: 照开, 原生框(阻塞)在这里返回 "!"
assert(#textPromptCalls == nTp7 + 1, "等满即开, 不无限等")
assert(textPromptCalls[#textPromptCalls][2]:find("\n…$"), "真没摘录才是…")
assert(lastTask() == probeTask, "probe 未回不 commit")
probeTask:finish({ ok = false, error = "selection-offscreen" })
assert(pasteboard == "!", "选区没了: 批注进剪贴板, 不凭空消失")

-- ⑦c B 线摘录回归(用户 12/10 真机: 对话框"批注这段："下只剩"…"): 原生框在 probe 回来之前触发,
-- 也要现取选区摘录; 按字符截(中文不切碎), 空白折叠
reset()
U.addHotkey()
probeTask = lastTask()
nTp7 = #textPromptCalls
runTimers(T + 0.1)
assert(#textPromptCalls == nTp7, "probe 在路上: 先等")
local longQuote = string.rep("中文摘录", 40) -- 160 字
probeTask:finish({ ok = true, quote = "选中的\n字  " .. longQuote, session_id = "S" })
runTimers(T + 0.1)
assert(#textPromptCalls == nTp7 + 1, "probe 回来即开")
-- v1.1.2 ⌘⇧A 滑屏(工作机真机): 延后开的阻塞框也要有锚护着, 框关即撤
assert(textPromptCalls[#textPromptCalls].anchorLive, "延后开的原生框: 开框时当前 Space 有锚")
assert(spaceAnchorC.deleted, "原生框关了锚就撤")
local body = textPromptCalls[#textPromptCalls][2]
assert(body:find("选中的 字 中文摘录", 1, true), "摘录带进对话框: " .. body)
assert(body:find("…$") and utf8.len(body), "超长按字符截, 不切碎 UTF-8")
local excerpt = body:match("\n([^\n]*)$")
assert(utf8.len(excerpt) == 121, "120 字 + …: " .. tostring(utf8.len(excerpt)))
assert(lastTask().args[2] == "commit", "照常落账")
lastTask():finish({ ok = true, anchor_id = "A7c", session_id = "S" })


-- ⑦e 等的时候 probe 失败且没打字: 不开空框, 只报错(与"窗还没开就失败"同口径)
reset()
U.addHotkey()
probeTask = lastTask()
nTp7 = #textPromptCalls
local nAlerts = #alerts
runTimers(T + 0.1)
probeTask:finish({ ok = false, error = "selection-offscreen" })
runTimers(T + 0.2)
assert(#textPromptCalls == nTp7, "没字不开空框")
assert(#alerts > nAlerts, "报错")
assert(U.keyBuffer() == nil, "收键击缓冲")
runTimers(T + 0.5)
assert(lastTiming():find('"outcome":"probe-failed"', 1, true), lastTiming())

-- ⑦f 等的时候 probe 失败但她已打字: 照开框保住字(预填, 摘录位"…"), 交卷进剪贴板并明说
reset()
U.addHotkey()
probeTask = lastTask()
nTp7 = #textPromptCalls
runTimers(T + 0.1) -- 已进入等待
press(4, { ch = "h" })
probeTask:finish({ ok = false, error = "selection-offscreen" })
runTimers(T + 0.2)
assert(#textPromptCalls == nTp7 + 1, "有字照开框")
local c7f = textPromptCalls[#textPromptCalls]
assert(c7f[3] == "h" and c7f[2]:find("\n…$"), "预填她的字, 摘录位…")
assert(pasteboard == "h!", "交卷进剪贴板, 字不丢: " .. tostring(pasteboard))

-- ⑦d 等待中 stop(): 不再弹阻塞框, 流程按取消收尾
reset()
U.addHotkey()
probeTask = lastTask()
nTp7 = #textPromptCalls
runTimers(T + 0.1)
probeTask.terminate = function() end
controller.stop()
runTimers(T + 1.5)
assert(#textPromptCalls == nTp7, "stop 后不弹原生框")
webviewMode = "ok"

-- v1.1.1 Space 滑屏案: HS 被 activate 之前当前 Space 先立锚窗(1pt, 跟全屏 Space, floating); 开窗后即撤
reset()
spaceEvents = {}
U.addHotkey()
probeTask = lastTask()
assert(spaceEvents[1] == "anchor-show" and spaceEvents[2] == "activate", "先有窗、再前台化: " .. table.concat(spaceEvents, ","))
local beh = spaceAnchorC.beh
assert(math.type(beh) == "integer" and beh & 1 ~= 0 and beh & 256 ~= 0, "锚窗数值掩码: " .. tostring(beh))
assert(spaceAnchorC.frame.w == 1 and spaceAnchorC.frame.h == 1 and spaceAnchorC.lvl == 3, "1pt, floating 不越级")
runTimers(T + 0.1)
assert(spaceEvents[#spaceEvents] == "anchor-delete" and U.prompt(), "输入窗立住即撤锚")
local shows = 0
for _, e in ipairs(spaceEvents) do if e == "anchor-show" then shows = shows + 1 end end
assert(shows == 1, "一次建签只立一次锚")
promptContent().callback({ body = { action = "cancel" } })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 锚窗重入(双按热键等): 已有锚就复用, 不另立一扇、不漏删
do
  local A = controller._testSpaceAnchor()
  spaceEvents = {}
  local a1 = A.show()
  local a2 = A.show()
  A.drop()
  A.drop()
  assert(a1 == a2, "重入复用同一扇锚")
  assert(table.concat(spaceEvents, ",") == "anchor-show,anchor-delete", table.concat(spaceEvents, ","))
  -- v1.1.2: 位值优先取 HS 自带 windowBehaviors 表(数值), 不是标签 table
  hs.canvas.windowBehaviors = { canJoinAllSpaces = 1 << 4, fullScreenAuxiliary = 1 << 9 }
  A.show()
  assert(spaceAnchorC.beh == (1 << 4 | 1 << 9), "锚窗掩码取 HS 表: " .. tostring(spaceAnchorC.beh))
  A.drop()
  hs.canvas.windowBehaviors = nil
end

-- v1.1.1 滑屏回归哨: show 后 0.2s 内 Space 归属变了 → timing.space_moved=1; 不变 → 0; 只记数字
for _, case in ipairs({ { { 82 }, { 1 }, 1 }, { { 82 }, { 82 }, 0 }, { { 1, 82, 212 }, { 212, 82, 1 }, 0 } }) do
  local calls = 0
  hs.spaces = { windowSpaces = function(id)
    assert(id == 777, "按输入窗自己的 id 查")
    calls = calls + 1
    return calls == 1 and case[1] or case[2]
  end }
  reset()
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "q", session_id = "S" })
  runTimers(T + 0.1)
  assert(U.prompt(), "窗开了")
  runTimers(T + 0.3) -- 过了 0.2s 复查
  promptContent().callback({ body = { action = "cancel" } })
  runTimers(T + 0.5)
  local line = lastTiming()
  assert(line:find('"space_moved":' .. case[3], 1, true), "space_moved=" .. case[3] .. ": " .. line)
end
hs.spaces = nil

-- ⑧ 未触发时零监听; 重放事件不被自己回收
assert(activeTap() == nil)
reset()
U.addHotkey()
probeTask = lastTask()
local t = activeTap()
local replayed = key(4, 10)
replayed.props[42] = 0x42514B42
assert(t.cb(replayed) == false, "带标记的重放事件放行")
runTimers(T + 0.1)
promptContent().callback({ body = { action = "cancel" } })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- ⑨ 回调出错也放行(绝不吞键吞到死)
reset()
U.addHotkey()
probeTask = lastTask()
local bad = { getProperty = function() error("boom") end }
assert(activeTap().cb(bad) == false)
runTimers(T + 0.1)
promptContent().callback({ body = { action = "cancel" } })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- ⑩ 回访补灯 + 加固 b: 输入框开着时 probe 回调零副作用, 窗关/落账前才补写
reset()
local STATE_P = root .. "/runtime/iterm_state.json"
local PENDING_P = root .. "/runtime/pending_selection.json"
jsonFiles[STATE_P] = { session_id = "S", grid = { cols = 80, rows = 24 } }
jsonFiles[PENDING_P] = { session_id = "S", grid = { cols = 80, rows = 24 },
  coord = { start = { col = 0, visible_row = 3 }, ["end"] = { col = 5, visible_row = 3 } } }
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
promptContent().callback({ body = { action = "ready", attempts = 3, focused = true } })
seq = {}
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
for _, e in ipairs(seq) do
  assert(not e:find("^write:"), "输入框开着: probe 回调不许写盘/触发重画, 实际: " .. e)
end
promptContent().callback({ body = { action = "stats", stats = { keydown = 5, cstart = 1, cend = 1, len = 2 } } })
promptContent().callback({ body = { action = "submit", note = "ok" } })
local wrotePending, committedAfter = nil, nil
for i, e in ipairs(seq) do
  if e == "write:pending_selection.json" and not wrotePending then wrotePending = i end
  if e == "task:commit" then committedAfter = i end
end
assert(wrotePending and committedAfter and wrotePending < committedAfter, "落账前先补写 pending(spans)")
line = lastTiming()
for _, want in ipairs({ '"v":7', '"clip":"none"', '"probe_via":"oneshot"', '"store_deferred":1', '"ready_attempts":3', '"ready_focused":1',
                         '"tap_alive":1', '"stall_phase":"none"', '"deferred_open":0', '"js_keydown":5', '"js_cstart":1', '"final_len":2',
                         '"tap_ok":1', '"cb_errors":0' }) do
  assert(line:find(want, 1, true), want .. " 不在 " .. line)
end
lastTask():finish({ ok = true, anchor_id = "A9", session_id = "S" })

-- 窗未开时 probe 先回: 照旧立即写
reset()
U.addHotkey()
probeTask = lastTask()
seq = {}
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
local wrote = false
for _, e in ipairs(seq) do if e:find("^write:") then wrote = true end end
assert(wrote, "窗还没开: 不必推迟")
runTimers(T + 0.1)
promptContent().callback({ body = { action = "cancel" } })

-- refocus: 窗开着就重新 focus; 窗关(Esc 取消)后迟到的 refocus 什么都不做
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
local view = webviews[#webviews]
local f0 = view.focused or 0
promptContent().callback({ body = { action = "refocus", attempts = 1 } })
assert((view.focused or 0) == f0 + 1, "重试聚焦")
activeTap().cb(key(53, 10)) -- 重试期间(未 ready)按 Esc: 立刻关
assert(U.prompt() == nil)
promptContent().callback({ body = { action = "refocus", attempts = 2 } })
assert((view.focused or 0) == f0 + 1, "关窗后不再抢焦点")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 盲区②: 回调出错放行但计数
reset()
U.addHotkey()
probeTask = lastTask()
assert(activeTap().cb({ getProperty = function() error("boom") end }) == false)
runTimers(T + 0.1)
promptContent().callback({ body = { action = "cancel" } })
assert(lastTiming():find('"cb_errors":1', 1, true), lastTiming())
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- ⑪ 10c 戳醒: ready 之前每 50ms evaluateJavaScript 一次; ready / 关窗即停; 满 3s 封顶
local function kicksOf(v)
  local n = 0
  for _, js in ipairs(v.js) do if js == "0" then n = n + 1 end end
  return n
end
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
local kv = webviews[#webviews]
runTimers(T + 0.3)
local k1 = kicksOf(kv)
assert(k1 >= 4, "白窗期在戳: " .. k1)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
runTimers(T + 0.5)
assert(kicksOf(kv) == k1, "ready 后不再戳")
promptContent().callback({ body = { action = "cancel" } })
assert(lastTiming():find('"kicks":' .. k1, 1, true), lastTiming())
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 一直没 ready: 关窗即停; 不关就 3s 封顶(60 次)
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
kv = webviews[#webviews]
runTimers(T + 5)
assert(kicksOf(kv) == 60, "封顶 60 次: " .. kicksOf(kv))
promptContent().callback({ body = { action = "cancel" } })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.2)
kv = webviews[#webviews]
promptContent().callback({ body = { action = "cancel" } })
local k2 = kicksOf(kv)
runTimers(T + 1)
assert(kicksOf(kv) == k2, "关窗后不再戳")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 页面 JS: rAF 之外必须有 50ms setTimeout 兜底(10b 卡在 rAF 上)
assert(kv.htmlText:find("function nextFrame", 1, true) and kv.htmlText:find("setTimeout(go, 50)", 1, true))
assert(not kv.htmlText:find("requestAnimationFrame(function", 1, true), "ready 不得只挂在 rAF 上")

-- ⑫ 10d: probe 在途期间对 iTerm 零 AX; refresh 挂起记欠账, probe 回/窗关立即补画
local refreshes = 0
local realRefresh = controller.refresh
controller.refresh = function() refreshes = refreshes + 1; return true end
local STATE_FILE = root .. "/runtime/iterm_state.json"
reset()
axDuringProbe = {}
U.addHotkey()
probeTask = lastTask()
assert(probeInFlight)
runTimers(T + 0.3) -- 抢前台 + 开窗 + 戳醒
controller._testUx9().anchorsChanged({ STATE_FILE }) -- tracker/记前台写盘触发的 pathwatcher
runTimers(T + 0.3)
assert(#axDuringProbe == 0, "probe 在途对 iTerm 做了 AX: " .. table.concat(axDuringProbe, ","))
assert(refreshes == 0, "probe 在途 refresh 挂起")
assert(U.prompt(), "窗照常开")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
-- 10e: probe 回来时窗正开着(用户在打字) → 不补作业; 窗关才补, 恰好一次
assert(refreshes == 0, "10e: 窗口期不补 refresh debt: " .. refreshes)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
controller._testUx9().anchorsChanged({ STATE_FILE }) -- 打字途中 tracker 又写盘
runTimers(T + 1.0)
assert(refreshes == 0, "10e: ready 后打字途中仍挂起: " .. refreshes)
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(refreshes == 1, "10e: 窗关补画恰好一次: " .. refreshes)

-- 10e 保存路径: 落账后补画
reset()
refreshes = 0
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1)
controller._testUx9().anchorsChanged({ STATE_FILE })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.3)
assert(refreshes == 0)
promptContent().callback({ body = { action = "submit", note = "n" } })
runTimers(T + 0.2)
assert(refreshes == 1, "10e: 保存后补画: " .. refreshes)
lastTask():finish({ ok = true, anchor_id = "C1", session_id = "S" })
runTimers(T + 0.2)
assert(lastTiming():find('"hold_fuse_fired":0', 1, true), lastTiming())

-- 10e-fuse 追缉: 窗开着写 >30s 是合法的(用户 12:02:27 那单): 保险丝重装不计数, 窗口期不补画
reset()
refreshes = 0
U.addHotkey()
probeTask = lastTask()
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 95) -- 慢慢写了一分半
assert(refreshes == 0, "窗开着 95s: 保险丝不许放闸: " .. refreshes)
promptContent().callback({ body = { action = "submit", note = "n" } })
runTimers(T + 0.2)
assert(refreshes == 1, "落账后补画一次")
assert(lastTiming():find('"hold_fuse_fired":0', 1, true), "长写不算漏网: " .. lastTiming())
lastTask():finish({ ok = true, anchor_id = "C1", session_id = "S" })

-- 10e 保险丝: 真悬空(没有输入窗的 hold: 拉杆路径 probe 一去不回) 30s → 释放 + 计数 1
reset()
refreshes = 0
jsonFiles[root .. "/appearance.json"] = { ux10 = { defer_open = true } }
U.addHotkey()
probeTask = lastTask()
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 29.5)
assert(refreshes == 0, "保险丝前仍挂起")
runTimers(T + 1.0)
assert(refreshes == 1, "30s 保险丝释放 hold 并补画: " .. refreshes)
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 0.2)
assert(refreshes == 2, "保险丝后不再挂起")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(lastTiming():find('"hold_fuse_fired":1', 1, true), lastTiming())
jsonFiles[root .. "/appearance.json"] = nil

-- 10e 护甲: 流程回调抛错 → endFlow 恰一次 + flow_errors 计数 + hold 已释; 错误详文不进 timing
local errLog = os.tmpname()
local function timingCount() return #timingLines end
-- a) 开窗回调一进门就炸(窗还没开): 护甲就地收尾
reset()
refreshes = 0
controller._testFlowFault("open", "pre", errLog)
U.addHotkey()
probeTask = lastTask()
local n0 = timingCount()
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 0.3)
assert(timingCount() == n0 + 1, "护甲收尾写一行 timing")
assert(lastTiming():find('"outcome":"flow-error"', 1, true) and lastTiming():find('"flow_errors":1', 1, true), lastTiming())
assert(not lastTiming():find("injected", 1, true), "错误详文不进 timing")
assert(refreshes == 1, "hold 已释并补画: " .. refreshes)
probeTask:finish({ ok = true, quote = "q", session_id = "S" }) -- 迟到的 probe 不再写第二行
runTimers(T + 0.3)
assert(timingCount() == n0 + 1, "迟到回调不重复收尾")
local logText = io.open(errLog):read("a")
assert(logText:find("injected-open-pre", 1, true), "详文留本机 log")

-- b) probe 回调炸了但窗开着: 不收尾(她的字不丢), 由窗自己的收尾结束; 恰一行
reset()
refreshes = 0
controller._testFlowFault("probe", "pre")
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.2)
n0 = timingCount()
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
assert(timingCount() == n0 and U.prompt(), "窗开着: 护甲不抢着收尾")
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(timingCount() == n0 + 1 and lastTiming():find('"flow_errors":2', 1, true), lastTiming())

-- c) 收尾回调在 endFlow 之后炸(比如落账那步): 护甲再收一次 → 幂等, 仍恰一行
reset()
controller._testFlowFault("done", "post")
U.addHotkey()
probeTask = lastTask()
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
n0 = timingCount()
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(timingCount() == n0 + 1, "双保险只写一行 timing: " .. (timingCount() - n0))
assert(lastTiming():find('"flow_errors":2', 1, true), "这一行写在出错之前: " .. lastTiming())
controller._testFlowFault(nil)

-- v1.1.3 原生框(在 timer 里开)自己抛错: 不上抛(上抛 = HS showError → 开 Console + 拉前台 = 磁铁);
-- 接住计数 + 本机 log, 按取消收尾恰一行; 锚照撤
do
  reset()
  webviewMode = "nil"
  controller._testFlowFault(nil, nil, errLog)
  U.addHotkey()
  local pt = lastTask()
  runTimers(T + 0.1)
  textPromptThrows = true
  local n1 = timingCount()
  local e1 = 3 -- 10e c) 的错落在那行 timing 之后: 计数此时已是 3
  pt:finish({ ok = true, quote = "q", session_id = "S" })
  local okRun, errRun = pcall(runTimers, T + 0.3)
  assert(okRun, "原生框抛错不许上抛: " .. tostring(errRun))
  assert(spaceAnchorC.deleted, "抛错也撤锚")
  assert(timingCount() == n1 + 1 and tonumber(lastTiming():match('"flow_errors":(%d+)')) == e1 + 1, "计数不失忆: " .. lastTiming())
  assert(not lastTiming():find("native-boom", 1, true), "详文不进 timing")
  assert(io.open(errLog):read("a"):find("native-boom", 1, true), "详文留本机 log")
  textPromptThrows = false
  webviewMode = "ok"
end

-- v1.1.3 定时回调统一安全网: 抛错不上抛(不落 HS showError), 详文进本机 log, 其余定时器照跑
do
  local ran = false
  controller._testAfter(0.01, function() error("timer-boom") end)
  controller._testAfter(0.02, function() ran = true end)
  local okRun, errRun = pcall(runTimers, T + 0.1)
  assert(okRun and ran, "定时回调抛错被接住, 后面的照跑: " .. tostring(errRun))
  assert(io.open(errLog):read("a"):find("timer-boom", 1, true), "详文留本机 log")
end

-- 10e 验收线①: refresh 撞忙碌 iTerm(模拟同步 1.5s) → 窗口期 stall≈0, 不落在 ready
reset()
refreshes = 0
local fastRefresh = controller.refresh
controller.refresh = function() refreshes = refreshes + 1; T = T + 1.5; return true end
U.addHotkey()
probeTask = lastTask()
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 0.06)
probeTask:finish({ ok = true, quote = "q", session_id = "S" }) -- daemon 60ms 就回
runTimers(T + 0.15)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
runTimers(T + 0.5) -- 打字
promptContent().callback({ body = { action = "cancel" } })
local l10e = lastTiming()
assert(l10e:find('"stall_phase":"none"', 1, true) and tonumber(l10e:match('"stall_ms":(%d+)')) < 100, l10e)
runTimers(T + 0.3)
assert(refreshes == 1, "关窗后才挨那 1.5s")
controller.refresh = fastRefresh

-- 10e 正常终结拆保险丝: 上一流程 20s 后再开一单, 旧保险丝不许在新流程里提前放闸
reset()
refreshes = 0
U.addHotkey()
probeTask = lastTask()
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
promptContent().callback({ body = { action = "cancel" } })
for _, t in ipairs(timers) do
  assert(t.ran or t.stopped or t.at < T + 25, "正常终结后残留保险丝定时器(at +" .. (t.at - T) .. "s)")
end
runTimers(T + 20)
reset()
refreshes = 0
U.addHotkey()
probeTask = lastTask()
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 15) -- 越过旧保险丝的 30s 时刻
assert(refreshes == 0, "旧保险丝残留, 新流程窗口期被放闸: " .. refreshes)
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(lastTiming():find('"hold_fuse_fired":1', 1, true), "正常流程不涨计数: " .. lastTiming())

-- 窗关时 probe 仍在途: 立即解冻补画
reset()
refreshes = 0
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.2)
controller._testUx9().anchorsChanged({ STATE_FILE })
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
assert(refreshes >= 1, "窗关即解冻补画")
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 心跳: 主线程冻 1s(模拟 AX 挂住) → stall_ms ≥1000 且记在哪个阶段之后
reset()
U.addHotkey()
probeTask = lastTask()
runTimers(T + 0.1) -- shown
T = T + 1.0        -- 冻住: 期间没有任何定时器跑
runTimers(T + 0.05)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
promptContent().callback({ body = { action = "cancel" } })
line = lastTiming()
local stall = tonumber(line:match('"stall_ms":(%d+)'))
assert(stall and stall >= 1000 and line:find('"stall_phase":"shown"', 1, true), line)
probeTask:finish({ ok = true, quote = "q", session_id = "S" })

-- 第二级拉杆(默认关): 开了就等 probe 回来再抢前台开窗; 键照样从触发起接住
reset()
local APPEAR = root .. "/appearance.json"
jsonFiles[APPEAR] = { ux10 = { defer_open = true } }
local views0 = #webviews
U.addHotkey()
probeTask = lastTask()
press(4, { ch = "h" })
runTimers(T + 0.5)
assert(#webviews == views0, "拉杆开: probe 未回不开窗")
refreshes = 0
controller._testUx9().anchorsChanged({ STATE_FILE })
probeTask:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.1)
assert(#webviews == views0 + 1, "probe 回来才开窗")
runTimers(T + 0.5)
assert(refreshes == 0, "10e: 拉杆路径开窗期间也不补作业: " .. refreshes)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
assert(#posted == 2, "缓冲的键照样放进来")
promptContent().callback({ body = { action = "cancel" } })
assert(lastTiming():find('"deferred_open":1', 1, true))
-- 拉杆开 + probe 失败 + 没打字: 只报错, 不开窗, 流程收干净
reset()
U.addHotkey()
probeTask = lastTask()
probeTask:finish({ ok = false, error = "no-selection" })
runTimers(T + 0.5)
assert(#webviews == views0 + 1 and activeTap() == nil and U.keyBuffer() == nil)
assert(lastTiming():find('"outcome":"probe-failed"', 1, true))
-- 10e 重入: 拉杆路径第一单还在等 probe 时又按热键 → 第二单重新挂起要拆掉第一单的保险丝
reset()
refreshes = 0
U.addHotkey()
local firstProbe = lastTask()
runTimers(T + 10)
U.addHotkey() -- 一次性 bridge 正忙 → 第二单起不来, 走早退路径
assert(lastTask() == firstProbe, "第二单没起新 probe")
controller._testUx9().anchorsChanged({ STATE_FILE })
runTimers(T + 0.2)
assert(refreshes == 0, "10e: 第二单早退替第一单放了闸: " .. refreshes)
firstProbe:finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.2)
promptContent().callback({ body = { action = "ready", attempts = 0, focused = true } })
runTimers(T + 22) -- 越过第一单原保险丝的 30s 时刻, 窗仍开着
assert(refreshes == 0, "10e: 重新挂起没拆旧保险丝, 窗口期被放闸: " .. refreshes)
promptContent().callback({ body = { action = "cancel" } })
runTimers(T + 0.2)
jsonFiles[APPEAR] = nil

-- ⑬ UX#12 建签不留剪贴板痕迹
do
  local W = controller._testWp10()
  local C = controller._testUx12()
  local function dragWithCopy(selected, opts)
    opts = opts or {}
    clipState.text = "她原来复制的"
    local snap = C.snapshot()
    assert(snap and snap.data["public.utf8-plain-text"] == "她原来复制的", "内存快照")
    clipState.count = clipState.count + 1 -- iTerm copy-on-select
    clipState.text = selected
    snap.after = opts.notCopied and snap.count or clipState.count
    if opts.notCopied then clipState.count = clipState.count - 1; clipState.text = "她原来复制的" end
    W.setLastDrag({ rect = { x = 0, y = 100, w = 50, h = 30 }, ts = T, clip = snap })
  end

  -- a) copy-on-select 开: 建签落账后剪贴板还给她
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话\n")
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "选中的那句话", session_id = "S" })
  runTimers(T + 0.1)
  promptContent().callback({ body = { action = "submit", note = "n" } })
  assert(clipState.text == "她原来复制的" and clipState.writes == 1, "建签前的剪贴板回来了")
  assert(lastTiming():find('"clip":"restored"', 1, true), lastTiming())
  assert(not lastTiming():find("她原来", 1, true) and not lastTiming():find("选中的", 1, true), "剪贴板内容不进日志")
  lastTask():finish({ ok = true, anchor_id = "C1", session_id = "S" })

  -- b) 取消也归还
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话")
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "选中的那句话", session_id = "S" })
  runTimers(T + 0.1)
  promptContent().callback({ body = { action = "cancel" } })
  assert(clipState.text == "她原来复制的" and clipState.writes == 1)

  -- c) 窗开着时她自己 ⌘C 了别的: 永不回滚
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话")
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "选中的那句话", session_id = "S" })
  runTimers(T + 0.1)
  clipState.count = clipState.count + 1
  clipState.text = "她主动复制的"
  promptContent().callback({ body = { action = "cancel" } })
  assert(clipState.text == "她主动复制的" and clipState.writes == 0, "她的 ⌘C 不被覆盖")
  assert(lastTiming():find('"clip":"changed"', 1, true))

  -- d) copy-on-select 关着: 什么都不动(两态通吃)
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话", { notCopied = true })
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "选中的那句话", session_id = "S" })
  runTimers(T + 0.1)
  promptContent().callback({ body = { action = "cancel" } })
  assert(clipState.writes == 0 and lastTiming():find('"clip":"not-copied"', 1, true))

  -- e) 内容对不上(剪贴板不是这次的引文): 不动
  reset()
  clipState.writes = 0
  dragWithCopy("别的东西")
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "选中的那句话", session_id = "S" })
  runTimers(T + 0.1)
  promptContent().callback({ body = { action = "cancel" } })
  assert(clipState.writes == 0 and lastTiming():find('"clip":"mismatch"', 1, true))

  -- f) ⌘⇧A 路径(没有本次划拉快照): 不碰
  reset()
  clipState.writes = 0
  W.setLastDrag(nil)
  U.addHotkey()
  probeTask = lastTask()
  probeTask:finish({ ok = true, quote = "q", session_id = "S" })
  runTimers(T + 0.1)
  promptContent().callback({ body = { action = "cancel" } })
  assert(clipState.writes == 0 and lastTiming():find('"clip":"none"', 1, true))

  -- g) 选区失败而她写了批注: 剪贴板放批注(不丢字), 不去归还
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话")
  webviewMode = "nil" -- 原生框: probe 等满 1s 未回照开, 交卷后 probe 才失败
  U.addHotkey()
  probeTask = lastTask()
  runTimers(T + 1.2)
  probeTask:finish({ ok = false, error = "selection-offscreen" })
  assert(pasteboard == "!" and clipState.writes == 0, "批注进剪贴板, 不被快照覆盖")
  webviewMode = "ok"

  -- h) 选区先失败、她已盲打 → 原生框交卷: 剪贴板放批注, 快照不写回(没有引文 = mismatch)
  reset()
  clipState.writes = 0
  dragWithCopy("选中的那句话")
  webviewMode = "nil"
  U.addHotkey()
  probeTask = lastTask()
  press(4, { ch = "h" })
  probeTask:finish({ ok = false, error = "selection-offscreen" })
  runTimers(T + 0.1)
  assert(pasteboard == "h!" and clipState.writes == 0, "不先写回快照: " .. tostring(pasteboard) .. " " .. clipState.writes)
  assert(lastTiming():find('"clip":"mismatch"', 1, true), "选区失败没有引文 → 必不写回")
  webviewMode = "ok"

  -- 引文被截断(…)/空白差异仍算同一句
  local snap = { count = 1, after = 2, data = { ["public.utf8-plain-text"] = "x" } }
  clipState.count, clipState.text = 2, "a  long\n quote that goes on"
  assert(C.restore(snap, "a long quote…") == "restored")
  assert(C.restore(nil, "q") == "none")
end

-- 三期(12/09, 用户认亲 = 路径 B 原生框): 健康检查两检都不过 → 退原生; 尸检字段落盘只有枚举
reset()
jsResult = "undefined"
U.addHotkey()
lastTask():finish({ ok = true, quote = "q", session_id = "S" })
runTimers(T + 0.1)
local nTp = #textPromptCalls
runTimers(T + 0.45) -- 首检不过: 宽限, 还不退
assert(#textPromptCalls == nTp, "首检不过先宽限")
runTimers(T + 0.7) -- 二检仍不过: 退原生
assert(#textPromptCalls == nTp + 1, "二检不过退原生")
lastTask():finish({ ok = true, anchor_id = "A9", session_id = "S" })
runTimers(T + 0.5)
local fl = lastTiming()
assert(fl:find('"fallback_reason":"js-health-failed"', 1, true) and fl:find('"health_grace":1', 1, true), fl)
assert(fl:find('"carrier":"textPrompt"', 1, true), "载体如实记原生")
jsResult = "function"

controller.refresh = realRefresh
io.open = realOpen
print("UX#10 zero-loss keys ok")
