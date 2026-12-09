-- Run from the repository root: lua5.3 bin/telemetry/verify_telemetry_status_channels.lua
-- Run the real Telemetry page against scripted MSP replies and read what it offers and writes for
-- the two packed status sensors (System Status 120, System Config 121):
--   switch     from MSP API 12.10 one switch above the groups turns both on or off, and the two are no
--              rows of the Status group any more; below 12.10 nothing changes;
--   offer      with the switch on, both words arriving and CRSF custom telemetry, the page offers to
--              replace the single sensors the words carry; not with a word missing, in native CRSF
--              mode or on S.Port; accepting deselects the singles and writes nothing yet;
--   save       a save that drops a single the flight controller sent asks first, naming it as
--              replaced; cancel writes nothing, confirm writes every other slot where it was;
--   default    the default button selects the same sensors as before, singles included;
--   mixed      a flight controller with only one of the two reads the switch off, and a save that
--              leaves it alone keeps that one.
local checks, failures = 0, 0
local function eq(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local CRSF = 9
local pipelinePath = "tasks/msp/save_pipeline.lua"

local function newPage(opts)
  opts = opts or {}
  _G.rfsuite = { palette = {}, session = { apiVersion = opts.api or "12.0.10" } }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  local ticks = 0
  function getTime() return ticks end
  local live = opts.live or { STAT = true, SCFG = true }
  function getSourceValue(name)
    if live[name] == nil then return nil end
    return 1, live[name]
  end
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/telemetry_config.lua"))()
  local rx = assert(loadfile("src/rfsuite/tasks/msp/api/rx_config.lua"))()
  local queue = { entries = {} }
  function queue:add(entry) self.entries[#self.entries + 1] = entry end
  local mspState = { queue = queue, lastArmed = false }
  local h = { switches = {}, children = nil, dialogs = {} }
  local modules = {
    ["app/pages/settings/common.lua"] = {
      pageT = function() return function(_, _, fallback) return fallback end end,
      createFormRuntime = function() return {} end,
      resetPageState = function(ui) ui.loaded = false; ui.dirty = false; ui.runtime = nil end
    },
    ["ui/controls.lua"] = {
      appendStaticSectionHeader = function() end,
      appendSectionHeader = function() end,
      SECTION_H = 30,
      appendRadioSwitch = function(_, _, _, _, label, getter, setter)
        h.switches[#h.switches + 1] = { label = label, get = getter, set = setter }
        return 30
      end
    },
    ["ui/loading_overlay.lua"] = { append = function() end },
    ["ui/confirm_dialog.lua"] = { show = function(dialog) h.dialogs[#h.dialogs + 1] = dialog; return true end },
    ["lib/api_version.lua"] = assert(loadfile("src/rfsuite/lib/api_version.lua"))(),
    ["lib/log.lua"] = {},
    ["tasks/msp/runtime.lua"] = { getState = function() return mspState end },
    ["tasks/events/runtime.lua"] = {},
    ["tasks/msp/api/telemetry_config.lua"] = api,
    ["tasks/msp/api/rx_config.lua"] = rx,
    ["tasks/msp/api/eeprom_write.lua"] = assert(loadfile("src/rfsuite/tasks/msp/api/eeprom_write.lua"))(),
    ["tasks/msp/api/reboot.lua"] = assert(loadfile("src/rfsuite/tasks/msp/api/reboot.lua"))(),
    ["tasks/msp/api/tx_info.lua"] = assert(loadfile("src/rfsuite/tasks/msp/api/tx_info.lua"))()
  }
  function loadScript(path)
    local relative = string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$")
    if relative == pipelinePath then return assert(loadfile("src/rfsuite/" .. relative)) end
    assert(modules[relative], "unexpected module: " .. tostring(path))
    return function() return modules[relative] end
  end
  h.pipeline = assert(loadfile("src/rfsuite/" .. pipelinePath))()
  h.page = assert(loadfile("src/rfsuite/app/pages/setup/telemetry/page.lua"))()
  for i = 1, 20 do
    local key, value = debug.getupvalue(h.page.hasUnsavedChanges, i)
    if key == "ui" then h.ui = value; break end
    if not key then break end
  end
  assert(h.ui, "page state not found")
  h.api, h.queue = api, queue
  function h:build(group)
    self.switches, self.children = {}, {}
    self.ui.group = group
    self.page.build({ children = self.children, x = 0, y = 0, w = 480, h = 272, requestRebuild = function() end,
      reportSave = function() end })
  end
  function h:switch(label)
    for _, s in ipairs(self.switches) do if s.label == label then return s end end
  end
  function h:button(text)
    for _, c in ipairs(self.children or {}) do
      if c.type == "button" and c.text == text then return c end
    end
  end
  function h:writes()
    local out = {}
    for _, e in ipairs(self.queue.entries) do if e.command == self.api.writeCommand then out[#out + 1] = e end end
    return out
  end
  -- The two initial reads, answered: the fixture's slots with the given extra ids, CRSF in the
  -- given mode, and the receiver protocol given.
  function h:load(extra, crsfMode, provider)
    self:build(nil)
    local buffer = {}
    for i = 1, #api.simulatorResponse do buffer[i] = api.simulatorResponse[i] end
    buffer[8] = crsfMode or 1
    local pos = 13
    while buffer[pos] ~= 0 do pos = pos + 1 end
    for _, id in ipairs(extra or {}) do buffer[pos] = id; pos = pos + 1 end
    self.loaded = buffer
    local rxBytes = {}
    for i = 1, #rx.simulatorResponse do rxBytes[i] = rx.simulatorResponse[i] end
    self.queue.entries[1].processReply(self.queue.entries[1], buffer)
    self.queue.entries[2].processReply(self.queue.entries[2], rxBytes)
    self.ui.serialrxProvider = provider or CRSF
    self:build(nil)
  end
  return h
end

local function scenario(name, run)
  local ok, err = pcall(run)
  eq(ok, true, name .. " runs without error" .. (ok and "" or (": " .. tostring(err))))
end

local COVERED = { 90, 93, 95, 96, 97 }

scenario("switch", function()
  local h = newPage()
  h:load({ 120, 121 })
  local s = h:switch("Status channels")
  eq(s ~= nil, true, "switch: offered on 12.10")
  eq(s and s.get(), true, "switch: reads on with both sensors selected")
  local recommended = false
  for _, c in ipairs(h.children) do
    if c.type == "label" and type(c.text) == "string" and string.find(c.text, "Recommended for the suite", 1, true) then recommended = true end
  end
  eq(recommended, true, "switch: the page recommends the two for the suite and the dashboard")
  h:build("status")
  eq(h:switch("System Status"), nil, "switch: System Status is no row of the Status group")
  eq(h:switch("System Config"), nil, "switch: System Config is no row of the Status group")
  h:build(nil)
  s = h:switch("Status channels")
  s.set(false)
  eq(h.ui.config[120] == false and h.ui.config[121] == false, true, "switch: off deselects both")
  s.set(true)
  eq(h.ui.config[120] == true and h.ui.config[121] == true, true, "switch: on selects both")
  -- Below 12.10 nothing of it.
  local old = newPage({ api = "12.0.9" })
  old:load({})
  eq(old:switch("Status channels"), nil, "switch: not offered below 12.10")
end)

scenario("offer", function()
  local h = newPage()
  h:load({ 120, 121 })
  local b = h:button("Replace")
  eq(b ~= nil, true, "offer: shown with the switch on, both words live, CRSF custom")
  h:build("status")
  eq(h:switch("Arming Flags") ~= nil, true, "offer: a selected single keeps its plain label")
  b.press()
  for _, id in ipairs(COVERED) do eq(h.ui.config[id], false, "offer: accepting deselects " .. id) end
  eq(h.ui.config[91], true, "offer: the arming disable flags stay (not carried by the words)")
  eq(#h:writes(), 0, "offer: accepting writes nothing")
  eq(h.page.hasUnsavedChanges(), true, "offer: accepting is an unsaved edit")
  h:build("status")
  eq(h:switch("Arming Flags (via status channels)") ~= nil, true, "offer: a replaced single says it comes via the status channels")
  h:build(nil)
  eq(h:button("Replace"), nil, "offer: gone once nothing is left to replace")

  local cases = {
    { "a word not arriving", { STAT = true, SCFG = false }, 1, CRSF },
    { "a word missing", { STAT = true }, 1, CRSF },
    { "native CRSF mode", nil, 0, CRSF },
    { "S.Port", nil, 1, 5 },
  }
  for _, c in ipairs(cases) do
    local g = newPage({ live = c[2] })
    g:load({ 120, 121 }, c[3], c[4])
    eq(g:button("Replace"), nil, "offer: not with " .. c[1])
  end
  local off = newPage()
  off:load({})
  eq(off:button("Replace"), nil, "offer: not with the switch off")
end)

scenario("save", function()
  local h = newPage()
  h:load({ 120, 121 })
  h:button("Replace").press()
  eq(h.page.onSave(h.ctx or { i18n = nil, reportSave = function() end }), true, "save: accepted")
  eq(#h.dialogs, 1, "save: asks first")
  local d = h.dialogs[1] or {}
  eq(string.find(d.message or "", "Arming Flags", 1, true) ~= nil, true, "save: names the arming flags")
  eq(string.find(d.message or "", "Replaced by the status channels", 1, true) ~= nil, true, "save: says replaced")
  eq(#h:writes(), 0, "save: nothing written while asking")
  d.onCancel()
  eq(#h:writes(), 0, "save: cancel writes nothing")
  h.page.onSave({ reportSave = function() end })
  h.dialogs[2].onConfirm()
  local writes = h:writes()
  eq(#writes, 1, "save: confirm writes once")
  local payload = writes[1] and writes[1].payload or {}
  local present = {}
  for pos = 13, 52 do present[payload[pos] or 0] = pos end
  for _, id in ipairs(COVERED) do eq(present[id], nil, "save: " .. id .. " left the slots") end
  for pos = 13, 52 do
    local id = h.loaded[pos]
    local keep = true
    for _, c in ipairs(COVERED) do if id == c then keep = false end end
    if keep then eq(payload[pos], id, "save: slot " .. pos .. " kept in place") end
  end
  -- No covered single dropped: no question.
  local g = newPage()
  g:load({ 120, 121 })
  g.ui.runtime.boolSetters = g.ui.runtime.boolSetters or {}
  g:build("battery")
  g:switch("Battery Voltage").set(false)
  g.page.onSave({ reportSave = function() end })
  eq(#g.dialogs, 0, "save: an unrelated edit saves without the question")
  eq(#g:writes(), 1, "save: and writes")
end)

scenario("confirm_unavailable", function()
  -- The question cannot be shown: the save is refused, nothing is written.
  local h = newPage()
  h:load({ 120, 121 })
  h:button("Replace").press()
  local refused = {}
  -- The dialog module answers that it did not show.
  local dialogs = h.dialogs
  local _, modules = nil, nil
  for i = 1, 30 do
    local key, value = debug.getupvalue(h.page.onSave, i)
    if not key then break end
    if key == "ConfirmDialog" then debug.setupvalue(h.page.onSave, i, { show = function() return false end }) end
  end
  local ok = h.page.onSave({ reportSave = function(r) refused[#refused + 1] = r end })
  eq(ok, false, "confirm_unavailable: save refused")
  eq(#refused, 1, "confirm_unavailable: reported")
  eq(#h:writes(), 0, "confirm_unavailable: nothing written")
end)

scenario("default", function()
  local h = newPage()
  h:load({ 120, 121 })
  h.page.onStar({})
  local dialog = h.dialogs[#h.dialogs]
  dialog.onConfirm()
  local expected = { 3, 4, 5, 6, 7, 15, 23, 25, 43, 60, 85, 90, 91, 93, 95, 96, 97, 99, 120, 121 }
  for _, id in ipairs(expected) do eq(h.ui.config[id], true, "default: selects " .. id) end
end)

scenario("mixed", function()
  local h = newPage()
  h:load({ 120 })
  eq(h:switch("Status channels").get(), false, "mixed: one of the two reads the switch off")
  h:build("battery")
  h:switch("Battery Voltage").set(false)
  h:switch("Battery Voltage").set(true)
  h.page.onSave({ reportSave = function() end })
  local payload = h:writes()[1] and h:writes()[1].payload or {}
  local has120, has121 = false, false
  for pos = 13, 52 do
    if payload[pos] == 120 then has120 = true end
    if payload[pos] == 121 then has121 = true end
  end
  eq(has120 and not has121, true, "mixed: a save that leaves the switch alone keeps the one")
end)

if failures > 0 then
  print(string.format("FAILED %d of %d checks", failures, checks))
  os.exit(1)
end
print(string.format("PASS %d checks", checks))
