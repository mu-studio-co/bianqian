-- UX#15 空划拉贴便签: 寄生在 UX#5 取证尾巴上。输入框带内空划拉 → 走 ⌘⇧S 同一条 send;
-- 非空选区 / ⌥ 划拉 / 上方划拉 / 无输入框 / 无便签 / 流程期 一律不触发; 剪贴板全程零接触。
-- 纯内存 mock, 不进活 HS。
-- —— 2026-12-03

local now = 100
local timers = {}
local posted = {}
local triggered = 0
local pasteCount = 0
local pasteText = ""
local pasteWrites = 0
local alerts = {}
local tasks = {}
local jsonWrites = {}

local Timer = {}
Timer.__index = Timer
function Timer:stop() self.stopped = true end

local Event = {}
Event.__index = Event
function Event:getType() return self.kind end
function Event:location() return self.point end
function Event:getFlags() return self.flags or {} end
function Event:getKeyCode() return self.keyCode end
function Event:getProperty(key) return (self.properties or {})[key] or 0 end
function Event:setProperty(key, value)
  self.properties = self.properties or {}
  self.properties[key] = value
  return self
end
function Event:post() table.insert(posted, self); return self end

local types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 4, keyUp = 5 }
local properties = { eventSourceUserData = 10, mouseEventClickState = 11, mouseEventWindowUnderMousePointer = 12 }

local app = { bundleID = function() return "com.googlecode.iterm2" end }
local window = {
  id = function() return 42 end,
  application = function() return app end,
  frame = function() return { x = 0, y = 0, w = 800, h = 600 } end,
}

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = {
    read = function() return nil end,
    write = function(v, path) jsonWrites[path] = v; return true end,
    decode = function(s) return load("return " .. s)() end,
  },
  alert = { show = function(text) table.insert(alerts, tostring(text)) end },
  pasteboard = {
    changeCount = function() return pasteCount end,
    getContents = function() return pasteText end,
    readAllData = function() return { ["public.utf8-plain-text"] = pasteText } end,
    writeAllData = function() pasteWrites = pasteWrites + 1 end,
    setContents = function() pasteWrites = pasteWrites + 1 end,
    clearContents = function() pasteWrites = pasteWrites + 1 end,
  },
  window = { focusedWindow = function() return window end, get = function() return nil end },
  timer = {
    secondsSinceEpoch = function() return now end,
    doAfter = function(delay, callback)
      local timer = setmetatable({ delay = delay, callback = callback }, Timer)
      table.insert(timers, timer)
      return timer
    end,
  },
  task = { new = function(path, cb, args)
    local t = { args = args, cb = cb }
    function t:start() return true end
    function t:isRunning() return false end
    table.insert(tasks, t)
    return t
  end },
  eventtap = {
    event = {
      types = types,
      properties = properties,
      newMouseEvent = function(kind, point, modifiers)
        return setmetatable({ kind = kind, point = { x = point.x, y = point.y },
                              modifiers = modifiers, properties = {} }, Event)
      end,
    },
  },
}

local function event(kind, x, y, flags)
  return setmetatable({
    kind = kind, point = { x = x, y = y }, flags = flags or {},
    properties = { [properties.eventSourceUserData] = 0, [properties.mouseEventClickState] = 1,
                   [properties.mouseEventWindowUnderMousePointer] = 42 },
  }, Event)
end

local function runPending(skip)
  local ran = true
  while ran do
    ran = false
    for _, timer in ipairs(timers) do
      if not timer.ran and not timer.stopped and timer.delay < 1 and timer.delay ~= skip then
        timer.ran = true
        timer.callback()
        ran = true
      end
    end
  end
end

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
local U = controller._testUx15()

local evidence = { location = 0, length = 0 }
controller._testUx5SetEvidenceProvider(function() return evidence end)
controller._testUx5SetTrigger(function() triggered = triggered + 1 end)
local sends = 0
U.setSend(function() sends = sends + 1 end)
local diagPath = "/tmp/ux15-test-never-written.json" -- hs.json.write 是 mock, 不落盘
U.setDiagPath(diagPath)
local ringPath = "/tmp/ux5-ring-test-never-written.json"
U.setRingPath(ringPath)

-- 几何: 窗 0,0 800×600; 单元格 20px, 顶边 0; CC 输入框框线在视口第 26、28 行 → 带 y∈[520,580)
local GEOMETRY = { frame = { x = 0, y = 0, w = 800, h = 600 }, top = 0, cellH = 20, rows = 30 }
local function tracker(extra)
  local t = { active = true, anchors = { a1 = { status = "visible" } }, input_top = 26, input_bottom = 28 }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end
