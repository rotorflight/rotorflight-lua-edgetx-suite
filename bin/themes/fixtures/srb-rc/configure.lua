-- The theme's settings. The context every call brings holds what a settings page needs: the options
-- loaded and saved by the suite, the suite's rows, and the pages every theme with boxes shares.
local DEFAULTS = {
  bec_warn = 6.5,
}

-- The pages init.lua declares beside Look: what the tiles of each phase show, and the keys.
local PHASES = { preflight = "preflight.lua", inflight = "inflight.lua", postflight = "postflight.lua" }

local function clamp(value, low, high)
  if value < low then return low end
  if value > high then return high end
  return value
end

local function whole(value)
  return math.floor(value + 0.5)
end

return function(ctx)
  local pages = ctx.phasePages(PHASES, DEFAULTS)
  local M = { offlineEdit = true }

  -- The options as the page shows them: within the limits of their rows.
  local function shown(at)
    local cfg = at.options.load(DEFAULTS)
    cfg.bec_warn = clamp(tonumber(cfg.bec_warn) or DEFAULTS.bec_warn, 5, 15)
    return cfg
  end

  function M.build(at)
    if pages.build(at) then return end

    local cfg, controls = shown(at), at.controls
    local children, x, y, w = at.children, at.x, at.y, at.w

    controls.appendSectionHeader(children, x, y, w, "@SRB-RC", true, function() end)
    y = y + controls.SECTION_H

    controls.appendNumberField(children, x, y, w, "BEC Warning", {
      min = 50,
      max = 150,
      get = function() return whole(cfg.bec_warn * 10) end,
      set = function(value) cfg.bec_warn = clamp(value, 50, 150) / 10 end,
      display = function(value) return string.format("%.1fV", value / 10) end,
    })
  end

  function M.onSave(at)
    if pages.save() then return true end
    local cfg = shown(at)
    return at.options.save({ bec_warn = cfg.bec_warn })
  end

  return M
end
