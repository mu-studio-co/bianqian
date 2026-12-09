-- UX#4 startup race regression: a reload can occur while iTerm is already
-- frontmost but hs.window.focusedWindow() has not become available yet.

local scheduled = {}
local focused = nil
local hotkeys = {}

local function timer(delay, callback)
  local value = {
    delay = delay,
    callback = callback,
    stopped = false,
  }
  function value:stop() self.stopped = true end
  table.insert(scheduled, value)
  return value
end

local function hotkey()
  local value = { enabled = false, deleted = false }
  function value:enable() self.enabled = true end
  function value:disable() self.enabled = false end
  function value:delete() self.deleted = true end
  table.insert(hotkeys, value)
  return value
end

local filter = {}
function filter:subscribe() return self end
function filter:unsubscribeAll() self.unsubscribed = true end

hs = {
  processInfo = { bundleID = "org.hammerspoon.Hammerspoon" },
  execute = function() return "/usr/bin/python3\n" end,
  json = { read = function() return nil end },
  alert = { show = function() end },
  window = {
    focusedWindow = function() return focused end,
    filter = {
      windowFocused = "focused",
      windowUnfocused = "unfocused",
      new = function() return filter end,
    },
  },
  hotkey = { new = hotkey },
  timer = { doAfter = timer },
  pathwatcher = {
    new = function()
      return { start = function(self) return self end, stop = function() end }
    end,
  },
}

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local controller = dofile(root .. "/overlay_controller.lua")

assert(controller.start())
assert(#hotkeys == 3)
for _, key in ipairs(hotkeys) do assert(key.enabled == false) end

local retries = {}
for _, item in ipairs(scheduled) do
  if item.delay == 0.5 or item.delay == 1.5 then table.insert(retries, item) end
end
assert(#retries == 2)

focused = {
  id = function() return 1 end,
  application = function()
    return { bundleID = function() return "com.googlecode.iterm2" end }
  end,
}
retries[1].callback()
for _, key in ipairs(hotkeys) do assert(key.enabled == true) end
assert(controller._testRetryStartupFocus() == true)

controller.stop()
for _, retry in ipairs(retries) do assert(retry.stopped == true) end
for _, key in ipairs(hotkeys) do assert(key.deleted == true) end

-- Even if an already-queued callback were delivered after stop(), the
-- running guard prevents it from touching the deleted hotkeys.
retries[2].callback()
assert(controller._testRetryStartupFocus() == false)
print("UX#4 startup focus retry ok")
