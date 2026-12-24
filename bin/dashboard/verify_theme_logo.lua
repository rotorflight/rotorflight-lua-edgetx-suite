-- The logo a dashboard theme draws where the model has no picture, offline:
--
--   lua5.3 bin/dashboard/verify_theme_logo.lua
--   lua5.3 bin/dashboard/verify_theme_logo.lua --source-root <other-checkout>
--
-- gfx/logo.png writes FLIGHT in white and cannot be read on a light panel; gfx/logo_on_light.png is
-- the same logo for one. Urban, Grid and Deck have a colour scheme of their own, light or dark, so
-- their flight views are built with the real layout modules and the real derived snapshot, on the
-- three screen sizes, in both schemes, and the image each view holds is read back:
--
--   without a picture it is the logo of the scheme the view is drawn in, whatever the scheme of the
--   build before it was, and whether the host names the picture or the theme looks for it itself;
--   with a picture it is that picture, in both schemes;
--   the module that names the logo is loaded for a model without a picture only, and where it cannot
--   be loaded the view keeps gfx/logo.png;
--   the host goes on naming gfx/logo.png, which a theme of the pilot's own may compare with;
--   the model picture box, which the other shipped themes draw on a dark tile, keeps gfx/logo.png.
--
-- The accounting stubs supply EdgeTX and the module loader. No pixels are measured. Exit status:
-- 0 green, 1 failed expectations, 2 bad CLI.

local root = "."
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/dashboard/verify_theme_logo.lua [--source-root <checkout>]\n")
  os.exit(2)
end

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.clearCard()
Stubs.install(root)
Stubs.reset()

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local GFX = _G.rfsuite.paths.core .. "/widgets/dashboard/gfx/"
local LOGO = { light = GFX .. "logo_on_light.png", dark = GFX .. "logo.png" }
local PICTURE = "/IMAGES/Heli.png"
local SIZES = { { 800, 480 }, { 480, 320 }, { 480, 272 } }

for name, path in pairs(LOGO) do
  local file = io.open(root .. "/src/rfsuite/widgets/dashboard/gfx/" .. string.match(path, "[^/]+$"), "rb")
  check(file ~= nil, name .. ": the logo's file ships", path)
  if file then file:close() end
end

-- The files under /IMAGES/ the host's lookup and the themes' own one find.
local onCard = {}
local realStat, realOpen = _G.fstat, io.open
_G.fstat = function(path, ...)
  if onCard[path] then return { size = 1, attrib = 0 } end
  if string.sub(path, 1, 8) == "/IMAGES/" then return nil end
  return realStat(path, ...)
end
io.open = function(path, ...)
  if type(path) == "string" and string.sub(path, 1, 8) == "/IMAGES/" then
    if onCard[path] then return realOpen(root .. "/src/rfsuite/widgets/dashboard/gfx/logo.png", "rb") end
    return nil
  end
  return realOpen(path, ...)
end

local Derived = assert(_G.rfsuite.require("widgets/dashboard/derived.lua"), "derived.lua did not load")

-- What the host hands a theme for a model of this name.
local function snapshot(craft)
  _G.rfsuite.session = _G.rfsuite.session or {}
  _G.rfsuite.session.modelName = craft
  local state = { batteryCellCount = 6 }
  Derived.build(state, {})
  return state.derived
end

