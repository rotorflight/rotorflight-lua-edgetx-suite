-- The battery, link, status and telemetry page as data, for a theme that draws one itself (`ctx.page`, runtime.lua detailPage).
-- Loaded as the first page is asked for and shared by the four, so a theme that draws none holds nothing of it.
--
-- A page is `{ title, rows, by }`, `by` the rows by their ids, and on the status page `events(i)`. A row:
--   id, label, unit, sample     texts; `sample` is about as wide as the value gets
--   value()                     the reading as text without its unit, `-` without one
--   number()                    the same as a number, nil where it is none
--   percent(), warning, error   how far a bar is filled, and where on it the two limits stand
--   level()                     "ok", "warning" or "error", nil without a verdict
--   lowest(), highest()         of the flight, as `value`
-- What a reading does not have is nil. The functions are for the tree: they read `state` when they are called and make a new
-- text only when the reading has changed.
--
-- The readings are those of the suite's own drawing: what is more than a field of the state is asked of the view's module
-- (`view`), which draws from the same function, and of the readings' list (readings.lua).

local UD, T = ...
local num = UD.num

-- A text that stands while the page does.
local function fixed(v, format)
  local text = v and string.format(format, v) or "-"
  return function() return text end
end

-- The verdict on a reading by the two limits on its bar; `high` where more is worse.
local function verdict(read, warn, crit, high)
  if read == nil or crit == nil then return nil end
  return function()
    local v = read()
    if v == nil then return nil end
    if high then return v >= crit and "error" or v >= warn and "warning" or "ok" end
    return v <= crit and "error" or v <= warn and "warning" or "ok"
  end
end

local PAGES = {}

function PAGES.battery(view, _, state)
  local crit, low, full, reserve, cells = view.readLimits(state)
  local profile, capacity, name, known = view.readPack(state)
  local first, last = view.scaleOf(crit, full)
  local function place(v) return 100 * (v - first) / (last - first) end
  local function volts(read) return UD.getter(read, function(v) return v and v > 0 and string.format("%.2f", v) or "-" end) end
  local function voltage() return num(state.voltage) end
  local function cellVoltage()
    local v = num(state.voltage)
    if state.mainPowerLost == true or v == nil or v <= 0 then return nil end
    return v / cells
  end
  -- The lowest or the highest of the flight for one cell: the flight in progress first, the ended one by the pack it was flown on.
  local function extreme(key)
    return volts(function()
      local flight = state.flight
      if type(flight) ~= "table" then return nil end
      local v, count = type(flight.current) == "table" and flight.current[key] or nil, cells
      if v == nil and type(flight.last) == "table" then v, count = flight.last[key], UD.flownCells(state) or cells end
      return type(v) == "number" and v / count or nil
    end)
  end
  local function fuel()
    if state.mainPowerLost == true then return nil end
    return UD.fuel(state)
  end
  local function used() return num(state.consumedMah) end
  local yellow, red = UD.fuelSteps(state)
  local byLevels = verdict(fuel, yellow, red)
  local limited = capacity ~= nil and capacity > 0
  return T.view_battery, {
    -- Not green on the suite's page either while the pack was not full when it was plugged in.
    { id = "level", label = "@i18n(widgets.dashboard.urban_charge)@", unit = "%", sample = "100", value = UD.getter(fuel, UD.integer),
      percent = fuel, warning = yellow, error = red,
      level = function()
        local level = byLevels()
        return level == "ok" and state.packNotFull == true and "warning" or level
      end },
    { id = "profile", label = "@i18n(widgets.dashboard.urban_profile)@", sample = "6", value = fixed(profile, "%d") },
    { id = "pack", label = T.view_battery, sample = "Goblin 700", value = fixed(name, "%s") },
    { id = "cells", label = "@i18n(app.pages.tools_flight_log.battery_cells)@", unit = "S", sample = "14", value = fixed(known, "%d") },
    { id = "capacity", label = "@i18n(app.pages.tools_flight_log.battery_capacity)@", unit = capacity ~= 0 and T.mah or "",
      sample = "88888", value = fixed(capacity == 0 and T.batt_no_capacity or capacity, "%s") },
    { id = "used", label = "@i18n(widgets.dashboard.urban_used)@", unit = T.mah, sample = "88888", value = UD.getter(used, UD.integer),
      percent = limited and function()
        local v = used()
        return v and 100 * v / capacity
      end or nil },
    { id = "cell_voltage", label = T.cell_voltage, unit = "V", sample = "4.20", value = volts(cellVoltage),
      percent = function()
        local v = cellVoltage()
        return v and place(v)
      end,
      warning = crit and place(low), error = crit and place(crit), level = verdict(cellVoltage, low, crit),
      lowest = extreme("minVoltage"), highest = extreme("maxVoltage") },
    { id = "voltage", label = "@i18n(app.pages.logs.voltage_title)@", unit = "V", sample = "50.40", value = volts(voltage),
      level = function() return state.mainPowerLost == true and "error" or nil end },
    { id = "cell_critical", label = "@i18n(app.pages.setup_power_battery.min_cell_voltage)@", unit = "V", sample = "3.30",
      value = fixed(crit, "%.2f") },
    { id = "cell_low", label = "@i18n(app.pages.setup_power_battery.warn_cell_voltage)@", unit = "V", sample = "3.50",
      value = fixed(low, "%.2f") },
    { id = "cell_full", label = "@i18n(app.pages.setup_power_battery.full_cell_voltage)@", unit = "V", sample = "4.20",
      value = fixed(full, "%.2f") },
    { id = "reserve", label = T.batt_reserve, unit = "%", sample = "35", value = fixed(reserve, "%d") },
  }