U.setGeometry(GEOMETRY)
U.setTracker(tracker())

local function swipe(x0, y0, x1, y1, opts)
  opts = opts or {}
  evidence = opts.beforeEvidence or { location = 0, length = 0 }
  local down = controller._testUx5HandleEvent(event(types.leftMouseDown, x0, y0, opts.flags))
  if not down then return false end
  controller._testUx5HandleEvent(event(types.leftMouseDragged, x1, y1, opts.flags))
  if opts.afterEvidence ~= nil then evidence = opts.afterEvidence or nil end
  if opts.copy then pasteCount = pasteCount + 1; pasteText = opts.copy end
  controller._testUx5HandleEvent(event(types.leftMouseUp, x1, y1, opts.flags))
  if opts.lateCopy then
    runPending(0.25) -- 取证跑完, 自动复制还没到
    pasteCount = pasteCount + 1; pasteText = opts.lateCopy
  end
  runPending()
  return true
end
local function c(kind) return U.counts()[kind] or 0 end

-- ① 输入框带内空划拉 → send 一次, 不回车(只走 send), 不武装 Enter 建签, 剪贴板零接触
local count0 = pasteCount
assert(swipe(100, 550, 300, 552))
assert(sends == 1, "带内空划拉贴入: " .. sends)
assert(c("fired") == 1)
assert(controller._testUx5State().confirmArmed == false and triggered == 0, "不武装建签")
assert(pasteCount == count0 and pasteWrites == 0, "剪贴板零接触(changeCount 不变)")

-- ② 去抖: 1s 内再划一次不重复贴
now = now + 0.5
assert(swipe(100, 550, 300, 550))
assert(sends == 1 and c("debounce") == 1, "1s 去抖")
now = now + 2

-- ③ 非空选区(AX 划出了字) → 走 UX#5 正常路径, 零触发; 计入 not-empty-ax 桶
assert(swipe(100, 550, 300, 550, { afterEvidence = { location = 5, length = 4 } }))
assert(sends == 1 and controller._testUx5State().confirmArmed == true, "非空选区照常武装建签")
assert(c("not-empty-ax") == 1)
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event)) -- Esc 撤
now = now + 2

-- ③b 旧选区还在、本次没改动它(AX 仍报非空) → UX#5 不武装, 但也不算空划拉
local ax0 = c("not-empty-ax")
assert(swipe(100, 550, 300, 550, { beforeEvidence = { location = 5, length = 4 } }))
assert(sends == 1 and controller._testUx5State().confirmArmed == false, "AX 仍有选区不贴")
assert(c("not-empty-ax") == ax0 + 1)
now = now + 2
-- AX 取证为空(nil, 读不到)→ 存疑不贴
local unk0 = c("ax-unknown")
assert(swipe(100, 550, 300, 550, { afterEvidence = false }))
assert(sends == 1 and c("ax-unknown") == unk0 + 1, "AX 存疑不贴")
now = now + 2

