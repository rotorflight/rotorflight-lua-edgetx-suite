-- A save of the connected model's own settings that did not come to its end must not lock them: the next press of Save, with
-- another value, is stored, and the widgets are told that the file has moved.
--   stopped by the instruction limit, at places from the first line of the page's save to its last
--   the card does not open the file for writing once
--   the card does not give the file for reading once
--   a model without a file, and the card refuses the first write
-- On the real dashboard with the real tool and its pages. Offline, from the repository root, all pages or one of them:
--   lua5.3 bin/msp/verify_model_file_next_save.lua [alerts | preferences | battery | smartfuel] [--verbose]

local only = arg and arg[1] and string.match(arg[1], "^%a+$")
if only then table.remove(arg, 1) end
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("next save of the model's file")
local control = dofile("bin/settings_core/power_control.lua")

-- The page, the key it writes, and how its own control changes it: Battery and SmartFuel take the card's value then.
local PAGES = {
  { "alerts", "setup_power_alerts_page", "flighttime", function(ui, v)
    ui.config.flighttime = v
    ui.runtime.edited.flighttime = true
    ui.dirty = true
  end },
  { "preferences", "setup_power_preferences_page", "esc_current_limit", function(ui, v)
    ui.config.esc_current_limit = v
    ui.dirty = true
  end },
  { "battery", "setup_power_battery_page", "consumption_warning_percentage", function(_, v)
    control(w.page.build, "reserve")(v)
  end },
  { "smartfuel", "setup_power_smartfuel_page", "voltage_drop_rate", function(_, v)
    control(w.page.build, "voltage_drop")(v)
  end },
}

local function said()
  local o = w.state.saveOutcome
  if o then return tostring(o.title) .. " / " .. tostring(o.message) end
  local g = Pipeline().getProgress()
  local r = g and g.result
  return r and (tostring(r.status) .. "/" .. tostring(r.reason) .. "/saved=" .. tostring(r.saved)) or nil
end

local function press(ui, change, value)
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  Pipeline().dismiss()
  run(3)
  -- A press that was stopped may have handed its save over all the same. Save cannot be pressed until that is over.
  local held = hidden("saveHeld")
  if not run(1500, function() return not held() end) then return "Save is not given back" end
  change(ui, value)
  save()
  for _ = 1, 300 do
    run(1)
    if said() then break end
  end
  local notice = said()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  Pipeline().dismiss()
  run(5)
  return notice
end

-- The model's file as the card holds it, read past the suite.
local function onCard(key)
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  for _, root in ipairs(MP.getUserRoots()) do
    local f = _G.io.open(root .. "/" .. MP.normalizeMcuId(_G.rfsuite.session.mcu_id) .. ".lua", "r")
    if f then
      local text = _G.io.read(f, 100000)
      _G.io.close(f)
      return tonumber(string.match(text, "\n    " .. key .. " = ([%d%.]+),")) or nil
    end
  end
  return nil
end

-- How often the request the widgets watch has been written (lib/model_preferences.lua, bumpReloadCounter).
local told = 0
local function countRequests()
  local open = _G.io.open
  told = 0
  _G.io.open = function(p, m)
    if m == "w" and type(p) == "string" and string.sub(p, -10) == "reload.req" then told = told + 1 end
    return open(p, m)
  end
end

-- One world per case. `first`: the save that goes wrong; it answers false where it did not go wrong at all.
local function case(page, label, withFile, first)
  local name, id, key, change = table.unpack(page)
  local values = { 20, 21, 22 }
  newWorld()
  countRequests()
  reopenPage(id, true)
  run(20)
  local ui = find(w.page.onSave, "ui")
  if withFile then
    press(ui, change, values[1])
    check(onCard(key) == values[1], name .. ": a save that goes through (control)", onCard(key))
  end
  if first(function() return press(ui, change, values[2]) end) == false then return false end
  local before = told
  local notice = press(ui, change, values[3])
  check(onCard(key) == values[3], name .. ", " .. label .. ": the next Save is on the card", tostring(onCard(key)) .. ", said " .. tostring(notice))
  check(told > before, name .. ", " .. label .. ": and the widgets are told")
  local prefs = _G.rfsuite.session.modelPreferences
  check(prefs.battery[key] == values[3] and prefs.loadError == nil, name .. ", " .. label .. ": and the session holds it", prefs.loadError)
end

local function refusing(mode, match)
  return function(go)
    local stub, hit = _G.io.open, false
    _G.io.open = function(p, m)
      if not hit and type(p) == "string" and string.find(p, "/user/", 1, true) and string.find(p, match) and string.find(m or "r", mode, 1, true) then
        hit = mode ~= "w"
        return nil, "refused"
      end
      return stub(p, m)
    end
    go()
    _G.io.open = stub
  end
end

for _, page in ipairs(PAGES) do
  if not only or only == page[1] then
    case(page, "the card did not write once", true, refusing("w", "%x%x%x%x%x%x%x%x"))
    case(page, "no file yet and the card did not write once", false, refusing("w", "%x%x%x%x%x%x%x%x"))
    case(page, "the card did not read once", true, function(go)
      local real = w.page.onSave
      w.page.onSave = function(...)
        w.page.onSave = real
        local stub = _G.io.open
        _G.io.open = function(p, m)
          if type(p) == "string" and string.find(p, "%x%x%x%x%x%x%x%x") and string.find(m or "r", "r", 1, true) then return nil, "refused" end
          return stub(p, m)
        end
        local r = table.pack(pcall(real, ...))
        _G.io.open = stub
        if not r[1] then error(r[2], 0) end
        return table.unpack(r, 2, r.n)
      end
      go()
    end)
    local at, stops = 200, 0
    while at < 14000 do
      local went = case(page, "stopped after " .. at, true, function(go)
        local hit, real = false, w.page.onSave
        w.page.onSave = function(...)
          w.page.onSave = real
          local n, args, r = 0, table.pack(...), nil
          -- The hook is set and taken off inside the protected call: a count that ends right behind the save must not raise in this file.
          local inside, why = pcall(function()
            debug.sethook(function()
              n = n + 1
              if n >= at then
                debug.sethook()
                hit = true
                error("CPU limit", 0)
              end
            end, "", 1)
            r = table.pack(pcall(real, table.unpack(args, 1, args.n)))
            debug.sethook()
          end)
          debug.sethook()
          if not inside then error(why, 0) end
          if not r[1] then error(r[2], 0) end
          return table.unpack(r, 2, r.n)
        end
        go()
        return hit
      end)
      if went == false then break end
      stops = stops + 1
      at = at + 450
    end
    check(stops >= 8, page[1] .. ": stopped at enough places (control)", stops)
  end
end
finish()
