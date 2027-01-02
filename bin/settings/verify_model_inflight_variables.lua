-- Setup > Model says under a parameter slot when in-flight tuning changes the same global variable, and only where both really do:
-- in-flight tuning on for this radio model, and the slots applied by this radio. On the real dashboard with the real tool.
-- Offline, from the repository root:
--   lua5.3 bin/settings/verify_model_inflight_variables.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("Model page and the variables of in-flight tuning")

local function lines()
  local found = {}
  local function look(node)
    if type(node) ~= "table" then return end
    if type(node.text) == "string" then
      local n = string.match(node.text, "^GV(%d+) is changed by in%-flight tuning as well$")
      if n then found[#found + 1] = n end
    end
    for _, child in pairs(node) do look(child) end
  end
  look(Stubs.lvgl.trees[#Stubs.lvgl.trees])
  return table.concat(found, " ")
end

local ui, preferences, builds
local function open(inflight, sync, types, hidden)
  newWorld()
  reopenPage("setup_model_page", true)
  run(60)
  preferences = w.state.preferences
  preferences.inflight, preferences.general.syncparams = inflight, sync
  preferences.general.preview_inflight_tuning = not hidden
  w.page.onReload({ preferences = preferences })
  run(60)
  ui = find(w.page.onSave, "ui")
  for i = 1, 3 do ui.config["model_param" .. i .. "_type"] = types[i] end
  w.state.pendingBuildUI = true
  run(10)
end
-- A control's own function, taken from the page as it is drawn, by the label of its row.
local function setterOf(row)
  local Controls, taken = find(w.page.build, "Controls"), nil
  local combo, switch = Controls.appendComboSelect, Controls.appendRadioSwitch
  Controls.appendComboSelect = function(c, x, y, width, label, options, value, set, more)
    if label == row then taken = set end
    return combo(c, x, y, width, label, options, value, set, more)
  end
  Controls.appendRadioSwitch = function(c, x, y, width, label, get, set, ...)
    if label == row then taken = set end
    return switch(c, x, y, width, label, get, set, ...)
  end
  w.state.pendingBuildUI = true
  run(6)
  Controls.appendComboSelect, Controls.appendRadioSwitch = combo, switch
  return assert(taken, "no row " .. row)
end
local function countBuilds(fn)
  local visit = ui.runtime
  local rebuild = visit.requestRebuild
  builds = 0
  visit.requestRebuild = function(...) builds = builds + 1 return rebuild(...) end
  fn()
  run(10)
  return builds
end

-- What the page takes for the two variables is what in-flight tuning takes for them.
newWorld()
local Setup = _G.rfsuite.require("widgets/dashboard/inflight/setup.lua")
reopenPage("setup_model_page", true)
local mine = find(w.page.build, "INFLIGHT_VARIABLES")
local n = 0
for key, default in pairs(mine or {}) do
  n = n + 1
  check(Setup.DEFAULTS[key] == default, key .. ": the same variable where the file holds none", default)
end
check(n == 2, "both variables of in-flight tuning are known here", n)

open({ enabled = true, bank_gvar = 2, value_gvar = 1 }, true, { 4, 6, 5 })
check(lines() == "1 2", "said under the slots with GV1 and GV2, not under the one with GV3", lines())
open({ enabled = true }, true, { 8, 9, 10 })
check(lines() == "5 6", "said for GV5 and GV6 where the file holds no variables", lines())
open({ enabled = false, bank_gvar = 2, value_gvar = 1 }, true, { 4, 5, 6 })
check(lines() == "", "not said while in-flight tuning is off", lines())
open({ enabled = true, bank_gvar = 2, value_gvar = 1 }, true, { 4, 5, 6 }, true)
check(lines() == "", "not said while in-flight tuning is hidden in the settings, which switches it off", lines())
open({ enabled = true, bank_gvar = 12, value_gvar = 1.2 }, true, { 12, 4, 0 })
check(lines() == "9 1", "a number put in by hand means what in-flight tuning makes of it", lines())
open({ enabled = true, bank_gvar = 2, value_gvar = 1 }, false, { 4, 5, 6 })
check(lines() == "", "not said while this radio does not apply the slots", lines())
open({ enabled = true, bank_gvar = 0, value_gvar = 0 }, true, { 3, 0, 1 })
check(lines() == "", "no variable at all is no variable of a slot, and a timer is none", lines())
open(nil, true, { 4, 5, 6 })
check(lines() == "", "not said where the radio has no in-flight settings", lines())

-- It comes and goes as the type is picked, and an ordinary pick lays nothing out anew.
open({ enabled = true, bank_gvar = 2, value_gvar = 1 }, true, { 6, 0, 0 })
check(lines() == "", "GV3 is free (control)", lines())
local pick = setterOf("Parameter 1 Type")
check(countBuilds(function() pick(4) end) > 0 and lines() == "1", "picked GV1: said at once", lines())
check(ui.dirty == true, "and the pick is taken all the same, as this is a warning")
pick = setterOf("Parameter 1 Type")
check(countBuilds(function() pick(5) end) > 0 and lines() == "2", "from GV1 to GV2, both taken: the line names the new one at once", lines())
pick = setterOf("Parameter 1 Type")
check(countBuilds(function() pick(12) end) > 0 and lines() == "", "picked GV9: gone at once", lines())
pick = setterOf("Parameter 1 Type")
check(countBuilds(function() pick(11) end) == 0, "from one free variable to another: no new layout", builds)

open({ enabled = true, bank_gvar = 2, value_gvar = 1 }, false, { 4, 0, 0 })
local switch = setterOf("Synchronize Model Parameters")
check(countBuilds(function() switch(true) end) > 0 and lines() == "1", "said once this radio is to apply the slots", lines())
finish()
