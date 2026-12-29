-- The line above the ranges on the Modes page: "Active ranges", "Unsaved changes" and "+ Add" stand clear of each other on
-- every screen width, in English and German. Run from the repository root under lua5.3.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end
local World = dofile("bin/setup/channel_pages_world.lua")

-- The texts' widths in EdgeTX's small font (v2.12.6, radio/src/fonts/lvgl/{std,lrg}/lv_font_en_XS.c), advances and kerning
-- added up as LVGL does: "Active ranges" with 1 and with 20 of 20 slots, then "Unsaved changes".
local SCREENS = {
  { name = "480 wide", content = 468, widths = { en = { 116, 123, 101 }, de = { 114, 121, 169 } } },
  { name = "800 wide", content = 788, widths = { en = { 162, 172, 142 }, de = { 159, 169, 239 } } }
}
local SMALL = 7 -- any value of its own, so that another font shows
-- The same texts' lengths in bytes: a wording of another length ends the test, so that its width is measured too.
local LENGTHS = { en = { 21, 22, 15 }, de = { 21, 22, 26 } }
local function translator(language)
  local texts = assert(loadfile("src/rfsuite/i18n/" .. language .. ".lua"))()
  return { t = function(key)
    local node = texts
    for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
    return type(node) == "string" and node or key
  end }
end

for _, screen in ipairs(SCREENS) do
  for _, language in ipairs({ "en", "de" }) do
    local i18n = translator(language)
    local unsavedText = i18n.t("app.pages.setup_modes.unsaved_changes")
    local activeText = i18n.t("app.pages.setup_modes.active_ranges")
    for at, count in ipairs({ 1, 20 }) do
      local activeLine = activeText .. ": " .. count .. " / 20"
      local texts, widths = { [activeLine] = at, [unsavedText] = 3 }, screen.widths[language]
      local function width(text)
        local n = texts[text]
        assert(n and #text == LENGTHS[language][n], "not measured: " .. tostring(text))
        return widths[n]
      end
      World.Controls.textSize = function(text, font)
        assert(font == SMALL, "measured in another font than it is drawn in")
        return width(text), 17
      end
      local name = screen.name .. ", " .. language .. ", " .. count .. " of 20 ranges"
      local ranges = {}
      for slot = 1, count do ranges[slot] = { 0, 0, 40, 80 } end
      local h = World.openModes(ranges)
      h.width, h.i18n = screen.content, i18n
      SMLSIZE = SMALL
      local function label(text) return h.find(function(c) return c.type == "label" and c.text == text end)[1] end
      check(label(unsavedText) == nil, name .. ": nothing unsaved is said before a change")
      h.pick("AUX 2")
      local active, unsaved = label(activeLine), label(unsavedText)
      local add = h.find(function(c) return c.type == "button" and c.text == "+ Add" end)[1]
      check(active ~= nil and unsaved ~= nil and add ~= nil, name .. ": all three are drawn")
      if active and unsaved and add then
        local activeEnd, unsavedEnd = active.x + width(active.text), unsaved.x + width(unsaved.text)
        check(unsaved.y == active.y, name .. ": on one line")
        check(unsaved.font == SMALL and active.font == SMALL, name .. ": in the small font")
        check(unsaved.x >= activeEnd + 8, name .. ": starts at " .. unsaved.x .. ", the text before it ends at " .. activeEnd)
        check(unsavedEnd <= add.x - 8, name .. ": ends at " .. unsavedEnd .. ", the button starts at " .. add.x)
      end
    end
  end
end

print(string.format("Modes status line: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
