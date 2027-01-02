-- Build Setup > GPS through the real controls and check the protocol list: CRSF (wire value 4) is
-- offered from MSP API 12.10 and to a flight controller that already stores it, it hides the
-- serial port settings as FBUS does, and a save writes 4 with them off.
-- Run from the repository root under lua5.3.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local sourceRoot = "src/rfsuite/"
local queue, saved = { entries = {} }, {}
local state = { queue = queue, lastArmed = false, lastConnected = true,
  link = { id = "board-a", up = true, cleaned = true }, values = { mcuId = "board-a" } }
function queue:add(entry)
  self.entries[#self.entries + 1] = entry
end

local readerWorld = dofile("bin/settings_core/reader_world.lua")
local stubs = {
  ["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end,
    start = function(opts) saved[#saved + 1] = opts; return true end,
    takeResult = function() end,
  },
  ["ui/loading_overlay.lua"] = { append = function() end },
  ["lib/log.lua"] = { emitf = function() end },
  ["core/display_profile.lua"] = false,
}
function loadScript(path)
  local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
  local stub = stubs[relative]
  if stub == false then return nil end
  if stub then return function() return stub end end
  return loadfile(sourceRoot .. relative)
end

local function rowsByLabel(page)
  local children = {}
  page.build({ children = children, x = 0, y = 0, w = 480, h = 272 })
  local found, label = {}, nil
  for _, child in ipairs(children) do
    if child.type == "label" then label = child.text end
    if (child.type == "choice" or child.type == "toggle") and label then
      found[label] = child
      label = nil
    end
  end
  return found
end

-- A freshly opened page on a board that reports `api` and stores `provider`.
local function open(api, provider)
  queue.entries = {}
  _G.rfsuite = { session = { apiVersion = api, mcu_id = "board-a" }, palette = {}, paths = { core = "/SCRIPTS/RFSUITE/core" } }
  stubs["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end })
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(sourceRoot .. "app/pages/setup/gps/page.lua"))())
  page.wakeup({ requestRebuild = function() end })
  queue.entries[1].processReply(queue.entries[1], { 0x80, 0, 0, 0 })
  queue.entries[2].processReply(queue.entries[2], { provider, 0, 1, 1, 0, 0 })
  return page
end

local function listed(page)
  return table.concat(rowsByLabel(page)["Protocol"].values, " ")
end

local BASE = "NMEA UBLOX MSP FBUS"
equal(listed(open("12.09", 0)), BASE, "API 12.09 does not offer CRSF")
equal(listed(open(nil, 0)), BASE, "an unknown API version does not offer CRSF")
equal(listed(open("12.10", 0)), BASE .. " CRSF", "API 12.10 offers CRSF")
equal(listed(open("12.09", 4)), BASE .. " CRSF", "a flight controller storing CRSF lists it")

-- It stays listed for the visit, after a save (which drops the session's copy) and after
-- another protocol is selected.
local away = open("12.09", 4)
equal(away.onSave({}), true, "save starts on the stored CRSF")
saved[1].onSaved()
saved[1].onDone({ status = "done", saved = true })
_G.rfsuite.session.setup_gps = nil
saved[1] = nil
away.wakeup({ requestRebuild = function() end })
queue.entries[3].processReply(queue.entries[3], { 0x80, 0, 0, 0 })
queue.entries[4].processReply(queue.entries[4], { 4, 0, 0, 0, 0, 0 })
local awayRow = rowsByLabel(away)["Protocol"]
if #awayRow.values == 5 then awayRow.set(1) end
equal(rowsByLabel(away)["Protocol"].get(), 1, "another protocol can be selected after the accepted read")
equal(listed(away), BASE .. " CRSF", "a stored CRSF stays listed while another protocol is selected")

-- Leaving the page ends the visit: opened again on a board that stores UBLOX, the list is short
-- and shows that board's protocol.
away.onClose()
queue.entries = {}
_G.rfsuite.session.setup_gps = nil
away.wakeup({ requestRebuild = function() end })
queue.entries[1].processReply(queue.entries[1], { 0x80, 0, 0, 0 })
queue.entries[2].processReply(queue.entries[2], { 1, 0, 1, 1, 0, 0 })
equal(listed(away), BASE, "the page opened again on another protocol does not offer CRSF")
equal(rowsByLabel(away)["Protocol"].get(), 2, "the page opened again shows the protocol it has read")

-- A stored CRSF is saved with every setting as the flight controller stores it, the hidden ones
-- too: Auto-config off and Auto-baud on, so neither the page's starting values nor zeros pass.
local kept = open("12.09", 4)
kept.onReload()
queue.entries[3].processReply(queue.entries[3], { 0x80, 0, 0, 0 })
queue.entries[4].processReply(queue.entries[4], { 4, 2, 0, 1, 1, 1 })
equal(kept.onSave({}), true, "save starts on an unchanged CRSF")
equal(table.concat(saved[1].steps[1].payload, " "), "4 2 0 1 1 1", "a save keeps the stored values of hidden settings")
saved[1] = nil

-- A board on CRSF shows it as the selection, without the serial port settings.
local onCrsf = rowsByLabel(open("12.10", 4))
equal(onCrsf["Protocol"].get(), 5, "a stored CRSF is the selection")
equal(onCrsf["Auto-baud"], nil, "CRSF hides Auto-baud")
equal(onCrsf["Auto-config"], nil, "CRSF hides Auto-config")
equal(onCrsf["Set home point once"] ~= nil, true, "CRSF keeps Set home point once")

-- Choosing CRSF on a u-blox board.
local page = open("12.10", 1)
local rows = rowsByLabel(page)
equal(rows["Auto-baud"] ~= nil and rows["SBAS mode"] ~= nil, true, "u-blox shows its settings")
if #rows["Protocol"].values == 5 then rows["Protocol"].set(5) end
rows = rowsByLabel(page)
equal(rows["Auto-baud"], nil, "choosing CRSF hides Auto-baud")
equal(rows["SBAS mode"], nil, "choosing CRSF hides SBAS mode")
equal(page.hasUnsavedChanges(), true, "choosing CRSF is an edit")
equal(page.onSave({}), true, "save starts")
equal(table.concat(saved[1].steps[1].payload, " "), "4 0 0 0 0 0", "save writes CRSF, auto-config and auto-baud off")

-- FBUS is unchanged.
local onFbus = rowsByLabel(open("12.09", 3))
equal(onFbus["Protocol"].get(), 4, "a stored FBUS is the selection")
equal(onFbus["Auto-baud"], nil, "FBUS hides Auto-baud")
equal(onFbus["Auto-config"], nil, "FBUS hides Auto-config")

-- Its hidden settings are kept as well, and choosing it on a u-blox board turns the two flags off.
kept = open("12.09", 3)
kept.onReload()
queue.entries[3].processReply(queue.entries[3], { 0x80, 0, 0, 0 })
queue.entries[4].processReply(queue.entries[4], { 3, 2, 0, 1, 1, 1 })
saved[1] = nil
equal(kept.onSave({}), true, "save starts on an unchanged FBUS")
equal(table.concat(saved[1].steps[1].payload, " "), "3 2 0 1 1 1", "a save keeps the stored values of an FBUS")
saved[1] = nil
page = open("12.09", 1)
rowsByLabel(page)["Protocol"].set(4)
equal(page.onSave({}), true, "save starts after choosing FBUS")
equal(table.concat(saved[1].steps[1].payload, " "), "3 0 0 0 0 0", "save writes FBUS, auto-config and auto-baud off")

print(checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
