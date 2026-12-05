-- Checks two literal box values the shipped phase themes declare, through the real theme modules,
-- the real grid of widgets/dashboard/engine.lua and the real object renderers, offline:
--
--   lua5.3 bin/dashboard/verify_theme_box_values.lua
--   lua5.3 bin/dashboard/verify_theme_box_values.lua --verbose
--
-- 1. Every text box showing the link quality (source "link") prints the reading with "%", as
--    lib/sensors.lua declares RQly, the first sensor of the link search list.
-- 2. Every arc gauge that shows a flight maximum (arcmax) puts that label inside its own tile and
--    above the tile's bottom title, at the three target zones (800x480, 480x320, 480x272), and
--    centred on the tile.
--
-- Themes built from a layout.lua (Urban, Grid, Deck, @Kevd, @KSE4, @KSE5) are not read here.
-- The accounting stubs supply EdgeTX and the module loader. Exit status: 0 green, 1 failed expectations.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_theme_box_values.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()

local Fonts = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()

local failures, checks = 0, 0
local function check(ok, what)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. what)
  elseif verbose then
    print("ok   " .. what)
  end
end

local Engine = _G.rfsuite.require("widgets/dashboard/engine.lua")
local Utils = _G.rfsuite.require("widgets/dashboard/objects/common.lua")
assert(type(Engine) == "table" and type(Engine.beginBuild) == "function", "widgets/dashboard/engine.lua did not load")

local THEMES = { "default", "rfstatus", "@aerc", "@aerc-n", "@rt-rc", "@rt-rc-n", "@srb-rc" }
local PHASES = { "preflight", "inflight", "postflight" }
local ZONES = {
  { w = 800, h = 480, set = "lrg" },
  { w = 480, h = 320, set = "std" },
  { w = 480, h = 272, set = "std" },
}
-- objects/gauge.lua: an arc with its title at the bottom keeps this many pixels for it.
local ARC_TITLE_BAND = 22

local function exists(rel)
  local f = io.open(ROOT .. "/src/rfsuite/" .. rel, "rb")
  if not f then return false end
  f:close()
  return true
end

-- The theme's boxes as the runtime resolves them for a zone.
local function phaseBoxes(theme, state)
  local layout = Utils.resolveValue(theme.layout, nil, state)
  local boxes = Utils.resolveValue(theme.boxes, nil, state) or {}
  return layout, boxes
end

-- The rects the engine gives `boxes` on `zone`, with the nodes of each box rendered alone.
local function renderEach(theme, boxes, zone, state)
  local out = {}
  local build = Engine.beginBuild({ x = 0, y = 0, w = zone.w, h = zone.h }, state,
    { layout = theme.layout, boxes = boxes })
  for i = 1, #build.rects do
    local rect = build.rects[i]
    local one = { rects = { rect }, nodes = {}, cursor = 1 }
    Engine.stepBuild(one, state, 1)
    out[#out + 1] = { rect = rect, nodes = one.nodes }
  end
  return out
end

local function labelTexts(nodes)
  local out = {}
  for _, n in ipairs(nodes) do
    if n.type == "label" then
      local text = n.text
      if type(text) == "function" then text = text() end
      out[#out + 1] = { node = n, text = text }
    end
  end
  return out
end

local function baseState(zone)
  return { zoneW = zone.w, zoneH = zone.h, themeConfig = {} }
end

local loaded = 0
for _, themeName in ipairs(THEMES) do
  for _, phase in ipairs(PHASES) do
    local rel = "widgets/dashboard/themes/" .. themeName .. "/" .. phase .. ".lua"
    if exists(rel) then
      local theme = _G.rfsuite.require(rel)
      check(type(theme) == "table", rel .. " loads")
      if type(theme) == "table" then
        loaded = loaded + 1
        local where = themeName .. " " .. phase

        -- 1. The link quality box prints "%".
        do
          local zone = ZONES[1]
          local state = baseState(zone)
          state.lq = 99
          local _, boxes = phaseBoxes(theme, state)
          local linkBoxes = {}
          for _, box in ipairs(boxes) do
            if box.source == "link" and (box.type or "text") == "text" and box.subtype == "telemetry" then
              linkBoxes[#linkBoxes + 1] = box
            end
          end
          for _, item in ipairs(renderEach(theme, linkBoxes, zone, state)) do
            local seen = nil
            for _, l in ipairs(labelTexts(item.nodes)) do
              if type(l.text) == "string" and string.find(l.text, "99", 1, true) then seen = l.text end
            end
            check(seen == "99%", where .. ": the link quality box shows 99 as 99% (" .. tostring(seen) .. ")")
          end
        end

        -- 2. The max label of an arc lies inside its tile, above the title, centred.
        for _, zone in ipairs(ZONES) do
          local state = baseState(zone)
          local _, boxes = phaseBoxes(theme, state)
          local arcs = {}
          for _, box in ipairs(boxes) do
            if box.type == "gauge" and box.subtype == "arc" and box.arcmax then arcs[#arcs + 1] = box end
          end
          if #arcs > 0 then
            local last = {}
            for _, box in ipairs(arcs) do last[Utils.statFields(box.source, "max")] = 77 end
            state.flight = { armed = false, current = {}, last = last }
            for _, item in ipairs(renderEach(theme, arcs, zone, state)) do
              local rect, box = item.rect, item.rect.box
              local label = nil
              for _, l in ipairs(labelTexts(item.nodes)) do
                if type(l.text) == "string" and string.find(l.text, "77", 1, true)
                  and string.find(l.text, "Max", 1, true) then
                  label = l.node
                end
              end
              local tag = string.format("%s %dx%d, %s arc", where, zone.w, zone.h, tostring(box.source))
              check(label ~= nil, tag .. ": a max label is drawn")
              if label then
                local font = Fonts[zone.set].XS
                local band = box.titlepos == "bottom" and ARC_TITLE_BAND or 0
                local bottom = rect.y + rect.h - band
                check(label.y >= rect.y and label.y + font.line <= bottom,
                  string.format("%s: the max label (y %d..%d) lies inside the tile and above its title (y %d..%d)",
                    tag, label.y, label.y + font.line, rect.y, bottom))
                if label.align == CENTER then
                  local centre = label.x + label.w / 2
                  local tileCentre = rect.x + rect.w / 2
                  check(math.abs(centre - tileCentre) <= 1,
                    string.format("%s: a centred max label is centred on the tile (%.1f, tile %.1f)", tag, centre, tileCentre))
                end
              end
            end
          end
        end
      end
    end
  end
end

check(loaded >= 18, "the shipped phase themes were read (" .. loaded .. " phase files)")

print(string.format("%d theme box checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
