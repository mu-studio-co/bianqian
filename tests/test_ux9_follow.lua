-- UX#9 跟随丝滑化契约: 节流不饿死 / 平移复用 / 滚轮预测 + 校准为准 / 护栏。
-- 纯内存: 时钟、定时器、canvas、文件写全 mock; runtime 真文件一个不碰, 不进活 HS。
-- —— 2026-12-02

local T = 1000.0
local timers = {}
local created = {}
local writes = {}
local jsonWrites = {}

local Canvas = {}
Canvas.__index = Canvas
for _, n in ipairs({ "level", "behavior", "clickActivating" }) do
  Canvas[n] = function(self) return self end
end
function Canvas:mouseCallback(cb) self.cb = cb; return self end
function Canvas:appendElements(...) self.elements = { ... }; return self end
function Canvas:show() self.visible = true; return self end
function Canvas:hide() self.visible = false; return self end
function Canvas:delete() self.deleted = true; return self end
function Canvas:frame() return self.canvasFrame end
function Canvas:topLeft(p)
  self.moves = (self.moves or 0) + 1
  self.canvasFrame = { x = p.x, y = p.y, w = self.canvasFrame.w, h = self.canvasFrame.h }
  return self
end

local realOpen = io.open
io.open = function(path, mode)
  if type(path) == "string" and (path:find("/runtime/scroll_hint$") or path:find("/runtime/diag/")) then
    table.insert(writes, path)
    if mode == "r" then return nil end
    return { write = function() end, close = function() end }
  end
  return realOpen(path, mode)
end

local function runTimers(untilT)
  while true do
    table.sort(timers, function(a, b) return a.at < b.at end)
    local nextTimer = nil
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
  canvas = {
    windowLevels = { overlay = 1 },
    new = function(frame)
      local c = setmetatable({ canvasFrame = frame, elements = {} }, Canvas)
      table.insert(created, c)
      return c
    end,
  },
  timer = {
    secondsSinceEpoch = function() return T end,
    doAfter = function(delay, fn)
      local t = { at = T + delay, fn = fn, delay = delay }
      function t:stop() self.stopped = true end
      table.insert(timers, t)
      return t
    end,
  },
  eventtap = {
    new = function(types, cb)
      local tap = { cb = cb, types = types }
      function tap:start() self.running = true; return self end
      function tap:stop() self.running = false; return self end
      return tap
    end,
    event = {
      types = { leftMouseDown = 1, leftMouseDragged = 2, leftMouseUp = 3, keyDown = 4, keyUp = 5, scrollWheel = 22 },
      properties = { scrollWheelEventIsContinuous = 88, scrollWheelEventPointDeltaAxis1 = 96,
                     scrollWheelEventDeltaAxis1 = 11 },
    },
  },
  window = { focusedWindow = function() return nil end },
  alert = { show = function() end },
  json = { read = function() return nil end,
           write = function(v, path) jsonWrites[path] = v; return true end },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")
controller._testGlassPin(false) -- glass-ui 便签钉另由 test_glass_ui.lua 管, 这里保持一行一画布口径
local U = controller._testUx9()
U.setRunning(true)

local FRAME = { x = 100, y = 200, w = 720, h = 420 }
local CELL = (420 - 2 - 14) / 20 -- 常数几何(测试不给 metrics): top=2
local function anchor(id, row)
  return {
    id = id,
    coord = { start = { col = 11, visible_row = row }, ["end"] = { col = 27, visible_row = row } }, -- UX#16: 与 AX 对账
    quote = "q", note = "n",
    selection_spans = { version = 1, window_size = { w = 720, h = 420 },
      rows = { { visible_row = row, x = 100, w = 144, source = "AXBoundsForRange" } } },
  }
end
local ANCHORS = { anchor("a1", 8) }

local function stateWith(fv, delta, extra)
  local tracking = {
    session_id = "S", active = true, first_visible = fv, sampled_at = T,
    room_up = 20, room_down = 20,
    anchors = { a1 = { status = "visible", visible_delta = delta } },
  }
  for k, v in pairs(extra or {}) do tracking[k] = v end
  return { session_id = "S", grid = { cols = 80, rows = 20 }, scroll_tracking = tracking }
end

local function baseY(delta) return FRAME.y + 2 + (8 + delta) * CELL end
local function canvasOf(id) return U.state().canvases[id][1] end
local function near(a, b) return math.abs(a - b) < 0.05 end

