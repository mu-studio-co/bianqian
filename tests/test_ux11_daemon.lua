-- UX#11 常驻 bridge 客户端契约: 行协议按 id 分发 / 超时与失联兜底 / commit 绝不重放 / 退避重启。
-- 纯内存 mock, 不进活 HS, 不起真进程。
-- —— 2026-12-02

local T = 1000.0
local timers, tasks, alerts = {}, {}, {}
local pasteboard
local encoded, decoded = {}, {}
local nEnc = 0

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

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = {
    read = function() return nil end,
    write = function() return true end,
    encode = function(t)
      nEnc = nEnc + 1
      local key = "REQ" .. nEnc
      encoded[key] = t
      return key
    end,
    decode = function(text)
      if decoded[text] then return decoded[text] end
      error("bad json")
    end,
  },
  alert = { show = function(text) table.insert(alerts, tostring(text)) end },
  pasteboard = { setContents = function(text) pasteboard = text end },
  timer = {
    secondsSinceEpoch = function() return T end,
    doAfter = function(delay, fn)
      local t = { at = T + delay, fn = fn }
      function t:stop() self.stopped = true end
      table.insert(timers, t)
      return t
    end,
  },
  task = { new = function(path, cb, a3, a4)
    local stream, args = nil, a3
    if type(a3) == "function" then stream, args = a3, a4 end
    local t = { path = path, cb = cb, stream = stream, args = args, running = false, input = {} }
    function t:start() self.running = true; return self end
    function t:isRunning() return self.running end
    function t:setInput(text) table.insert(self.input, text) end
    function t:terminate() self.terminated = true; self:exit() end
    function t:exit()
      if not self.running then return end
      self.running = false
      self.cb(0, "", "")
    end
    function t:say(chunk) self.stream(self, chunk, "") end
    table.insert(tasks, t)
    return t
  end },
  window = { focusedWindow = function() return nil end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
local U = controller._testUx11()
U.setRunning(true)

local function line(tbl)
  nEnc = nEnc + 1
  local key = "LINE" .. nEnc
  decoded[key] = tbl
  return key .. "\n"
end
local function lastReq(task)
  local raw = task.input[#task.input]
  return encoded[raw:gsub("\n$", "")]
end
local function oneshots(cmd)
  local n = 0
  for _, t in ipairs(tasks) do
    if t.args and t.args[2] == cmd then n = n + 1 end
  end
  return n
end

-- ① 起守护进程: args = {bridge, "serve"}; 不重复起
assert(U.startDaemon())
local d = tasks[#tasks]
assert(d.args[2] == "serve" and d.stream, "serve + streaming 回调")
assert(U.startDaemon() == false and #tasks == 1, "已在跑: 不重复起")

-- ② 没 ready 前: probe 直接走一次性
local via, got = nil, nil
U.runBridgeFast({ "probe" }, function(r) got = r end, function(k) via = k end)
assert(via == "oneshot" and oneshots("probe") == 1, "未 ready → oneshot")
local function finishOneshot(t) t.running = false; t.cb(0, "", "") end
finishOneshot(tasks[#tasks])

-- ③ ready 后走守护进程; 半行分包 + 乱序回包都按 id 对上
d:say(line({ event = "ready" }))
local r1, r2, v1
U.runBridgeFast({ "probe", "--gesture", "{\"up_ago_ms\":5}" }, function(r) r1 = r end, function(k) v1 = k end)
local req1 = lastReq(d)
assert(req1.cmd == "probe" and req1.gesture == "{\"up_ago_ms\":5}" and req1.id)
U.runBridgeFast({ "probe" }, function(r) r2 = r end)
local req2 = lastReq(d)
assert(oneshots("probe") == 1, "ready 后不再起一次性")
local reply2 = line({ id = req2.id, result = { ok = true, quote = "B" } })
local reply1 = line({ id = req1.id, result = { ok = true, quote = "A", archived = 2 } })
d:say(reply2:sub(1, 3)) -- 半行
assert(r2 == nil)
d:say(reply2:sub(4) .. "garbage-not-json\n" .. reply1)
assert(r2.quote == "B" and r1.quote == "A" and v1 == "daemon", "乱序回包按 id 分发; 坏行忽略")
assert(alerts[#alerts]:find("Archived 2", 1, true), "归档提示照旧")

-- ④ probe 超时 2s → 退回一次性(幂等), 迟到回包不重复回调
local calls, viaT = 0, nil
U.runBridgeFast({ "probe" }, function() calls = calls + 1 end, function(k) viaT = k end)
local req3 = lastReq(d)
runTimers(T + 2.1)
assert(viaT == "fallback" and oneshots("probe") == 2, "超时退回一次性")
finishOneshot(tasks[#tasks]) -- 一次性那条回了(空输出 → empty-bridge-response, 也算一次回调)
d:say(line({ id = req3.id, result = { ok = true } }))
assert(calls == 1, "迟到的守护进程回包被丢弃: " .. calls)

-- ⑤ commit: 请求带 note/geom; 超时 → 杀掉卡死的守护进程, 回 commit-uncertain, 绝不起一次性 commit
local cres
U.runBridgeFast({ "commit", "--geom", "{\"vsource\":\"ax\"}", "--", "- 批注" }, function(r) cres = r end)
local creq = lastReq(d)
assert(creq.cmd == "commit" and creq.note == "- 批注" and creq.geom == "{\"vsource\":\"ax\"}")
runTimers(T + 8.1)
assert(cres.error == "commit-uncertain" and d.terminated, "超时: 判不确定 + 杀掉重启")
assert(oneshots("commit") == 0, "commit 绝不重放")

-- ⑥ 退避重启: 1s → 起来; 连续失败 2s、4s; 一次正常回话后清零
assert(U.daemon() == nil)
local restarts = U.restarts()
assert(restarts == 1)
runTimers(T + 1.05)
local d2 = tasks[#tasks]
assert(d2.args[2] == "serve" and U.daemon(), "1s 后重启")
d2:exit()
local before2 = #tasks
runTimers(T + 1.05)
assert(#tasks == before2 and U.daemon() == nil, "第二次要等 2s: 1s 时还不该起")
runTimers(T + 1.0)
local d3 = tasks[#tasks]
assert(d3 ~= d2 and d3.args[2] == "serve" and U.daemon())
d3:say(line({ event = "ready" }))
local ok3
U.runBridgeFast({ "probe" }, function(r) ok3 = r end)
d3:say(line({ id = lastReq(d3).id, result = { ok = true } }))
local _, backoff = U.restarts()
assert(ok3 and backoff == 1, "正常回话后退避清零")

-- ⑦ 失联(进程退出)时: 在途 probe 退回一次性; 在途 commit 判不确定且不重放
local pr, cr
U.runBridgeFast({ "probe" }, function(r) pr = r end)
U.runBridgeFast({ "commit", "--", "x" }, function(r) cr = r end)
local probesBefore, commitsBefore = oneshots("probe"), oneshots("commit")
d3:exit()
assert(oneshots("probe") == probesBefore + 1, "在途 probe 退回一次性")
finishOneshot(tasks[#tasks])
assert(cr and cr.error == "commit-uncertain" and oneshots("commit") == commitsBefore)

-- ⑧ stop: 杀掉, 不再重启
runTimers(T + 5)
local d4 = U.daemon()
assert(d4)
U.setRunning(false)
U.stopDaemon()
assert(U.daemon() == nil and tasks[#tasks].terminated)
local count = #tasks
runTimers(T + 60)
assert(#tasks == count, "stop 后不重启")

print("UX#11 daemon client ok")
