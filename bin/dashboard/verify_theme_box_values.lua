-- Checks two literal box values the shipped phase themes declare, through the real theme modules,
-- the real grid of widgets/dashboard/engine.lua and the real object renderers, offline:
--
--   lua5.3 bin/dashboard/verify_theme_box_values.lua
--   lua5.3 bin/dashboard/verify_theme_box_values.lua --verbose
--
-- 1. Every text box showing the link quality (source "link") prints the reading with "%", as
--    lib/sensors.lua declares RQly, the first sensor of the link search list. The boxes named in
--    LINK_UNIT_FOLLOWS_SOURCE print "dB" instead while state.lqSource says the reading came from
--    1RSS or 2RSS (a signal strength), and go back to "%" when it no longer does. The other link
--    boxes are not checked for that case.
-- 2. Every arc gauge that shows a flight maximum (arcmax) puts that label inside its own tile and
--    above the tile's bottom title, at the three target zones (800x480, 480x320, 480x272), and
--    centred on the tile. @AERC Nitro keeps its label in the arc opening, 300 px into the tile, as
--    shipped, where the zone is wide and at least 360 px tall; there that position is checked
--    instead of the centring. Its arcs are also checked in the full-screen body (800x420), on both
--    sides of that height limit (800x360, 800x350) and in a wide, shallow zone (800x240).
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
-- Phase-theme link boxes whose unit follows state.lqSource.
local LINK_UNIT_FOLLOWS_SOURCE = { ["@rt-rc-n preflight"] = true, ["@srb-rc inflight"] = true }
local ZONES = {
  { w = 800, h = 480, set = "lrg" },
  { w = 480, h = 320, set = "std" },
  { w = 480, h = 272, set = "std" },
}
-- The label height of a font on a zone, from bin/dashboard/edgetx_font_widths.lua; nil for a font
-- that file has no metrics for (the standard font, 0).
local function lineHeight(zone, font)
  local set = Fonts[zone.set]
  if font == SMLSIZE then return set.XS.line end
  if font == MIDSIZE then return set.L.line end
  if font == DBLSIZE then return set.bold_XL.line end
  return nil
end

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
      out[#out + 1] = { node = n, text = text, getter = type(n.text) == "function" }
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
          local follows = LINK_UNIT_FOLLOWS_SOURCE[where] == true
          local rendered = renderEach(theme, linkBoxes, zone, state)
          if follows then check(#rendered == 1, where .. ": one live link quality box (" .. #rendered .. ")") end
          for _, item in ipairs(rendered) do
            local seen, getter = nil, nil
            for _, l in ipairs(labelTexts(item.nodes)) do
              if type(l.text) == "string" and string.find(l.text, "99", 1, true) then
                seen = l.text
                if l.getter then getter = l.node.text end
              end
            end
            check(seen == "99%", where .. ": the link quality box shows 99 as 99% (" .. tostring(seen) .. ")")
            if follows then
              check(getter ~= nil, where .. ": the link quality box draws its value through a getter")
              if getter then
                -- The same box, the reading and its sensor changed between two frames.
                local steps = {
                  { lq = 99, src = "RQly", want = "99%" },
                  { lq = -85, src = "1RSS", want = "-85dB" },
                  { lq = -90, src = "2RSS", want = "-90dB" },
                  { lq = 85, src = "RQly", want = "85%" },
                  { lq = -85, src = "1RSS", want = "-85dB" },
                  { lq = -85, src = "RQly", want = "-85%" },
                }
                for _, st in ipairs(steps) do
                  state.lq, state.lqSource = st.lq, st.src
                  local got = getter()
                  check(got == st.want, string.format("%s: link %s from %s shows as %s (%s)",
                    where, tostring(st.lq), st.src, st.want, tostring(got)))
                end
                state.lq, state.lqSource = 99, nil
              end
            end
          end
        end

        -- 2. The max label of an arc lies inside its tile, above the title, centred.
        local zones = ZONES
        if themeName == "@aerc-n" then
          zones = { ZONES[1], ZONES[2], ZONES[3], { w = 800, h = 420, set = "lrg" }, { w = 800, h = 360, set = "lrg" },
            { w = 800, h = 350, set = "lrg" }, { w = 800, h = 240, set = "lrg" } }
        end
        for _, zone in ipairs(zones) do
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
              local label, title = nil, nil
              for _, l in ipairs(labelTexts(item.nodes)) do
                if l.getter and type(l.text) == "string" and string.find(l.text, "77", 1, true)
                  and string.find(l.text, "Max", 1, true) then
                  label = l.node
                elseif not l.getter and box.title ~= nil then
                  title = l.node
                end
              end
              local tag = string.format("%s %dx%d, %s arc", where, zone.w, zone.h, tostring(box.source))
              check(label ~= nil, tag .. ": a max label is drawn")
              check(title ~= nil, tag .. ": a title is drawn")
              if label and title then
                -- The title's top, as objects/common.lua places a title at the bottom of a tile.
                local floor = title.y
                local line = lineHeight(zone, label.font)
                if line then
                  check(label.y >= rect.y and label.y + line <= floor,
                    string.format("%s: the max label (y %d..%d) lies inside the tile and above its title (y %d)",
                      tag, label.y, label.y + line, floor))
                else
                  -- No metrics here for this font: only where the label starts is checked.
                  check(label.y >= rect.y and label.y < floor,
                    string.format("%s: the max label starts inside the tile, above its title (y %d, title %d; font height not checked)",
                      tag, label.y, floor))
                end
                check(label.align == CENTER, tag .. ": the max label is centred")
                if themeName == "@aerc-n" and zone.w >= 760 and zone.h >= 360 then
                  check(label.y == rect.y + 300 and label.x == rect.x + 20 and label.w == rect.w - 24,
                    string.format("%s: the max label keeps its shipped place in the arc opening (x %d y %d w %d, tile x %d y %d w %d)",
                      tag, label.x, label.y, label.w, rect.x, rect.y, rect.w))
                else
                  local centre = label.x + label.w / 2
                  local tileCentre = rect.x + rect.w / 2
                  check(math.abs(centre - tileCentre) <= 1,
                    string.format("%s: the max label's box is centred on the tile (%.1f, tile %.1f)", tag, centre, tileCentre))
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
