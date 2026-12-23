-- Values a pilot has changed and not saved yet, and the link is lost for a while. The same flight controller comes back: the
-- values are still on the page and Save sends what a Save without the loss sends, not the EEPROM write alone. Another one
-- comes back: nothing of the page is written to it.
-- Every page that reads its values from the flight controller, on the real dashboard with the real tool, its pages, the
-- save pipeline and the MSP queue, with two scripted boards. The pages come from the test of each part:
--   assert(loadfile("bin/msp/draft_world.lua"))("name of the test", pages)
-- A page is its menu id and where the value stands that is changed; without that the first number of its `config`. `menu` and
-- `tile`: how the pilot gets there, where the menu does not always offer it, and `replies(replies)`: what the board has for it.
local TITLE, PAGES = ...
local _ENV = assert(loadfile("bin/msp/board_world.lua"))(TITLE)

-- What a page keeps beside the value to know which of its records were touched.
local TOUCHED = { dirtySlots = 1, dirtyChannels = 5, edited = 1 }
-- Passes without a link, a tenth of a second each. The dashboard closes the tool, and the page with it, after 20 of them.
local LOSSES = { 5, 18 }
-- Written on a save of any page: the EEPROM and the restart. The clock is set again after a restart.
local STORE = { [EEPROM] = true, [REBOOT] = true }
local CLOCK = { [10] = true, [99] = true, [246] = true }

local CARD = { setup_power_alerts_page = true, setup_power_preferences_page = true }

-- The page opened with one value changed as its control does it; answers how to read and change the value.
local function changedPage(id, path, page)
  newWorld(false, page.replies)
  if page.tile then
    -- A page the menu offers only for one kind of ESC: by its own tile, once the flight controller has named the ESC.
    reopenPage(page.menu, true, true)
    assert(run(400, function() return w.state.menu.isEntryEnabled(page.tile) end), id .. ": its tile is not offered")
    w.state.pendingMenuOpen = page.tile
    assert(run(100, function() return w.state.menu.getCurrentMenuId() == id end), id .. ": the tile did not open")
    assert(run(400, function()
      w.page = hidden("getActivePageModule")()
      return w.page and w.page.canSave and w.page.canSave() and w.queue:isProcessed()
    end), id .. " was never ready to save")
  else
    reopenPage(id, true)
  end
  run(60)
  local ui = find(w.page.onSave, "ui")
  if #path == 0 then
    local keys = {}
    for key, value in pairs(ui.config) do if type(value) == "number" then keys[#keys + 1] = tostring(key) end end
    table.sort(keys)
    path = { "config", keys[1] }
  end
  local function value(set)
    local t = ui
    for i = 1, #path - 1 do t = type(t) == "table" and t[path[i]] or nil end
    if t and set ~= nil then t[path[#path]] = set end
    return t and t[path[#path]]
  end
  local was = value()
  local now = nil
  if type(was) == "boolean" then now = not was elseif type(was) == "number" then now = was + 1 end
  check(now ~= nil, id .. ": a value to change (control)", table.concat(path, "."))
  local function change()
    value(now)
    ui.dirty = true
    for field, index in pairs(TOUCHED) do if type(ui[field]) == "table" then ui[field][index] = true end end
    if type(ui.runtime) == "table" and ui.runtime.edited == nil then ui.runtime.edited = {} end
    run(5)
  end
  return ui, value, was, now, change
end

-- What a Save sends to the board, command by command with its bytes.
local function saved(board)
  local from = w.cycle
  save()
  local result = outcome()
  local sent, own = {}, false
  for _, e in ipairs(w.log) do
    if e.board == board and e.at > from and (#e.bytes > 0 or STORE[e.cmd]) and not CLOCK[e.cmd] then
      sent[#sent + 1] = e.cmd .. ":" .. table.concat(e.bytes, ",")
      if not STORE[e.cmd] then own = true end
    end
  end
  return table.concat(sent, " "), own, result
end

for _, page in ipairs(PAGES) do
  do
    local id, path = page[1], { table.unpack(page, 2) }
    local ui, value, was, now, change = changedPage(id, path, page)
    change()
    check(value() == now, id .. ": the change stands without a loss (control)", value())
    local expected, own = saved("A")
    check(own or CARD[id], id .. ": Save sends the page's own write (control)", expected)

    for _, passes in ipairs(LOSSES) do
      ui, value, was, now, change = changedPage(id, path, page)
      change()
      lose(passes)
      back("A")
      run(200)
      local label = id .. ", " .. passes .. " passes without a link"
      check(samePage() and value() == now, label .. ": the change still stands", value())
      check(ui.dirty == true, label .. ": and counts as not saved")
      local sent = saved("A")
      check(sent == expected, label .. ": Save sends what it sends without the loss", sent .. " instead of " .. expected)
      if CARD[id] then check(ui.dirty == false, label .. ": Save stores it in the model's file") end
    end

    ui, value, was, now, change = changedPage(id, path, page)
    change()
    lose(10)
    back("B")
    run(200)
    local sent = saved("B")
    check(sent == "", id .. ": another flight controller gets nothing of it", sent)
  end
end
finish()