local function images(nodes, out)
  out = out or {}
  for _, node in ipairs(nodes) do
    if node.type == "image" then
      local file = node.file
      if type(file) == "function" then file = file() end
      out[#out + 1] = tostring(file)
    end
    if type(node.children) == "table" then images(node.children, out) end
  end
  return out
end

local bare = snapshot("Bare")
check(bare.model_image == LOGO.dark, "the host names gfx/logo.png for a model without a picture", bare.model_image)
onCard[PICTURE] = true
local pictured = snapshot("Heli")
check(pictured.model_image == PICTURE, "the host names the model's picture", pictured.model_image)

-- A host that names no picture: the theme walks the card itself, by the craft name of the session.
local function unnamed(craft)
  local derived = snapshot(craft)
  derived.model_image = nil
  return derived
end

local SNAPSHOTS = {
  { label = "no picture", make = function() return snapshot("Bare") end },
  { label = "no picture, own lookup", make = function() return unnamed("Bare") end },
  { label = "picture", make = function() return snapshot("Heli") end, file = PICTURE },
  { label = "picture, own lookup", make = function() return unnamed("Heli") end, file = PICTURE },
}

for _, theme in ipairs({ "urban", "grid", "deck" }) do
  local Layout = _G.rfsuite.require("widgets/dashboard/themes/" .. theme .. "/layout.lua")
  assert(type(Layout) == "table" and type(Layout.buildFlight) == "function", theme .. ": layout.lua did not load")
  for _, size in ipairs(SIZES) do
    _G.LCD_W, _G.LCD_H = size[1], size[2]
    local zone = { x = 0, y = 0, w = size[1], h = size[2] }
    for _, snap in ipairs(SNAPSHOTS) do
      -- No scheme stored is the theme's default, light. Each scheme follows the other one, so a
      -- path kept from the build before shows.
      for _, stored in ipairs({ "dark", "light", "dark", "default" }) do
        local scheme = stored == "default" and "light" or stored
        local derived = snap.make()
        local state = { batteryCellCount = 6, derived = derived, themeConfig = { scheme = stored ~= "default" and stored or nil } }
        -- The widget's zone, and full screen, where a theme may build the picture into a button.
        for _, ctx in ipairs({ false, { action = function() end, entry = function() end, keys = {} } }) do
          local found = images(Layout.buildFlight(zone, state, ctx or nil))
          local label = string.format("%s %dx%d %s, %s, scheme %s", theme, size[1], size[2],
            ctx and "full screen" or "zone", snap.label, stored)
          check(#found == 1, label .. ": one picture on the view", #found)
          check(found[1] == (snap.file or LOGO[scheme]), label, found[1])
        end
      end
    end
  end
end

-- The schemes' module is loaded for a model without a picture only, and where it cannot be loaded the
-- view keeps the picture the host named.
do
  local SCHEMES = "lib/color_schemes.lua"
  local zone = { x = 0, y = 0, w = 800, h = 480 }
  _G.LCD_W, _G.LCD_H = 800, 480
  local realRequire = _G.rfsuite.require
  local function loaded()
    for path in pairs(_G.rfsuite.modules) do
      if string.find(path, SCHEMES, 1, true) then return true end
    end
    return false
  end
  for _, theme in ipairs({ "urban", "grid", "deck" }) do
    -- A state that has loaded nothing yet: the themes keep themselves in globals beside the cache.
    _G.rfsuite.clearAllModules()
    for name in pairs(_G) do
      if type(name) == "string" and string.sub(name, 1, 14) == "__rfsuiteTheme" then _G[name] = nil end
    end
    local Layout = realRequire("widgets/dashboard/themes/" .. theme .. "/layout.lua")
    local function build(derived, missing)
      local asked = 0
      _G.rfsuite.require = function(path, ...)
        if path == SCHEMES then
          asked = asked + 1
          if missing then return nil, "not enough memory" end
        end
        return realRequire(path, ...)
      end
      local state = { batteryCellCount = 6, derived = derived, themeConfig = { scheme = "light" } }
      local ok, nodes = pcall(Layout.buildFlight, zone, state)
      _G.rfsuite.require = realRequire
      return asked, ok and images(nodes)[1] or nodes
    end
    local asked, file = build(pictured)
    check(asked == 0 and file == PICTURE, theme .. ": a picture does not ask for the schemes", tostring(asked) .. ", " .. tostring(file))
    check(not loaded(), theme .. ": the theme and a build with a picture leave the schemes unloaded")
    asked, file = build(bare)
    check(asked > 0 and file == LOGO.light and loaded(), theme .. ": no picture loads the schemes", tostring(asked) .. ", " .. tostring(file))
    asked, file = build(bare, true)
    check(asked > 0 and file == bare.model_image, theme .. ": the schemes cannot be loaded", file)
  end
end

-- The model picture box of the declarative themes. Every shipped one gives it a dark tile.
do
  local Box = assert(_G.rfsuite.require("widgets/dashboard/objects/image/model.lua"), "image/model.lua did not load")
  for _, case in ipairs({ { "no picture", bare, LOGO.dark }, { "picture", pictured, PICTURE }, { "no snapshot yet", nil, LOGO.dark } }) do
    local nodes = {}
    Box.render(nodes, { x = 0, y = 0, w = 200, h = 120 }, {}, { derived = case[2] }, nil, nil)
    local found = images(nodes)
    check(#found == 1 and found[1] == case[3], "model picture box, " .. case[1], found[1])
  end
end

Stubs.releaseCard()
print(string.format("verify_theme_logo: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
