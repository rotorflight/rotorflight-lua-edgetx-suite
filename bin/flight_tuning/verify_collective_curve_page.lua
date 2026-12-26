-- Run the real Collective Curve page, its MSP API and the save pipeline against scripted replies.
-- The firmware (MSP2_GET/SET_COLLECTIVE_CURVE) sends and takes nine S8 points of -100..100 % and
-- refuses a write of any other length.
local checks, failures = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local PAGE = "app/pages/flight_tuning/advanced/rates_advanced/collective_curve/page.lua"
local PIPELINE = "tasks/msp/save_pipeline.lua"
local STORED = { 156, 181, 206, 231, 0, 25, 50, 75, 100 }
SMLSIZE, CENTER = 0, 4

local function newPage()
  _G.rfsuite = { palette = {}, session = {} }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local ticks = 0
  function getTime() return ticks end
  local h = { entries = {}, profile = 1 }
  local queue = {}
  function queue:add(entry) h.entries[#h.entries + 1] = entry end
  local mspState = { queue = queue, lastArmed = false, lastConnected = true }
  local common = assert(loadfile("src/rfsuite/app/pages/settings/common.lua"))()
  h.api = assert(loadfile("src/rfsuite/tasks/msp/api/collective_curve.lua"))()
  h.eeprom = assert(loadfile("src/rfsuite/tasks/msp/api/eeprom_write.lua"))()
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function() return nil end end,
      createProfileAwareRuntime = function() return { syncHeaderTitle = function() end } end,
      resetPageState = common.resetPageState,
      failPageRead = common.failPageRead,
      appendReadFailedNotice = function(children) children[#children + 1] = { type = "notice" } end
    },
    ["ui/controls.lua"] = {},
    ["ui/loading_overlay.lua"] = { append = function() end },
    ["lib/profile.lua"] = { getActiveRateProfile = function() return h.profile end },
    ["lib/api_version.lua"] = {},
    ["lib/log.lua"] = {},
    ["tasks/msp/runtime.lua"] = { getState = function() return mspState end },
    ["tasks/events/runtime.lua"] = {},
    ["tasks/msp/api/collective_curve.lua"] = h.api,
    ["tasks/msp/api/eeprom_write.lua"] = h.eeprom,
    ["tasks/msp/api/reboot.lua"] = {},
    ["tasks/msp/api/tx_info.lua"] = {}
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if relative == PIPELINE then return assert(loadfile("src/rfsuite/" .. relative)) end
    assert(modules[relative], "unexpected module: " .. tostring(path))
    return function() return modules[relative] end
  end
  h.pipeline = assert(loadfile("src/rfsuite/" .. PIPELINE))()
  h.page = assert(loadfile("src/rfsuite/" .. PAGE))()
  h.ui = h.page.ui
  function h.tick()
    ticks = ticks + 1
    h.page.wakeup({ requestRebuild = function() end })
    h.pipeline.wakeup()
  end
  function h.build()
    local ctx = { children = {}, x = 0, y = 0, w = 480, h = 272, requestRebuild = function() end }
    h.page.build(ctx)
    local found = { numberEdit = {}, button = {}, notice = {}, line = {}, rectangle = {}, label = {} }
    for _, child in ipairs(ctx.children) do
      local list = found[child.type]
      list[#list + 1] = child
    end
    return found
  end
  return h
end

local function curve(h) return table.concat(h.ui.curve, ",") end

-- Codec
do
  local h = newPage()
  eq(h.api.command, 0x5F18, "read command")
  eq(h.api.writeCommand, 0x5F19, "write command")
  local parsed = h.api.parse(STORED)
  eq(table.concat(parsed, ","), "-100,-75,-50,-25,0,25,50,75,100", "signed points")
  eq(table.concat(h.api.buildWritePayload(parsed), ","), table.concat(STORED, ","), "round trip")
  eq(h.api.parse({ 156, 181, 206, 231, 0, 25, 50, 75 }), nil, "a short reply is refused")
end

-- Read, edit, straight lines, save
do
  local h = newPage()
  h.tick()
  eq(#h.entries, 1, "one initial read")
  eq(h.entries[1].command, h.api.command, "initial read command")
  eq(h.page.canSave(), false, "no save before the read")
  h.entries[1].processReply(h.entries[1], STORED)
  eq(h.page.canSave(), true, "the read permits save")
  eq(h.page.hasUnsavedChanges(), false, "the read is clean")

  local drawn = h.build()
  eq(#drawn.numberEdit, 9, "nine fields")
  -- "-100" needs 49 px (EdgeTX 2.12.6, 480 px wide screens), and the row has to end inside the page.
  for i, field in ipairs(drawn.numberEdit) do
    eq(field.w >= 49, true, "field " .. i .. " is wide enough for -100")
    eq(field.x >= 0 and field.x + field.w <= 480, true, "field " .. i .. " is on the page")
  end
  local aligned = 0
  for _, label in ipairs(drawn.label) do if label.align == CENTER then aligned = aligned + 1 end end
  eq(aligned, 9, "the nine stick positions carry EdgeTX's own flag for centred text")
  eq(#drawn.rectangle, 10, "graph frame and nine points")
  eq(drawn.numberEdit[1].min, -100, "lowest value")
  eq(drawn.numberEdit[1].get(), -100, "first field")
  local last = drawn.numberEdit[9]
  eq(last.x + last.w <= 480, true, "fields fit a 480 px screen")
  eq(drawn.rectangle[10].y < drawn.rectangle[2].y, true, "positive collective is drawn above negative")

  drawn.numberEdit[1].set(-60)
  eq(h.page.hasUnsavedChanges(), true, "an edit is unsaved")
  drawn.button[2].press()
  eq(curve(h), "-60,-45,-30,-15,0,25,50,75,100", "Straight Lines")

  eq(h.page.onSave({}), true, "save accepted")
  h.tick()
  eq(#h.entries, 2, "only the curve write before its reply")
  eq(h.entries[2].command, h.api.writeCommand, "curve write command")
  eq(table.concat(h.entries[2].payload, ","), "196,211,226,241,0,25,50,75,100", "curve payload")
  h.entries[2].processReply(h.entries[2], {})
  h.tick()
  eq(h.entries[3] and h.entries[3].command, h.eeprom.command, "one EEPROM commit follows")
end

-- A profile switch
do
  local h = newPage()
  h.tick()
  h.entries[1].processReply(h.entries[1], STORED)
  h.build().numberEdit[9].set(80)
  h.profile = 2
  h.tick()
  eq(#h.entries, 1, "a switch is not read over a pending edit")
  local ok, why = h.page.canSave()
  eq(ok, false, "a switch refuses save")
  eq(why, "profile_changed", "and says why")
  h.page.onReload()
  eq(#h.entries, 2, "Reload reads the new profile")
  h.entries[2].processReply(h.entries[2], STORED)
  eq(h.page.canSave(), true, "save permitted again")
  h.profile = 1
  h.tick()
  eq(#h.entries, 3, "without an edit a switch is read at once")
end

-- Firmware without the message, and a reply of another length
for _, case in ipairs({ "error", "short" }) do
  local h = newPage()
  h.tick()
  if case == "error" then
    h.entries[1].errorHandler()
  else
    h.entries[1].processReply(h.entries[1], { 1, 2, 3 })
  end
  local drawn = h.build()
  eq(#drawn.notice, 1, case .. ": the read-failed notice is shown")
  eq(#drawn.numberEdit, 0, case .. ": no fields")
  eq(h.page.canSave(), false, case .. ": no save")
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