end

function PAGES.link(view, _, state)
  local rate, made = view.contents(state, true)
  local rows = { { id = "rate", label = "@i18n(widgets.dashboard.urban_air_rate)@", sample = "100Hz Full (LORA)", value = rate } }
  for i = 1, #made do
    local row = made[i]
    rows[#rows + 1] = { id = row.id, label = row.label, unit = row.unit, sample = row.id == "snr" and "-10 / -10" or "-100",
      value = row.value, percent = row.bar, warning = row.crit and row.warn, error = row.crit,
      level = verdict(row.bar, row.warn, row.crit, row.high) }
  end
  rows[#rows + 1] = { id = "rq_min", label = T.link_rq_min, unit = "%", sample = "100",
    value = UD.getter(view.recordField(state, "minLq"), UD.integer) }
  return T.view_link, rows
end

function PAGES.status(view, _, state)
  local known = view.armKnown
  local function connected(read)
    return function()
      if state.rfConnected ~= true then return "-" end
      return read()
    end
  end
  local function levelOf(level) return level >= 3 and "error" or level == 2 and "warning" or "ok" end
  local list = UD.armDisableList(state)
  local function reasons() return state.armDisableSeen == true and list() or nil end
  local lastList, joined = nil, nil
  local function blocked()
    local list = reasons()
    if list ~= lastList then
      lastList = list
      joined = list and table.concat(list, ", ") or nil
    end
    return joined
  end
  local rows = {
    { id = "model", label = "@i18n(app.pages.settings_dashboard_overrides.model_name)@", sample = "Goblin 700", value = UD.modelName(state) },
    { id = "arm", label = "@i18n(app.pages.settings_dashboard_settings.deck_kind_arm)@", sample = T.disarmed,
      value = function()
        if not known(state) then return "-" end
        return state.armed == true and T.armed or T.disarmed
      end },
    -- What stands in the way of arming, every reason, `list()` one by one; ready where nothing does; empty while armed; and
    -- `-` until both the arm state and the reasons have been read, but for a reason that was.
    { id = "arming", label = "@i18n(widgets.dashboard.urban_arming)@", sample = T.ready_to_arm, list = reasons,
      value = function()
        if state.rfConnected ~= true then return T.no_fc end
        if state.armed == true then return "" end
        return state.armDisableSeen == true and blocked() or view.readyKnown(state) and T.ready_to_arm or "-"
      end,
      level = function()
        if state.rfConnected ~= true or state.armed == true then return nil end
        return state.armDisableSeen == true and reasons() and "error" or view.readyKnown(state) and "ok" or nil
      end },
    { id = "governor", label = T.governor, sample = UD.governorSample(), value = UD.governorText(state) },
    -- A word while disarmed, so the per cent is part of the text.
    { id = "throttle", label = T.throttle, sample = "100%", value = connected(view.throttleText(state)),
      number = function() return known(state) and state.armed == true and num(state.throttlePercent) or nil end },
    { id = "esc", label = T.esc, sample = "YGE ESC OK",
      value = connected(function()
        local d = state.derived
        local esc = d and d.esc_status_live
        return type(esc) == "string" and esc ~= "" and esc or "-"
      end),
      level = function()
        local d = state.derived
        local level = d and d.esc_status_live_level
        if state.rfConnected ~= true or type(level) ~= "number" then return nil end
        return levelOf(level)
      end },
  }
  -- Kept per place, as the drawing keeps it: an entry is put into words once, when it moves there.
  local kept, words, levels = {}, {}, {}
  return T.view_status, rows, function(i)
    local log = state.eventLog
    local e = type(log) == "table" and log[#log - i + 1] or nil
    if e == nil then return nil end
    if kept[i] ~= e then
      local text, level = view.describe(e, T, T.gov_states)
      kept[i], words[i], levels[i] = e, text, levelOf(level)
    end
    return e.time or "", words[i], levels[i]
  end
end

-- The verdicts of the tiles that have one without a setting of the theme's.
local TILE_LEVELS = {
  voltage = function(state) return state.mainPowerLost == true and "error" or nil end,
  esc_status = function(state)
    local level = state.derived and state.derived.esc_status_level
    if type(level) ~= "number" then return nil end
    return level == 3 and "error" or level == 2 and "warning" or "ok"
  end,
}
TILE_LEVELS.cell_voltage = TILE_LEVELS.voltage

-- The lowest and the highest of a tile, each a function, or nil for a side that is not kept.
local function sides(R, state, def)
  local k, offset = R.conversion(def)
  local format = "%." .. tostring(k and 0 or def.places or 0) .. "f"
  local cells = def.perCell and UD.cells(state) or nil
  local function side(sign, key)
    local read = nil
    if def.rawRange then
      local sensor = def.source .. sign
      read = function()
        local d = state.derived
        return num(d and d[sensor])
      end
    elseif key ~= nil then
      read = R.extremeReader(state, key, cells)
    else
      return nil
    end
    return UD.getter(read, function(v)
      if v == nil then return "-" end
      return string.format(format, k and v * k + offset or v)
    end)
  end
  return side("-", def.minKey), side("+", def.maxKey)
end

function PAGES.telemetry(_, layout, state)
  local R, rows = layout.readings, {}
  for i, tile in ipairs(layout.tileRows(state)) do
    local level = TILE_LEVELS[tile.id]
    local lowest, highest = sides(R, state, R.BY_ID[tile.id])
    rows[i] = { id = tile.id, label = tile.label, unit = tile.unit, sample = tile.sample, value = tile.value,
      level = level and function() return level(state) end or nil, lowest = lowest, highest = highest }
  end
  return T.view_telemetry, rows
end

return function(name, view, layout, state)
  local title, rows, events = PAGES[name](view, layout, state)
  local by = {}
  for i = 1, #rows do
    local row = rows[i]
    local value, percent = row.value, row.percent
    by[row.id] = row
    row.unit = row.unit or ""
    row.number = row.number or function() return tonumber(value()) end
    row.warning, row.error = row.warning or nil, row.error or nil
    if percent ~= nil then
      row.percent = function()
        local v = percent()
        if v == nil then return nil end
        return v < 0 and 0 or v > 100 and 100 or v
      end
    end
  end
  return { title = title, rows = rows, by = by, events = events }
end