-- ④ copy-on-select 复制了内容(剪贴板变) → 非空, 零触发
assert(swipe(100, 550, 300, 550, { copy = "abc" }))
assert(sends == 1 and c("not-empty-pb") == 1, "剪贴板动了 = 非空")
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event))
now = now + 2
-- 计数变了但内容为空(UX#5 不武装) → 也不当空划拉
assert(swipe(100, 550, 300, 550, { copy = "" }))
assert(sends == 1 and c("not-empty-pb") == 2, "计数动了就不算空")
now = now + 2

-- ⑤ ⌥ 划拉: UX#5 tap 直接放行, 进不了手势
assert(swipe(100, 550, 300, 550, { flags = { alt = true } }) == false)
runPending()
assert(sends == 1, "⌥ 划拉永不触发")

-- ⑥ 屏幕上方划拉 / 从上方拖进输入带 → outside-zone
assert(swipe(100, 100, 300, 100))
assert(swipe(100, 100, 300, 550))
assert(sends == 1 and c("outside-zone") == 2, "两端都须在带内")
-- 带的边界: 第 28 行(框线)底边 580 以外不算
assert(swipe(100, 585, 300, 585))
assert(sends == 1 and c("outside-zone") == 3)

-- ⑦ tracker 没找到输入框 → 不兜底
local noBox = tracker(); noBox.input_top, noBox.input_bottom = nil, nil
U.setTracker(noBox)
assert(swipe(100, 550, 300, 550))
assert(sends == 1 and c("no-input-row") == 1, "找不到输入框不触发")

-- ⑧ 账里没便签 → 静默无动作
U.setTracker(tracker({ anchors = {} }))
assert(swipe(100, 550, 300, 550))
assert(sends == 1 and c("no-notes") == 1, "无便签无动作")
U.setTracker(tracker())

-- ⑨ 流程期(输入窗 / refreshHold / dialogGuard)不触发
-- UX#16: busy 按拦路的闸分桶(busy-hold / busy-guard), 下次"重载才好"能看出哪个闸僵了
for _, case in ipairs({ { { prompt = { frame = { x = 0, y = 0, w = 1, h = 1 }, hasText = true } }, "busy-prompt" },
                        { { hold = true }, "busy-hold" }, { { guard = true }, "busy-guard" } }) do
  U.setFlow(case[1])
  local busy0 = c(case[2])
  if swipe(100, 550, 300, 550) then
    assert(sends == 1 and c(case[2]) == busy0 + 1, "流程期不触发: " .. case[2])
  end
  U.setFlow({})
end
assert(sends == 1 and c("busy-hold") == 1 and c("busy-guard") == 1 and c("busy") == 0,
  "hold / guard 各记一次且分桶(输入窗开着时 mouseDown 已被 UX#6 接走)")

-- ⑩ 回到正常: 照样能贴(上面各闸没有留下脏状态)
assert(swipe(100, 550, 300, 550))
assert(sends == 2 and c("fired") == 2)
assert(pasteWrites == 0, "全程没写过剪贴板")

-- ⑪ 真 send 路径: 与 ⌘⇧S 同一条 bridge send; 账空(竞态)静默, 其它错照报
U.setSend(nil)
local alerts0 = #alerts
U.send()
assert(#tasks == 1 and tasks[1].args[2] == "send", "走 bridge send")
tasks[1].cb(0, '{ ok = false, error = "empty-ledger" }', "")
assert(#alerts == alerts0, "账空静默")
U.send()
tasks[2].cb(0, '{ ok = false, error = "no-active-session" }', "")
assert(#alerts == alerts0 + 1, "其它错照报")

-- ⑬ UX#15b: 框里没有她的字(input_empty)时, 带内划拉只可能选中 CC 外框(❯ + nbsp / 横线)。
-- 真机翻车路径: 从 ❯ 起划 → AX 非空 + copy-on-select 复制 "❯ " → 旧版静默武装 Enter、不贴。
-- —— 2026-12-03
U.setSend(function() sends = sends + 1 end)
now = now + 5
U.setTracker(tracker({ input_empty = true }))
local s0, w0, cnt0 = sends, pasteWrites, pasteCount
assert(swipe(20, 550, 300, 550, { afterEvidence = { location = 9, length = 2 }, copy = "\u{276F}\u{a0}" }))
assert(sends == s0 + 1, "从 ❯ 起划也贴")
assert(controller._testUx5State().confirmArmed == false, "不武装 Enter(遮断误建签)")
assert(controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 36, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event)) == false and triggered == 0, "随后的 Enter 照常落给 CC")
assert(pasteWrites == w0 + 1 and c("clip-restored") == 1, "自动复制的外框按快照还回去")
assert(pasteCount == cnt0 + 1, "(计数只多 iTerm 那一下; 写回在 mock 里不加计数)")
-- 自动复制晚到: 0.25s 后再看一眼照样还
now = now + 2
w0 = pasteWrites
assert(swipe(20, 550, 300, 550, { afterEvidence = { location = 9, length = 2 }, lateCopy = "\u{276F}\u{a0}" }))
assert(sends == s0 + 2 and pasteWrites == w0 + 1 and c("clip-restored") == 2, "晚到的自动复制也还")
-- 剪贴板里不是外框(她别处复制了东西)→ 不还, 但照贴
now = now + 2
w0 = pasteWrites
assert(swipe(20, 550, 300, 550, { afterEvidence = { location = 9, length = 2 }, copy = "her own text" }))
assert(sends == s0 + 3 and pasteWrites == w0 and c("clip-mismatch") == 1, "内容不是外框不动剪贴板")
-- 没复制(copy-on-select 关着)→ 不写
now = now + 2
w0 = pasteWrites
assert(swipe(20, 550, 300, 550, { afterEvidence = { location = 9, length = 2 } }))
assert(sends == s0 + 4 and pasteWrites == w0 and c("clip-not-copied") >= 1)
-- 框外 / 无便签时外框选区也不武装? —— 框外是正常选字, 照常武装
now = now + 2
assert(swipe(20, 100, 300, 100, { afterEvidence = { location = 3, length = 9 } }))
assert(sends == s0 + 4 and controller._testUx5State().confirmArmed == true, "框外照常划拉建签")
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event))
-- 框里有她的草稿(input_empty=false): 照旧严格判空, 选中草稿 = 正常选字
now = now + 2
U.setTracker(tracker({ input_empty = false }))
assert(swipe(20, 550, 300, 550, { afterEvidence = { location = 9, length = 6 }, copy = "draft!" }))
assert(sends == s0 + 4 and controller._testUx5State().confirmArmed == true, "有草稿时选中的是内容, 不贴")
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event))
-- 有草稿、划在草稿后的空白(没选中东西)→ 严格判空通过, 照贴
now = now + 2
assert(swipe(400, 550, 600, 550))
assert(sends == s0 + 5, "草稿后的空白空划拉照贴")
U.setTracker(tracker())

