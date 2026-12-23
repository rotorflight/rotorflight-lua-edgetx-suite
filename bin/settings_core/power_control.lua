-- What a pilot's hand reaches on Setup > Power > Battery and SmartFuel: the setter of one control, as the page hands it to the
-- widget in a build of its own. A control belongs to the read it was built for, so it is asked for right before it is used.
--   local control = dofile("bin/settings_core/power_control.lua")
--   control(page.build, "reserve")(42)            control(page.build, "capacity", 2)(1300)
local PLACE = {
  profile = { "choice", 1 }, capacity = { "number", 0 }, cell_count = { "number", 11 }, reserve = { "number", 12 },
  mode = { "choice", 1 }, voltage_drop = { "number", 1 }, charge_drop = { "number", 2 }, sag = { "number", 3 },
}

local function controlsOf(fn, seen)
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == "Controls" and type(value) == "table" then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = controlsOf(nested[i], seen)
    if found then return found end
  end
end

return function(build, name, index)
  local place = assert(PLACE[name], "no control " .. tostring(name))
  local Controls = assert(controlsOf(build, {}), "the page has not loaded its controls")
  local setters = { number = {}, choice = {} }
  local number, choice = rawget(Controls, "appendNumberField"), rawget(Controls, "appendComboSelect")
  Controls.appendNumberField = function(_, _, _, _, _, opts) setters.number[#setters.number + 1] = opts.set return 40 end
  Controls.appendComboSelect = function(_, _, _, _, _, _, _, set) setters.choice[#setters.choice + 1] = set return 40 end
  local ok, err = pcall(build, { children = {}, x = 0, y = 0, w = 480, h = 272 })
  Controls.appendNumberField, Controls.appendComboSelect = number, choice
  assert(ok, err)
  return assert(setters[place[1]][place[2] + (index or 0)], "the page has no control " .. name)
end
