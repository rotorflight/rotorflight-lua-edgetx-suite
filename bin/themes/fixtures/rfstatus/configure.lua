-- The theme's settings: a voltage range, which stays automatic until the pilot changes it.
local DEFAULTS = {
  v_min = 18.0,
  v_max = 25.2,
}

-- The pages init.lua declares beside Look: what the tiles of each phase show, and the keys.
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

local function clamp(value, low, high)
  if value < low then return low end
  if value > high then return high end
  return value
end

local function tenths(volts)
  return math.floor(volts * 10 + 0.5)
end

local function shownVolts(value)
  return string.format("%.1fV", value / 10)
end

return function(ctx)
  local pages = ctx.phasePages(PHASES, DEFAULTS)
  local M = { offlineEdit = true }

  -- The options as the page shows them: in tenths of a volt, within the limits of their rows.
  local function shown(at)
    local cfg = at.options.load(DEFAULTS)
    local low = clamp(tonumber(cfg.v_min) or DEFAULTS.v_min, 5.0, 64.9)
    local high = clamp(tonumber(cfg.v_max) or DEFAULTS.v_max, low + 0.1, 65.0)
    cfg.v_min, cfg.v_max = tenths(low) / 10, tenths(high) / 10
    return cfg
  end

  function M.build(at)
    if pages.build(at) then return end

    local cfg, controls, options = shown(at), at.controls, at.options
    local children, x, y, w = at.children, at.x, at.y, at.w

    local function set(name, value)
      if tenths(cfg[name]) ~= value then
        options.voltageEdited()
        cfg[name] = value / 10
      end
    end

    controls.appendSectionHeader(children, x, y, w, "Voltage", true, function() end)
    y = y + controls.SECTION_H

    y = y + controls.appendNumberField(children, x, y, w, "Minimum", {
      min = 50,
      max = 649,
      get = function() return tenths(cfg.v_min) end,
      set = function(value) set("v_min", clamp(value, 50, tenths(cfg.v_max) - 1)) end,
      display = shownVolts,
    })

    controls.appendNumberField(children, x, y, w, "Maximum", {
      min = 51,
      max = 650,
      get = function() return tenths(cfg.v_max) end,
      set = function(value) set("v_max", clamp(value, tenths(cfg.v_min) + 1, 650)) end,
      display = shownVolts,
    })
  end

  function M.onSave(at)
    if pages.save() then return true end
    local cfg = shown(at)
    return at.options.save({ v_min = cfg.v_min, v_max = cfg.v_max })
  end

  return M
end
