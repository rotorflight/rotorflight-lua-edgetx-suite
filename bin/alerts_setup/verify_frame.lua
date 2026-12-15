-- The frame the setup assistants share (app/pages/wizards/frame.lua) against the helicopter setup's own
-- view (app/pages/helicopter_setup/view.lua): both draw one card with one number row, at the three
-- screens the suite targets, and every part the two have in common must stand in the same place in
-- the same colour and font. Run from the repository root: lua5.3 bin/alerts_setup/verify_frame.lua
local failures, checks = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": helicopter setup " .. tostring(expected) .. ", frame " .. tostring(actual))
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
Stubs.clearCard(); Stubs.install("."); Stubs.reset()
local WIDTHS = dofile("bin/dashboard/edgetx_font_widths.lua")
local Frame = assert(loadfile("src/rfsuite/app/pages/wizards/frame.lua"))()
local View = assert(loadfile("src/rfsuite/app/pages/helicopter_setup/view.lua"))()

-- Colours stand for their role, so a role taken wrongly shows.
local palette = setmetatable({}, { __index = function(_, role) return role end })
local TITLE, CARD, PLACE, COUNTER = "Battery", "Voltage", "(2/3)", "Step 4/19"

local function helicopter(width, height)
  local L = setmetatable({ steps = { [4] = TITLE }, numberedSteps = {}, cardCount = "(%d/%d)", cardPlace = "%s (%d/%d)",
    stepCounter = "Step %d/19" }, { __index = function(_, key) return key end })
  for i = 1, 19 do L.numberedSteps[i] = i .. ". step" end
  local number = { kind = "number", label = "Warning", min = 0, max = 10, get = function() return 1 end, set = function() end }
  local card = { title = CARD, rows = { number } }
  local w = { L = L, palette = palette, step = 4, card = 2, cards = { card, card, card }, canEdit = true, canNext = true,
    dirty = {}, openStepMenu = function() end, requestSteps = function() end }
  local job = View.new(w, { w = width, h = height }, {})
  while not job:step() do end
  return job.children
end

local function frame(width, height)
  local list, m = {}, Frame.metrics(width, height)
  local nothing = function() end
  Frame.append(list, m, palette, { title = TITLE, card = CARD, place = PLACE, counter = COUNTER, onHeader = nothing, status = "",
    back = { text = "back", press = nothing }, exit = { text = "exit", press = nothing } })
  Frame.placeRows(list, m, palette, { { type = "label", text = "Warning", font = SMLSIZE }, { type = "numberEdit" },
    { type = "rectangle" } }, m.textY)
  Frame.appendForward(list, m, palette, "continue", nothing)
  return list, m
end

local function value(v) if type(v) == "function" then return v() end return v end
local function first(list, kind, test)
  for _, n in ipairs(list) do if n.type == kind and test(n) then return n end end
  return {}
end
local function button(text, y)
  return function(n) return value(n.text) == text and (not y or n.y == y) end
end
local function text(wanted) return function(n) return value(n.text) == wanted end end

for _, screen in ipairs({ { 800, 480 }, { 480, 320 }, { 480, 272 } }) do
  local W, H = screen[1], screen[2]
  local tag = W .. "x" .. H .. " "
  local fonts = WIDTHS[W >= 700 and "lrg" or "std"]
  lcd.sizeText = function(s, font)
    local f = font == MIDSIZE and fonts.L or font == SMLSIZE and fonts.XS or fonts.STD
    local n = 0
    for _, c in utf8.codes(tostring(s or "")) do n = n + (f[c] or f[110]) end
    return n, f.line
  end
  local theirs = helicopter(W, H)
  local ours, m = frame(W, H)
  local function same(name, a, b, fields)
    equal(a.type ~= nil and b.type ~= nil, true, tag .. name .. " is drawn by both")
    for _, field in ipairs(fields) do equal(a[field], b[field], tag .. name .. " " .. field) end
  end
  local BOX = { "x", "y", "w", "h", "color" }
  local BUTTON = { "x", "y", "w", "h", "color", "textColor", "font" }
  local function rectangles(list)
    local found = {}
    for _, n in ipairs(list) do if n.type == "rectangle" then found[#found + 1] = n end end
    return found
  end
  local a, b = rectangles(ours), rectangles(theirs)
  same("page", a[1] or {}, b[1] or {}, BOX)
  same("card", a[2] or {}, b[2] or {}, BOX)
  for _, name in ipairs({ "back", "exit", "continue" }) do
    same(name, first(ours, "button", button(name)), first(theirs, "button", button(name)), BUTTON)
  end
  -- The helicopter setup's header box ends before its `?`; the assistants have none, so it runs on to
  -- the same margin it has on the left.
  local box = first(ours, "button", button("", 2))
  same("header box", box, first(theirs, "button", button("", 2)), { "x", "y", "h", "color" })
  equal(box.x + box.w, W - box.x, tag .. "the header box ends at the margin it starts at")
  same("topic", first(ours, "label", text(TITLE)), first(theirs, "label", text(TITLE)), { "x", "y", "h", "font", "color" })
  -- There the card's name and place are one text, here the place is one of its own.
  same("card name", first(ours, "label", text(CARD)), first(theirs, "label", text(CARD .. " " .. PLACE)),
    { "x", "y", "h", "font", "color" })
  same("counter", first(ours, "label", text(COUNTER)), first(theirs, "label", text(COUNTER)), { "y", "h", "font", "color" })
  -- The chevron between the topic and the card: its points, from the two lines right of the topic.
  local function chevron(list)
    local out = {}
    for _, n in ipairs(list) do
      if n.type == "line" and n.color == "muted" then
        for _, p in ipairs(n.pts) do out[#out + 1] = p[1] .. "," .. p[2] end
        out[#out + 1] = tostring(n.thickness)
      end
    end
    return table.concat(out, " ")
  end
  equal(chevron(ours) ~= "", true, tag .. "the chevron is drawn")
  equal(chevron(ours), chevron(theirs), tag .. "chevron")
  -- The status line: the label above the footer.
  local function status(list) return first(list, "label", function(n) return n.y == m.statusY end) end
  same("status line", status(ours), status(theirs), { "x", "y", "w", "font", "color" })
  -- A row: its label and its control in the same columns.
  same("row label", first(ours, "label", text("Warning")), first(theirs, "label", text("Warning")), { "x", "font", "color" })
  same("row control", first(ours, "numberEdit", function() return true end), first(theirs, "numberEdit", function() return true end),
    { "x", "w", "h" })
  -- Back comes first in the wheel's order, the forward button last.
  local order = {}
  for _, n in ipairs(ours) do if n.type == "button" then order[#order + 1] = n.text end end
  equal(order[1], "back", tag .. "first in the wheel's order")
  equal(order[#order], "continue", tag .. "last in the wheel's order")
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
