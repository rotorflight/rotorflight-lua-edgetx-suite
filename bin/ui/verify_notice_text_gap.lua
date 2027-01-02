-- The notice box leaves room between its message and the button, with the radio's font widths.
--   lua5.3 bin/ui/verify_notice_text_gap.lua
--   lua5.3 bin/ui/verify_notice_text_gap.lua --source-root <other-checkout>
-- Builds the box of ui/loading_overlay.lua for the three colour screens, in the area below the tool's
-- header and in the whole screen, with the notices that wrap to several lines and with made-up ones of
-- one to nine lines. The message's rows are counted here on their own, by EdgeTX's own font tables.
-- No pixels are read. Exit 0 green, 1 failed checks, 2 bad CLI.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]ui$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/ui/verify_notice_text_gap.lua [--source-root <checkout>]\n")
  os.exit(2)
end

local GAP = 8
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
SMLSIZE, MIDSIZE, STDSIZE = 1, 2, 0
local set
local function sizeText(value, font)
  local face = font == SMLSIZE and set.XS or font == MIDSIZE and set.L or set.STD
  local width = 0
  for _, code in utf8.codes(tostring(value)) do width = width + assert(face[code], "no width for " .. code) end
  return width, face.line
end
lcd = { sizeText = sizeText }
_G.rfsuite = { palette = setmetatable({}, { __index = function() return 0 end }) }
local Overlay = assert(loadfile(root .. "/src/rfsuite/ui/loading_overlay.lua"))()

-- LVGL's own way: broken at blanks and at a line end, a word wider than the line inside it.
local function rowsOf(text, width)
  local rows = 0
  for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
    rows = rows + 1
    local used = 0
    for word in string.gmatch(line, "%S+") do
      local w = sizeText(word, SMLSIZE)
      if used > 0 and used + sizeText(" ", SMLSIZE) + w > width then rows, used = rows + 1, 0
      elseif used > 0 then used = used + sizeText(" ", SMLSIZE) end
      used = used + w
      while used > width do rows, used = rows + 1, used - width end
    end
  end
  return rows
end

local SCREENS = {
  { name = "800x480", w = 800, h = 480, header = 62, fonts = Widths.lrg },
  { name = "480x320", w = 480, h = 320, header = 45, fonts = Widths.std },
  { name = "480x272", w = 480, h = 272, header = 45, fonts = Widths.std },
}
local texts = {}
for _, language in ipairs({ "en", "de" }) do
  local app = assert(loadfile(root .. "/src/rfsuite/i18n/" .. language .. ".lua"))().app
  texts[#texts + 1] = { name = language .. ", restart the radio", title = app.restart_radio.title,
    message = app.restart_radio.message }
end
for lines = 1, 9 do
  texts[#texts + 1] = { name = lines .. " line(s)", title = "Notice", message = string.rep("A page\n", lines - 1) .. "A page" }
end

local touching = 0
for _, screen in ipairs(SCREENS) do
  set = screen.fonts
  for _, header in ipairs({ screen.header, 0 }) do
    for _, text in ipairs(texts) do
      for _, bar in ipairs({ false, true }) do
        local h = screen.h - header
        local label = string.format("%s, %d px high, %s%s", screen.name, h, text.name, bar and ", with a bar" or "")
        local children = {}
        Overlay.append(children, { x = 0, y = header, w = screen.w, h = h, title = text.title, message = text.message,
          bar = bar, progress = 0.5, action = { text = "OK" } })
        local box, message, button, track = children[1], nil, nil, nil
        for _, node in ipairs(children) do
          if node.type == "label" and node.font == SMLSIZE then message = node end
          if node.type == "button" then button = node end
          if node.type == "rectangle" and node ~= box and track == nil then track = node end
        end
        local rows = rowsOf(message.text, message.w)
        local free = (bar and track.y or button.y) - (message.y + rows * set.XS.line)
        -- Where the screen has no height left, the lines go before the gap.
        local full = box.h >= h - 16
        check(free >= GAP or full and free >= 0, label .. ": the message ends above what follows", free .. " px free, " .. rows .. " row(s)")
        if free < GAP then touching = touching + 1 end
        check(button.y + button.h <= box.y + box.h, label .. ": the button stands in the box")
        check(box.h <= h - 16 and box.y >= header and box.y + box.h <= screen.h and box.x >= 0 and box.x + box.w <= screen.w,
          label .. ": the box stands on the screen", string.format("%d + %d, %d + %d", box.x, box.w, box.y, box.h))
      end
    end
  end
end
print(string.format("%d checks, %d failed; %d message(s) with less than %d px free below them", checks, failures, touching, GAP))
os.exit(failures == 0 and 0 or 1)
