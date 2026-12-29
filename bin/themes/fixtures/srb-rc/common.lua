local Common = {}

local function merge(dst, src)
  if type(src) ~= "table" then return dst end
  for key, value in pairs(src) do
    dst[key] = value
  end
  return dst
end

-- The radio's battery levels (Settings > Dashboard > Theme), as limits of a threshold: a function there is asked once, when
-- the box is built, and saving the levels builds it again.
local function redLevel(_, state) return state.fuelLevels.critical end
local function yellowLevel(_, state) return state.fuelLevels.low end

function Common.batteryBar(source, overrides)
  local box = {
    type = "gauge",
    subtype = "bar",
    source = source or "smartfuel",
    unit = "%",
    min = 0,
    max = 100,
    transform = "floor",
    valuealign = CENTER,
    valuepaddingtop = -22,
    titlecolor = WHITE,
    textcolor = WHITE,
    bgcolor = BLACK,
    fillbgcolor = BLACK,
    thresholds = {
      { value = redLevel, fillcolor = RED },
      { value = yellowLevel, fillcolor = YELLOW },
      { value = 100, fillcolor = GREEN }
    }
  }

  return merge(box, overrides)
end

return Common
