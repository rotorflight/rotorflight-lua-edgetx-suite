-- The build that starts a page's read draws the loading view itself. It must not ask for a second
-- build of the same view, and must still hand the callback to the reply that ends the read.
local source = "src/rfsuite/"
local failures, checks = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local pages = { "setup/gps", "setup/configuration", "setup/governor/general", "setup/esc_motors/srxl2",
  "flight_tuning/governor", "flight_tuning/advanced/filters", "flight_tuning/rates", "setup/model" }

for _, name in ipairs(pages) do
  local link = { id = "board-a", up = true, cleaned = true }
  local session = { mcu_id = "board-a", apiVersion = "12.0.9" }
  local queue = { entries = {} }
  local state = { lastArmed = false, lastConnected = true, link = link, queue = queue, values = { mcuId = "board-a" } }
  function queue:add(entry)
    entry.__queuedOn, entry.__for = link, link
    self.entries[#self.entries + 1] = entry
  end
  local overlays, rebuilds = 0, 0
  local modules = {
    ["lib/profile.lua"] = { getActivePidProfile = function() return 1 end, getActiveRateProfile = function() return 1 end,
      getLive = function() return 1 end },
    ["ui/controls.lua"] = {},
    ["ui/loading_overlay.lua"] = { append = function() overlays = overlays + 1 end },
    ["tasks/msp/runtime.lua"] = { getState = function() return state end, completePageRead = function() end },
    ["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end, isActive = function() return false end }
  }
  local loaded = {}
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"))
    if modules[relative] then return function() return modules[relative] end end
    return loadfile(source .. relative)
  end
  _G.rfsuite = { palette = {}, session = session, paths = { core = "/SCRIPTS/RFSUITE/core" }, require = function(path)
    if loaded[path] == nil then loaded[path] = assert(loadScript("/SCRIPTS/RFSUITE/core/" .. path), path)() end
    return loaded[path]
  end }
  -- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
  assert(loadfile("src/rfsuite/lib/require.lua"))()
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/" .. name .. "/page.lua"))())
  local function rebuild() rebuilds = rebuilds + 1 end
  page.build({ children = {}, x = 0, y = 0, w = 480, h = 272, requestRebuild = rebuild })
  equal(#queue.entries, 1, name .. ": the first build starts the read")
  equal(overlays, 1, name .. ": the first build draws the loading view")
  equal(rebuilds, 0, name .. ": the first build asks for no second one")
  -- The read ends without an answer: now the view has to change.
  local message = queue.entries[1]
  if message then message.errorHandler(message, "timeout") end
  equal(rebuilds > 0, true, name .. ": the end of the read asks for a build")
end

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("%d checks passed", checks))