-- ⑮ UX#15d 快路(协作者方案 12/07 + 评审剪贴板条款): 带内+空框+啥都没选中 →
-- 首拍取证失败即贴, 不等满 6×40ms; 晚到的 copy-on-select 仍按 UX#12 归还。
now = now + 2
U.setTracker(tracker({ input_empty = true }))
local fs0, ff0 = sends, c("fired")
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 550)))
controller._testUx5HandleEvent(event(types.leftMouseDragged, 300, 550))
controller._testUx5HandleEvent(event(types.leftMouseUp, 300, 550))
runPending(0.04) -- 只放行 0.06 首拍; 0.04 重试一个不许跑
assert(sends == fs0 + 1 and c("fired") == ff0 + 1, "空框空划拉首拍即贴, 不等 6 次取证")
assert(controller._testUx5State().confirmArmed == false, "快路不武装 Enter")
runPending()
-- 贴入已发车后 copy-on-select 才把外框送进剪贴板 → GiveBack 0.25s 晚到窗还回
now = now + 2
local fw0, fr0 = pasteWrites, c("clip-restored")
assert(swipe(100, 550, 300, 550, { lateCopy = "\u{276F}\u{a0}" }))
assert(sends == fs0 + 2, "快路照贴(无取证证据路径)")
assert(pasteWrites == fw0 + 1 and c("clip-restored") == fr0 + 1, "贴入后晚到的外框复制按 UX#12 契约还回")
-- 框里有草稿(input_empty=false): 不走快路, 仍满 6 拍严格判空
now = now + 2
U.setTracker(tracker({ input_empty = false }))
local fs1 = sends
evidence = { location = 0, length = 0 }
assert(controller._testUx5HandleEvent(event(types.leftMouseDown, 400, 550)))
controller._testUx5HandleEvent(event(types.leftMouseDragged, 600, 550))
controller._testUx5HandleEvent(event(types.leftMouseUp, 600, 550))
runPending(0.04)
assert(sends == fs1, "有草稿不走快路(首拍不贴)")
runPending()
assert(sends == fs1 + 1, "满 6 拍严格判空后照贴")
U.setTracker(tracker())

-- ⑯ UX#15e (用户截图案 12/07): 框里有草稿时划空白格——"非空选区"白条鉴定
now = now + 2
U.setTracker(tracker({ input_empty = false }))
-- a) 选中的是空白(空格/nbsp/NUL): 鉴定为白条 → 照贴, 不武装 Enter
controller._testUx15SetSelectedText(function() return "  \u{00a0}\x00  " end)
local es0 = sends
assert(swipe(100, 550, 300, 550, { afterEvidence = { location = 20, length = 5 } }))
assert(sends == es0 + 1, "草稿在框, 划空白照贴: " .. sends)
assert(controller._testUx5State().confirmArmed == false, "白条划拉不武装 Enter")
-- b) 选中的是真字(草稿内容): 走正常选字, 武装建签, 不贴——零回归
now = now + 2
controller._testUx15SetSelectedText(function() return "hello" end)
assert(swipe(100, 550, 300, 550, { afterEvidence = { location = 3, length = 5 } }))
assert(sends == es0 + 1 and controller._testUx5State().confirmArmed == true,
  "选中真字照常武装, 不贴")
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event)) -- Esc 撤
-- c) AX 文本读不到, copy-on-select 恰好多一次且内容为空白 → 剪贴板代判, 照贴+归还
now = now + 2
controller._testUx15SetSelectedText(function() return nil end)
local ew0, er0 = pasteWrites, c("clip-restored")
assert(swipe(100, 550, 300, 550, { afterEvidence = { location = 9, length = 3 }, copy = "   " }))
assert(sends == es0 + 2, "AX 哑时剪贴板代判白条, 照贴")
assert(pasteWrites == ew0 + 1 and c("clip-restored") == er0 + 1, "自动复制的空白按快照还回")
-- d) AX 文本读不到且剪贴板没动 → 鉴定不出, 维持保守拒(not-empty-ax)
now = now + 2
local nea0 = c("not-empty-ax")
assert(swipe(100, 550, 300, 550, { afterEvidence = { location = 9, length = 3 } }))
assert(sends == es0 + 2 and c("not-empty-ax") == nea0 + 1, "无从鉴定时维持保守拒")
controller._testUx5HandleEvent(setmetatable({ kind = types.keyDown, keyCode = 53, flags = {},
  properties = { [properties.eventSourceUserData] = 0 } }, Event))
