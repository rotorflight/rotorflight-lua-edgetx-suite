-- The armed strip ui/home.lua draws above the tool reads in both colour schemes: its message on the
-- strip's fill, and the badge's mark on its disc, at 4.5:1 or more as an RGB565 panel draws them.
-- Drives the real appendArmedBanner and Tiles.appendBadge over the real ui/palette.lua and
-- lib/color_schemes.lua, on the accounting stubs.
--   lua5.3 bin/ui/verify_armed_banner_contrast.lua
local NAME = "armed banner contrast"
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for i = 1, #nested do
    local found = find(nested[i], wanted, seen)
    if found ~= nil then return found end
  end
end

-- WCAG contrast of two 0xRRGGBB values as an RGB565 panel draws them (as bin/ui/verify_color_schemes.lua).
local function drawn(rgb)
  local r5, g6, b5 = (rgb >> 19) & 0x1F, (rgb >> 10) & 0x3F, (rgb >> 3) & 0x1F
  return (r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2)
end
local function linear(c)
  c = c / 255
  if c <= 0.03928 then return c / 12.92 end
  return ((c + 0.055) / 1.055) ^ 2.4
end
local function luminance(rgb)
  local r, g, b = drawn(rgb)
  return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
end
local function contrast(a, b)
  if type(a) ~= "number" or type(b) ~= "number" then return 0 end
  local la, lb = luminance(a), luminance(b)
  if la < lb then la, lb = lb, la end
  return (la + 0.05) / (lb + 0.05)
end
check(math.abs(contrast(0x000000, 0xFFFFFF) - 21) < 0.01, "control: black on white reads 21")
check(contrast(0xF4F5F6, 0xF5CA47) < 4.5, "control: light text on a yellow fill reads under 4.5")
check(contrast(nil, 0xFFFFFF) == 0, "control: an unset colour reads 0")

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
Stubs.installTool()

local Schemes = assert(loadfile("src/rfsuite/lib/color_schemes.lua"))()
local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
Home.init({})

local M = find(Home.run, "M")
local appendArmedBanner = find(Home.run, "appendArmedBanner") or (M and M.buildUI and find(M.buildUI, "appendArmedBanner"))
check(type(appendArmedBanner) == "function", "home: the armed strip builder is found")
local Palette = appendArmedBanner and find(appendArmedBanner, "Palette")
local Tiles = appendArmedBanner and find(appendArmedBanner, "Tiles")
local TilesPalette = Tiles and find(Tiles.appendBadge, "Palette")
check(type(Palette) == "table", "home: its palette is found")
check(type(TilesPalette) == "table", "tiles: the badge's palette is found")

local TEXT = "Model is ARMED - settings locked"
local W, H = 480, 24

for _, name in ipairs({ "light", "dark" }) do
  if type(Palette) == "table" and type(TilesPalette) == "table" then
    -- home and tiles may each hold their own palette module; apply the scheme to whatever each holds.
    check(Palette.apply(name) == name, name .. ": the home palette takes the scheme")
    if TilesPalette ~= Palette then TilesPalette.apply(name) end
    local colors = Schemes.colors(Schemes.name(name))

    local children = {}
    appendArmedBanner(children, 0, 0, W, H, TEXT)

    local fill, message, disc, mark
    for _, child in ipairs(children) do
      if child.type == "rectangle" and child.filled and child.w == W then fill = child end
      if child.type == "label" and child.text == TEXT then message = child end
      if child.type == "circle" and child.filled then disc = child end
      if child.type == "label" and child.text ~= TEXT then mark = child end
    end

    check(fill ~= nil, name .. ": the strip has a filled background across its width")
    check(message ~= nil, name .. ": the strip carries its message")
    check(fill and fill.color == colors.warning, name .. ": the strip is filled with the scheme's warning colour")
    local ratio = contrast(message and message.color, fill and fill.color)
    check(ratio >= 4.5, string.format("%s: the message reads on the strip at 4.5:1 or more (%.2f)", name, ratio))

    -- The badge at the strip's left: its mark on its disc (a control here; this change does not touch it).
    check(disc ~= nil and mark ~= nil, name .. ": the strip carries the badge")
    local markRatio = contrast(mark and mark.color, disc and disc.color)
    check(markRatio >= 4.5, string.format("%s: the badge's mark reads on its disc at 4.5:1 or more (%.2f)", name, markRatio))
  end
end

if Stubs.releaseCard then Stubs.releaseCard() end
print(string.format("%s: %d checks, %d failures", NAME, checks, failures))
if failures > 0 then os.exit(1) end
