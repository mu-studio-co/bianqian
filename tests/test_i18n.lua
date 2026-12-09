-- i18n 文案表契约(strings.lua): 两语言 key 集合一致 / 占位符一致 / 回退三档 /
-- 页面与代码引用的 key 都在表里。只在独立解释器跑(tests/run_lua.sh)。
-- —— 2026-12-01

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local S = dofile(root .. "/strings.lua")

local function slurp(p) local f = assert(io.open(p, "rb")); local t = f:read("a"); f:close(); return t end
local function specs(text)
  local out = {}
  for spec in text:gsub("%%%%", ""):gmatch("%%[%-+ #0]*%d*%.?%d*([a-zA-Z])") do table.insert(out, spec) end
  return table.concat(out, ",")
end

-- ① key 集合完全一致, 值都是非空字符串
local function forms(value)
  if type(value) == "table" then return { value.one, value.other } end
  return { value }
end
for _, lang in ipairs(S.LANGUAGES) do
  for key, value in pairs(S[lang]) do
    for _, form in ipairs(forms(value)) do
      assert(type(form) == "string" and form ~= "", lang .. ":" .. key)
    end
    if type(value) == "table" then
      assert(value.one and value.other, "复数表必须 one/other 俱全: " .. key)
    end
    for _, other in ipairs(S.LANGUAGES) do
      assert(S[other][key] ~= nil, other .. " 缺 key: " .. key)
    end
  end
end
-- ② 同一 key 的格式占位符(类型与顺序)一致, 防 string.format 在某语言下崩
-- 复数的每一档都要和另一语言的每一档占位符一致
for key, en in pairs(S.en) do
  for _, a in ipairs(forms(en)) do
    for _, b in ipairs(forms(S.zh[key])) do
      assert(specs(a) == specs(b), "占位符不一致: " .. key)
    end
  end
end
-- 评审 12/1 native 线: 英文不许出现 "(s)" 式偷懒复数
for key, en in pairs(S.en) do
  for _, form in ipairs(forms(en)) do
    assert(not form:find("(s)", 1, true), "用 one/other, 别写 (s): " .. key)
  end
end

-- ③ 回退: 默认 en / 坏语言值 → en / zh 缺 key → en / 两边都缺 → key
assert(S.normalize(nil) == "en" and S.normalize("fr") == "en" and S.normalize(42) == "en")
assert(S.normalize("zh") == "zh")
assert(S.text(nil, "menu.settings") == "Settings…")
assert(S.text("zh", "menu.settings") == "设置…")
S.zh["menu.settings"] = nil
assert(S.text("zh", "menu.settings") == "Settings…", "zh 缺 key 回退英文")
S.zh["menu.settings"] = "设置…"
assert(S.text("zh", "no.such.key") == "no.such.key")
assert(S.text("en", "send.done", 2) == "Sent 2 notes")
assert(S.text("en", "send.done", 1) == "Sent 1 note")
assert(S.text("en", "send.done", 0) == "Sent 0 notes")
assert(S.text("en", "menu.status", 1, "On") == "1 note · Drag to Annotate On")
assert(S.text("en", "clear.done", 5) == "Discarded 5 notes")
assert(S.text("en", "bridge.archived", 1):find("1 note from a closed session", 1, true))
assert(S.text("zh", "menu.status", 1, "开") == "便签 1 条 · 划拉建签开", "中文不分单复")
assert(S.text("en", "note.saved_unanchored"):find("scrolled away", 1, true))
assert(S.text("zh", "send.done", 2) == "已回灌 2 条批注")
-- 坏译文(占位符被翻坏)不吞消息: 退英文格式化
S.zh["send.done"] = "已回灌 %s %d"
assert(S.text("zh", "send.done", 2) == "Sent 2 notes")
S.zh["send.done"] = "已回灌 %d 条批注"

-- ④ 设置页 [data-i18n] 与 t("…") 用到的 key、色板名都在表里, 且都进页面子集
local page = slurp(root .. "/settings_panel.html")
local pageStrings = S.page("en")
local used = 0
for key in page:gmatch('data%-i18n="([^"]+)"') do
  assert(S.en[key], "页面 key 不在表里: " .. key); assert(pageStrings[key], "页面子集缺: " .. key)
  used = used + 1
end
for key in page:gmatch('%f[%w_]t%("([%w%._]+)"%)') do
  assert(S.en[key] and pageStrings[key], "页面 t() key 缺: " .. key); used = used + 1
end
assert(used >= 15, "页面应已全部走文案表")
hs = { json = { encode = function() return "{}" end } }
local P = dofile(root .. "/menubar_panel.lua")
for _, preset in ipairs(P.MARKER_PRESETS) do
  assert(S.en[preset.name] and pageStrings[preset.name], "色板名缺: " .. preset.name)
end

-- ⑤ controller/panel 代码里 T("…")/t("…") 引用的 key 都在表里(含 error.<code>)
for _, file in ipairs({ "overlay_controller.lua", "menubar_panel.lua" }) do
  local code = slurp(root .. "/" .. file)
  for key in code:gmatch('%f[%w_][Tt]%("([%w%._%-]+)"') do
    -- "error." .. code 这种拼接前缀由下面的错误码检查兜
    if key:sub(-1) ~= "." then assert(S.en[key], file .. " 引用了不存在的 key: " .. key) end
  end
  for key in code:gmatch('%["([%w%-]+)"%] = true') do
    if file == "overlay_controller.lua" and key:find("-", 1, true) then
      assert(S.en["error." .. key], "错误码没文案: " .. key)
    end
  end
end
print("i18n contract ok")