controller._testUx15SetSelectedText(nil)
U.setTracker(tracker())

-- ⑭ UX#15b 环形缓冲: 定长 20, 只 stage 枚举 + detail 枚举词 + zone + 时刻; 终态才落盘
now = now + 2
controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100, { alt = true }))
local ring = U.ring()
assert(#ring <= 20, "定长")
local last = ring[#ring]
assert(last.stage == "mouse-down-rejected" and last.detail == "modifier-present", "被拦有名有姓")
local down = event(types.leftMouseDown, 900, 900)
down.properties[properties.mouseEventWindowUnderMousePointer] = 99
controller._testUx5HandleEvent(down)
last = U.ring()[#U.ring()]
assert(last.detail == "window-id-mismatch", "detail 只留开头枚举词, 坐标/窗号不进: " .. tostring(last.detail))
local EV = "^fa[ihon]%-fw[ihon]%-pw[ihon]%-in[01n]%-np[01]%-cd[01]%-g[01][01][01]$"
-- UX#16: 拒单带焦点现场枚举(前台/焦点窗/指针下窗所属、点在不在框内、我方窗、三闸)
assert(last.ev and last.ev:match(EV), "mismatch 带现场: " .. tostring(last.ev))
assert(last.ev:find("fwi-pwn-in0", 1, true), "焦点窗是 iTerm、指针下认不出、点在框外: " .. last.ev)
local disk = jsonWrites[ringPath]
assert(disk and disk.ring[#disk.ring].detail == "window-id-mismatch", "终态落盘")
assert(disk.ring[#disk.ring].ev == last.ev, "现场随终态落盘")
-- 焦点窗不是 iTerm(Split View 下 AXFocusedWindow 拿空等): no-frontmost-iterm 也带现场
do
  local savedFocused = hs.window.focusedWindow
  hs.window.focusedWindow = function() return nil end
  controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100))
  local r = U.ring()[#U.ring()]
  assert(r.detail == "no-frontmost-iterm" and r.ev and r.ev:match(EV), tostring(r.ev))
  assert(r.ev:find("fwn-pwn-inn", 1, true), "焦点窗为空 → fwn / inn: " .. r.ev)
  -- 三闸各占一位(notePrompt | refreshHold | dialogGuard): 只开 hold → g010, 只开 guard → g001
  U.setFlow({ hold = true })
  controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100))
  assert(U.ring()[#U.ring()].ev:match("%-g010$"), U.ring()[#U.ring()].ev)
  U.setFlow({ guard = true })
  controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100))
  assert(U.ring()[#U.ring()].ev:match("%-np0%-cd0%-g001$"), U.ring()[#U.ring()].ev)
  U.setFlow({})
  hs.window.focusedWindow = savedFocused
end
local zoned = false
for _, item in ipairs(disk.ring) do
  for k, v in pairs(item) do
    assert(k == "stage" or k == "detail" or k == "zone" or k == "ev" or k == "t", "环里只许五个字段: " .. k)
    if k == "t" then assert(type(v) == "number") else assert(type(v) == "string" and v:match("^[%a][%w%-]*$"), k .. "=" .. tostring(v)) end
  end
  if item.stage == "chrome-swipe" or item.stage == "verify-failed" or item.stage == "confirm-armed" then
    zoned = zoned or item.zone ~= nil
  end
end
assert(zoned, "松手后的终态带 zone")
for _ = 1, 30 do controller._testUx5HandleEvent(event(types.leftMouseDown, 100, 100, { alt = true })) end
assert(#U.ring() == 20, "满了就挤掉最旧的")

-- ⑫ 诊断: 只有 枚举→数字
local diag = jsonWrites[diagPath]
assert(diag and type(diag.counts) == "table")
for k, v in pairs(diag.counts) do
  assert(type(k) == "string" and k:match("^[a-z%-]+$") and type(v) == "number", "诊断只许枚举→数字: " .. tostring(k))
end

print("UX#15 empty swipe ok")