local function wheel(units, opts)
  opts = opts or {}
  local ev = {
    getProperty = function(_, prop)
      if prop == 88 then return opts.continuous and 1 or 0 end
      if prop == 96 then return opts.continuous and units or 0 end
      if prop == 11 then return opts.continuous and 0 or units end
      return 0
    end,
    location = function() return opts.at or { x = FRAME.x + 50, y = FRAME.y + 50 } end,
  }
  return U.scroll(ev)
end

-- ① 节流不饿死: 14Hz 判决连续 2 秒, 每 ≤0.12s 必有一帧(旧 0.12s 尾沿防抖: 一帧不画)
do
  local refreshes = {}
  local realRefresh = controller.refresh
  controller.refresh = function() table.insert(refreshes, T); return true end
  local stop = T + 2.0
  while T < stop do
    U.anchorsChanged({ root .. "/runtime/iterm_state.json" })
    runTimers(T + 0.07)
  end
  runTimers(T + 0.2)
  assert(#refreshes >= 20, "持续滚动期间也要出帧, 实得 " .. #refreshes)
  local maxGap = 0
  for i = 2, #refreshes do maxGap = math.max(maxGap, refreshes[i] - refreshes[i - 1]) end
  assert(maxGap <= 0.12 + 1e-9, "帧间隔 " .. maxGap)
  for i = 2, #refreshes do assert(refreshes[i] - refreshes[i - 1] >= 0.05 - 1e-9, "合并: ≥50ms 一帧") end
  -- 一次落盘触发的多次 FSEvents 合成一帧
  refreshes = {}
  runTimers(T + 1)
  for _ = 1, 5 do U.anchorsChanged({ root .. "/runtime/iterm_state.json" }) end
  runTimers(T + 0.3)
  assert(#refreshes == 1, "同批事件合一帧")
  controller.refresh = realRefresh
end

-- ② 判决只改 delta → 平移复用, 不删不建
created = {}
assert(controller._testRender(FRAME, stateWith(100, 0), ANCHORS, {}))
assert(#created == 1)
local c1 = canvasOf("a1")
assert(near(c1:frame().y, baseY(0)))
assert(controller._testRender(FRAME, stateWith(102, -2), ANCHORS, {}))
assert(#created == 1 and canvasOf("a1") == c1 and not c1.deleted, "复用同一个 canvas")
assert(near(c1:frame().y, baseY(-2)), "平移到新判决位置")
-- 外观变了(选区宽度变) → 重建
local wider = { anchor("a1", 8) }
wider[1].selection_spans.rows[1].w = 200
assert(controller._testRender(FRAME, stateWith(102, -2), wider, {}))
assert(#created == 2 and c1.deleted, "外观变化必须重建")

-- ③ 滚轮预测: 鼠标滚轮 +3 行 → 立即整行下移 3 行; 不调任何 bridge
assert(controller._testRender(FRAME, stateWith(100, 0), ANCHORS, {}))
local c = canvasOf("a1")
local before = #created
assert(wheel(3) == false, "被动 tap: 永远放行")
assert(near(c:frame().y, baseY(3)), "预测下移 3 行: " .. c:frame().y)
assert(#created == before, "预测只挪不建")
local hinted = false
for _, w in ipairs(writes) do if w:find("scroll_hint$") then hinted = true end end
assert(hinted, "滚轮先导 tracker 提频")

-- ④ 冲突以校准为准: 预测 +3, tracker 说其实只滚了 2 行 → 落 +2, 预测清零
T = T + 0.05
assert(controller._testRender(FRAME, stateWith(98, 2), ANCHORS, {}))
assert(near(canvasOf("a1"):frame().y, baseY(2)), "校准为准")
assert(U.state().predictedDy == 0 and #U.state().events == 0)
-- 增益学到 2/3 方向(EMA 0.7/0.3 → 0.9)
assert(near(U.state().gain.line, 0.9), tostring(U.state().gain.line))

-- ⑤ 采样时刻之后的滚轮接着预测(不丢不重)
local tEarly = T + 0.01
T = tEarly
wheel(2)
T = T + 0.1
wheel(1)
local mid = T
local st = stateWith(96, 4) -- tracker 采样在两次滚轮之间, 只吃到第一笔
st.scroll_tracking.sampled_at = tEarly + 0.05
T = mid + 0.02
assert(controller._testRender(FRAME, st, ANCHORS, {}))
assert(#U.state().events == 1, "采样后的那一笔留着")
local rows = U.predictedRows()
assert(rows == 0 or rows == 1, "剩余 1 单位 × 增益, 向零截断")

-- ⑥ 超时回权威: 末次滚轮后 0.4s 没判决 → 回到判决位置
assert(controller._testRender(FRAME, stateWith(96, 4, { sampled_at = T + 1 }), ANCHORS, {}))
T = T + 1.1
wheel(5)
assert(not near(canvasOf("a1"):frame().y, baseY(4)), "预测在动")
runTimers(T + 0.5)
assert(near(canvasOf("a1"):frame().y, baseY(4)), "超时回到权威位置")

-- ⑦ 护栏: alternate / viewport_search / 撞底 / 窗外滚轮 / 无锚 都不猜
local function assertNoPredict(st2, units, opts, why)
  assert(controller._testRender(FRAME, st2, ANCHORS, {}))
  local y0 = canvasOf("a1"):frame().y
  wheel(units, opts)
  assert(near(canvasOf("a1"):frame().y, y0), why)
  runTimers(T + 0.5)
end
T = T + 2
assertNoPredict(stateWith(96, 4, { alternate_screen = true, sampled_at = T }), 3, nil, "alternate 不猜")
T = T + 1
assertNoPredict(stateWith(96, 4, { viewport_search = true, sampled_at = T }), 3, nil, "viewport_search 冷启动不猜")
T = T + 1
assertNoPredict(stateWith(96, 4, { room_down = 0, sampled_at = T }), -3, nil, "已在底部: 向下滚不猜")
T = T + 1
assertNoPredict(stateWith(96, 4, { room_up = 0, sampled_at = T }), 3, nil, "已在历史顶: 向上滚不猜")
T = T + 1
assertNoPredict(stateWith(96, 4, { sampled_at = T }), 3, { at = { x = 5, y = 5 } }, "窗外滚轮不猜")
T = T + 1
assertNoPredict(stateWith(96, 4, { active = false, sampled_at = T }), 3, nil, "tracker 不 active 不猜")
-- 撞底夹限: room_down=1 时向下最多 1 行
T = T + 1
assert(controller._testRender(FRAME, stateWith(96, 4, { room_down = 1, sampled_at = T }), ANCHORS, {}))
wheel(-5)
assert(near(canvasOf("a1"):frame().y, baseY(3)), "离底 1 行: 最多上移 1 行")
runTimers(T + 0.5)

-- ⑧ 滚出可视区的高亮藏起来(不画到窗外), 回来再现
T = T + 1
assert(controller._testRender(FRAME, stateWith(96, 4, { sampled_at = T }), ANCHORS, {}))
wheel(-14) -- 文字上移 14 行: 第 12 行 → -2, 出窗
assert(canvasOf("a1").visible == false, "出可视区即藏")
runTimers(T + 0.5)
assert(canvasOf("a1").visible == true, "回权威位置再现")

-- ⑨ 方向自校准: 连续三次反号观测 → 翻转方向; 离谱比例被夹限挡掉
do
  local gain = U.state().gain
  local sign0 = gain.sign
  local fv = 96
  for _ = 1, 3 do
    T = T + 1
    assert(controller._testRender(FRAME, stateWith(fv, 4, { sampled_at = T }), ANCHORS, {}))
    T = T + 0.01
    wheel(2)
    fv = fv + 2 -- 正滚轮却看到文字上移: 方向相反
    T = T + 0.05
    assert(controller._testRender(FRAME, stateWith(fv, 4, { sampled_at = T }), ANCHORS, {}))
  end
  assert(gain.sign == -sign0, "三次反号后翻转")
  local g0 = gain.line
  T = T + 1
  assert(controller._testRender(FRAME, stateWith(fv, 4, { sampled_at = T }), ANCHORS, {}))
  T = T + 0.01
  wheel(1)
  T = T + 0.05
  assert(controller._testRender(FRAME, stateWith(fv - 40 * gain.sign, 4, { sampled_at = T }), ANCHORS, {}))
  assert(gain.line == g0, "离谱比例(推屏混入)不学")
end

-- ⑩ 被动 tap: 回调出错也放行; 生命周期挂在 start/stop
local bad = { getProperty = function() error("boom") end, location = function() return nil end }
assert(U.scroll(bad) == false)
assert(U.startScrollTap() and U.state().scrollTap.running)
local types = U.state().scrollTap.types
assert(#types == 1 and types[1] == 22, "只听 scrollWheel, 不碰 UX#5 鼠标/键盘")
U.stopScrollTap()
assert(U.state().scrollTap == nil)

-- ⑪ 回访补灯: 每道保险各自计数; 被拦时滚轮先导照样发给 tracker; 计数落盘供导出
do
  local st = U.stats()
  local w0 = st.wheel
  U.setTracker({ isRunning = function() return true end })
  writes = {}
  T = T + 10
  assert(controller._testRender(FRAME, stateWith(96, 4, { viewport_search = true, sampled_at = T }), ANCHORS, {}))
  wheel(3)
  assert(st.wheel == w0 + 1 and (st.blocked["vp-cold"] or 0) >= 1, "9b: viewport 态冷启动计 vp-cold")
  local hinted2 = false
  for _, w in ipairs(writes) do if w:find("scroll_hint$") then hinted2 = true end end
  assert(hinted2, "预测被拦也要给 tracker 发滚轮先导")
  T = T + 1
  assert(controller._testRender(FRAME, stateWith(96, 4, { sampled_at = T }), ANCHORS, {}))
  local moved0 = st.moved
  wheel(2)
  assert(st.moved == moved0 + 1, "真平移计数")
  wheel(1, { at = { x = 1, y = 1 } })
  assert((st.blocked["outside-window"] or 0) >= 1)
  local saved = nil
  for path, v in pairs(jsonWrites) do if path:find("predict_stats%.json$") then saved = v end end
  assert(saved and saved.wheel >= 1 and type(saved.blocked) == "table" and saved.gain_sign, "计数落盘")
  for k, v in pairs(saved) do
    if k ~= "blocked" then assert(type(v) == "number", "落盘字段只许数字: " .. k) end
  end
  U.setTracker(nil)
  runTimers(T + 1)
end

-- ⑫ UX#9b: CC 全屏渲染(viewport 整屏搜)下的受限预测 —— 2026-12-03
do
  local st = U.stats()
  local scrollGain0 = U.state().gain.line
  -- viewport 态: first_visible 恒定、room 恒 0(alternate 无 scrollback), 位移只体现在 visible_delta
  local function vpState(deltas, extra)
    local anchorsT = {}
    for id, d in pairs(deltas) do anchorsT[id] = { status = "visible", visible_delta = d } end
    local tracking = { session_id = "S", active = true, viewport_search = true, first_visible = 100,
                       sampled_at = T, room_up = 0, room_down = 0, anchors = anchorsT }
    for k, v in pairs(extra or {}) do tracking[k] = v end
    return { session_id = "S", grid = { cols = 80, rows = 20 }, scroll_tracking = tracking }
  end
  local function verdict(deltas, extra, anchors)
    T = T + 0.1
    assert(controller._testRender(FRAME, vpState(deltas, extra), anchors or ANCHORS, {}))
  end
  T = T + 10
  verdict({ a1 = 0 })
  -- 冷启动: 头两次观测只学不挪
  local y0 = canvasOf("a1"):frame().y
  local cold0 = st.blocked["vp-cold"] or 0
  wheel(1)
  assert(near(canvasOf("a1"):frame().y, y0) and (st.blocked["vp-cold"] or 0) == cold0 + 1, "冷启动不挪")
  -- 冷启动期的滚轮落在判决采样之后(没被吃掉)→ 重画时也不许按它挪
  local tw = T
  T = T + 0.1
  assert(controller._testRender(FRAME, vpState({ a1 = 0 }, { sampled_at = tw - 0.05 }), ANCHORS, {}))
  assert(#U.state().events == 1 and near(canvasOf("a1"):frame().y, y0), "冷启动重画也不挪")
  verdict({ a1 = 3 }) -- CC 每格滚 3 行
  assert(U.vp().gain.obs == 1 and near(U.vp().gain.line, 3), "首个观测直接采信: " .. tostring(U.vp().gain.line))
  wheel(1)
  assert(near(canvasOf("a1"):frame().y, baseY(3)), "仍冷: 第二次观测前不挪")
  verdict({ a1 = 6 })
  assert(U.vp().gain.obs == 2 and near(U.vp().gain.line, 3))
  assert(U.state().gain.line == scrollGain0, "两桶分开: viewport 学习不碰普通滚动增益")
  -- 学会了: 滚 1 格 → 整行挪 3 行; room=0 不许夹住
  local moved0 = st.moved
  wheel(1)
  assert(near(canvasOf("a1"):frame().y, baseY(9)), "viewport 态预测挪 3 行: " .. canvasOf("a1"):frame().y)
  assert(st.moved == moved0 + 1)
  -- 判决为准: 实际只滚 2 → 落 8, 预测清零(预测永不写终位)
  verdict({ a1 = 8 })
  assert(near(canvasOf("a1"):frame().y, baseY(8)) and U.state().predictedDy == 0, "判决为准")
  -- 撞墙: 吃了滚轮锚没动 → 该方向停猜; 反向一滚即解除
  wheel(1)
  verdict({ a1 = 8 })
  assert(U.vp().wall == 1, "吃了滚轮没动 = 撞墙")
  local yw = canvasOf("a1"):frame().y
  local wall0 = st.blocked["vp-wall"] or 0
  wheel(1)
  assert(near(canvasOf("a1"):frame().y, yw) and st.blocked["vp-wall"] == wall0 + 1, "撞墙方向不猜")
  wheel(-1)
  assert(U.vp().wall == nil and not near(canvasOf("a1"):frame().y, yw), "反向解除并预测")
  runTimers(T + 0.5)
  -- 锚间不一致(CC 重排/推屏混入): 不学
  local TWO = { anchor("a1", 8), anchor("a2", 12) }
  verdict({ a1 = 0, a2 = 0 }, nil, TWO)
  local g0, obs0 = U.vp().gain.line, U.vp().gain.obs
  wheel(1)
  verdict({ a1 = 3, a2 = 2 }, nil, TWO)
  assert(U.vp().gain.line == g0 and U.vp().gain.obs == obs0, "锚间不一致不学")
  wheel(1)
  verdict({ a1 = 6, a2 = 5 }, nil, TWO)
  assert(U.vp().gain.obs == obs0 + 1, "一致才学")
  runTimers(T + 0.5)
  -- 底线不动: viewport 态下嵌套全屏(alternate_screen) / split 照拦
  verdict({ a1 = 0 }, { alternate_screen = true })
  local ya = canvasOf("a1") and canvasOf("a1"):frame().y
  local alt0 = st.blocked["alternate"] or 0
  wheel(1)
  assert((st.blocked["alternate"] or 0) == alt0 + 1, "嵌套全屏照拦")
  if ya then assert(near(canvasOf("a1"):frame().y, ya)) end
  verdict({ a1 = 0 }, { split = true })
  local sp0 = st.blocked["split"] or 0
  wheel(1)
  assert((st.blocked["split"] or 0) == sp0 + 1, "split 照拦")
  runTimers(T + 1)
end

-- ⑬ UX#9c: 到底连滚漂移有界 / 墙即刻刹车 / 欠冲预判墙(分桶计数) —— 2026-12-03
-- 视口 20 行: 封顶上限 floor(20×0.25)=5, 下限 3; 增益 3 行/格。锚在第 8 行, 往上滚(文字上移,
-- visible_delta 递减)才有足够行数可走, 所以主方向 S=-1。
do
  local st = U.stats()
  local S = -1
  local function vpState(d, extra)
    local tracking = { session_id = "S", active = true, viewport_search = true, first_visible = 100,
                       sampled_at = T, room_up = 0, room_down = 0,
                       anchors = { a1 = { status = "visible", visible_delta = d } } }
    for k, v in pairs(extra or {}) do tracking[k] = v end
    return { session_id = "S", grid = { cols = 80, rows = 20 }, scroll_tracking = tracking }
  end
  local function verdict(d, sampledAt)
    T = T + 0.1
    assert(controller._testRender(FRAME, vpState(d, sampledAt and { sampled_at = sampledAt } or nil), ANCHORS, {}))
  end
  local function y() return canvasOf("a1"):frame().y end
  local function rows() return (y() - baseY(0)) / CELL end
  T = T + 10 -- 近 1s 无实测: 封顶回到下限
  local d = 11
  verdict(d)
  U.vp().gain.line, U.vp().gain.sign = 3, 1 -- ⑫ 末尾数据可能带偏, 钉回 3
  -- a) 起滚首拍: 两格 = 6 行, 封在下限 3
  local cap0 = st.vp_cap_hits
  wheel(S); wheel(S)
  assert(near(y(), baseY(d + 3 * S)), "首拍封顶 3 行: " .. rows())
  assert(st.vp_cap_hits == cap0 + 1, "封顶计数")
  T = T + 0.05
  d = d + 6 * S
  verdict(d) -- CC 真走了 6 行: 近期峰值 6 → 封顶放开到 min(9, 5)=5
  assert(U.vp().wall == nil and near(U.vp().gain.line, 3))
  -- b) 中段匀速: 每拍一格, 跟随 3 行一行不少, 不碰封顶
  local moved0, capB = st.moved, st.vp_cap_hits
  for _ = 1, 2 do
    wheel(S)
    assert(near(y(), baseY(d + 3 * S)), "中段跟随不回退: " .. rows())
    T = T + 0.05
    d = d + 3 * S
    verdict(d)
  end
  assert(st.moved == moved0 + 2 and st.vp_cap_hits == capB, "中段 moved 不降、不触顶")
  -- c) 到底连滚: 一拍内连甩 4 格(12 行) → 漂移封在 5 行; 判决看到没动 → 记真墙,
  --    采样后还在路上的同向滚轮当场丢掉, 高亮即刻回位, 不等 0.4s 超时
  local hard0, under0 = st.vp_wall_hard, st.vp_wall_under
  T = T + 0.01 -- 采样时刻须晚于上一份判决, 否则当成同一份
  wheel(S)
  local ts = T
  T = T + 0.01
  wheel(S); wheel(S); wheel(S)
  assert(near(y(), baseY(d + 5 * S)), "漂移有界: 封在 5 行, 不是 12: " .. rows())
  T = T + 0.05
  verdict(d, ts)
  assert(U.vp().wall == S and st.vp_wall_hard == hard0 + 1 and st.vp_wall_under == under0, "真墙计数 wall=" .. tostring(U.vp().wall) .. " hard+" .. (st.vp_wall_hard - hard0) .. " under+" .. (st.vp_wall_under - under0) .. " ev=" .. #U.state().events)
  assert(#U.state().events == 0, "同向在途滚轮即刻丢掉")
  assert(near(y(), baseY(d)), "即刻回位, 不留漂移等超时: " .. rows())
  assert(st.vp_snap_max >= 5, "回位幅度入账: " .. st.vp_snap_max)
  local blk = st.blocked["vp-wall"] or 0
  wheel(S); wheel(S)
  assert(near(y(), baseY(d)) and st.blocked["vp-wall"] == blk + 2, "墙后同向不再漂")
  -- d) 欠冲预判墙: 吃了两格(预期 6 行)只走 1 行 → 贴墙, 下一拍不白等
  wheel(-S)
  assert(U.vp().wall == nil)
  T = T + 0.05
  d = d - 3 * S
  verdict(d)
  U.vp().gain.line = 3
  T = T + 0.01
  wheel(S); wheel(S)
  ts = T
  T = T + 0.01
  wheel(S) -- 采样后在途
  T = T + 0.05
  d = d + S
  verdict(d, ts)
  assert(U.vp().wall == S and st.vp_wall_under == under0 + 1 and st.vp_wall_hard == hard0 + 1, "欠冲记 under 桶")
  assert(#U.state().events == 0 and near(y(), baseY(d)), "欠冲墙同样即刻刹车: " .. rows())
  -- e) 判错自愈: 下一份判决看到真在动(滚轮其实到了 CC) → 墙自动解除, 照常预测
  T = T + 0.05
  d = d + 3 * S
  verdict(d)
  assert(U.vp().wall == nil, "实测在动: 预判墙自动解除")
  wheel(S)
  assert(not near(y(), baseY(d)), "解墙后照常跟随")
  runTimers(T + 1)
  -- f) 诊断落盘: 四个新字段都在且只是数字
  U.stopScrollTap()
  local saved
  for path, v in pairs(jsonWrites) do if path:find("predict_stats%.json$") then saved = v end end
  for _, k in ipairs({ "vp_cap_hits", "vp_wall_hard", "vp_wall_under", "vp_snap_max" }) do
    assert(type(saved[k]) == "number", "落盘字段: " .. k)
  end
end

-- glass-ui 二期(12/09): 钉悬停才现身——"顺手 show"的滚轮预测/平移复用两条路不许把没悬停的钉翻出来
do
  controller._testGlassPin(true)
  U.startScrollTap()
  runTimers(T + 2)
  T = T + 0.05
  assert(controller._testRender(FRAME, stateWith(100, 0), ANCHORS, {}))
  local items = U.state().items.a1
  local pinI
  for i, it in ipairs(items) do if it.pin then pinI = i end end
  assert(pinI, "钉在 items 里")
  local pin = U.state().canvases.a1[pinI]
  assert(not pin.visible, "平时不画钉")
  local x0 = pin:frame().y
  wheel(2)
  assert(not near(pin:frame().y, x0) and not pin.visible, "滚轮预测: 钉跟着挪, 但不现身")
  -- 滚出可视区再滚回(previous.hidden=true) → 判决平移复用: 高亮照现, 钉仍藏
  wheel(40)
  assert(U.state().canvases.a1[1].visible == false, "滚出可视区")
  T = T + 0.05
  assert(controller._testRender(FRAME, stateWith(100, 0), ANCHORS, {}))
  assert(U.state().canvases.a1[pinI] == pin, "平移复用同一个钉")
  assert(U.state().canvases.a1[1].visible == true and not pin.visible, "复用: 高亮回来, 钉不跟着现")
  -- 悬停中: 滚动预测时钉跟着现
  local row = U.state().canvases.a1[1]
  row.cb(row, "mouseEnter", "hit-a1-8")
  assert(pin.visible, "悬停现身")
  T = T + 0.05
  wheel(1)
  assert(pin.visible, "悬停中滚动: 钉照现")
  runTimers(T + 1)
  row.cb(row, "mouseExit", "hit-a1-8")
  runTimers(T + 1)
  assert(not pin.visible)
  U.stopScrollTap()
  controller._testGlassPin(false)
end

-- UX#18(12/11, 评审批): 关窗后补画还债。两锚相邻, 输入窗压住下面那条 → 开窗收起;
-- 关窗补画命中平移复用(外观/位置全同)时必须把它放回来, 且是复用回来的(不靠新建碰巧治好)。
do
  local twoState = function()
    local st = stateWith(100, 0)
    st.scroll_tracking.anchors.a2 = { status = "visible", visible_delta = 0 }
    return st
  end
  local TWO = { anchor("a1", 8), anchor("a2", 10) }
  T = T + 0.05
  assert(controller._testRender(FRAME, twoState(), TWO, {}))
  local up, down = canvasOf("a1"), canvasOf("a2")
  assert(up.visible and down.visible)
  -- 输入窗只压住 a2 那行(a1 行在窗上方)
  local r2 = U.state().items.a2[1].rect
  U.setPromptFrame({ x = r2.x, y = r2.y - 1, w = r2.w, h = CELL * 3 })
  U.promptSweep()
  assert(down.visible == false and up.visible == true, "开窗: 只收被盖住的那条")
  assert(U.promptSwept().a2 == true and U.promptSwept().a1 == nil, "按锚留记号")
  -- 关窗 → endFlow 补画(hold 期零重建, 这是开窗后的第一帧)
  U.setPromptFrame(nil)
  local n0 = #created
  T = T + 0.05
  assert(controller._testRender(FRAME, twoState(), TWO, {}))
  assert(canvasOf("a2") == down and canvasOf("a1") == up and #created == n0, "平移复用, 未新建")
  assert(down.visible == true, "关窗那次补画即还债, 不等焦点事件")
  assert(next(U.promptSwept()) == nil, "存完即清")
  -- 记号不跨帧: 复用后被滚轮预测以外的路径藏起的 canvas, 下一帧不得被上一轮记号翻出来
  down:hide()
  T = T + 0.05
  assert(controller._testRender(FRAME, twoState(), TWO, {}))
  assert(canvasOf("a2") == down and down.visible == false, "上一轮记号已清, 下一帧不误吃")
  -- 窗还开着时的补画: 被盖住的照样不画(层级案 A 不变)
  U.setPromptFrame({ x = r2.x, y = r2.y - 1, w = r2.w, h = CELL * 3 })
  T = T + 0.05
  assert(controller._testRender(FRAME, twoState(), TWO, {}))
  assert(U.state().canvases.a2 == nil and canvasOf("a1").visible, "窗开着: a2 不画, a1 照画")
  U.setPromptFrame(nil)
end

io.open = realOpen
print("UX#9 follow ok")
