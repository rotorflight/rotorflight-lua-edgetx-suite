-- Whether the amber words of Deck, Grid and Urban can be read on their backgrounds. Offline, from the
-- repository root:
--
--   lua5.3 bin/dashboard/verify_theme_amber_text.lua
--
-- The three themes write several warnings in the palette's `warn` colour: the lost connection in the
-- statistics, the arm state with *Arm state colours* on *Amber and grey*, a temperature at its warning
-- step, an ESC status with a warning. Each is taken from the function that hands the colour to the screen,
-- per scheme, and its contrast against the theme's background is worked out by the WCAG formula, which
-- asks for 3 : 1 at least for large text. The battery fills are areas, not words, and are not judged.
--
-- Exit status: 0 green, 1 failed expectations.

local Stubs = assert(loadfile("./bin/accounting/stubs/edgetx.lua"))()
Stubs.install(".")
Stubs.reset()
-- The palette's colours as the numbers they are written as.
_G.lcd = _G.lcd or {}
_G.lcd.RGB = function(r, g, b)
  if g == nil then return r end
  return (r << 16) | (g << 8) | b
end

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  end
end

local function luminance(color)
  local sum = 0
  for i, weight in ipairs({ 0.2126, 0.7152, 0.0722 }) do
    local v = ((color >> (24 - 8 * i)) & 0xFF) / 255
    sum = sum + weight * (v <= 0.03928 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4)
  end
  return sum
end
local function contrast(a, b)
  local x, y = luminance(a), luminance(b)
  if x < y then x, y = y, x end
  return (x + 0.05) / (y + 0.05)
end
check(contrast(0x000000, 0xFFFFFF) == 21, "control: black on white is 21 : 1")
check(contrast(0xF0C000, 0xFFFFFF) < 2, "control: a bright amber on white is not readable")

for _, theme in ipairs({ "deck", "grid", "urban" }) do
  local prefix = "widgets/dashboard/themes/" .. theme
  local Common = _G.rfsuite.require(prefix .. "/common.lua")
  local L = _G.rfsuite.require(prefix .. "/layout.lua")
  assert(type(Common) == "table" and type(L) == "table" and type(L.SOURCES) == "table", theme .. " did not load")
  local escStatus
  for _, def in ipairs(L.SOURCES) do
    if def.id == "esc_status" then escStatus = def end
  end
  assert(escStatus, theme .. ": no ESC status row")
  for _, scheme in ipairs({ "light", "dark" }) do
    check(Common.applyScheme(scheme) == scheme, theme .. ": the scheme " .. scheme .. " is applied (control)")
    local armed = Common.armColors({ themeConfig = { arm_colors = "amber" } })
    local words = {
      { "the armed state in amber", armed },
      { "an ESC temperature at its warning step", Common.tempColor("standard", { escTemp = 95 }, "esc", "escTemp")() },
      { "an ESC status with a warning", escStatus.color({ derived = { esc_status_level = 2 } })() },
      { "the warning colour itself", Common.C.warn },
    }
    for _, word in ipairs(words) do
      check(word[2] == Common.C.warn, string.format("%s %s: %s is the warning colour (control)", theme, scheme, word[1]))
      local c = contrast(word[2], Common.C.bg)
      check(c >= 3, string.format("%s %s: %s reads at %.1f : 1", theme, scheme, word[1], c))
    end
  end
end

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("ok: %d checks", checks))
