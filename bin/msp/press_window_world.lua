-- What the pilot does between the press of Save and the first write, while the flight controller is still asked who it is:
-- the save is carried out as it was pressed, or its end is said. Each way out is told apart by where the pilot ends up.
--   assert(loadfile("bin/msp/press_window_world.lua"))("name of the test", pages)
-- A page: its menu id; `card`, the key it writes into the model's file; `writes`, the command it sends; `set`, how a value
-- is changed; `open`, how it is opened where that is not by its id alone; `ways`, where not all of them apply.
local TITLE, PAGES = ...
local _ENV = assert(loadfile("bin/msp/board_world.lua"))(TITLE)

local function text(o) return (string.gsub(tostring(o), "@i18n%((.-)%)@", "%1")) end
local function said()
  local o = w.state.saveOutcome
  if o then return text(o.message) end
  local r = Pipeline().hasOutcome() and Pipeline().getProgress().result
  return r and (r.status .. "/" .. tostring(r.reason) .. "/saved=" .. tostring(r.saved)) or nil
end

local function onCard(key)
  local MP = _G.rfsuite.require("lib/model_preferences.lua")
  for _, root in ipairs(MP.getUserRoots()) do
    local f = _G.io.open(root .. "/" .. MP.normalizeMcuId(w.id) .. ".lua", "r")
    if f then
      local all = _G.io.read(f, 100000)
      _G.io.close(f)
      return tonumber(string.match(all, "\n    " .. key .. " = ([%d%.]+),")) or nil
    end
  end
end

local function start(page, landing)
  newWorld()
  w.id = _G.rfsuite.session.mcu_id
  if page.open then page.open(_ENV) else reopenPage(page[1], true) end
  if not landing then w.state.landingMenuId = nil end
  run(40)
  w.state.preferences.general.reload_confirm = false
  local ui = find(w.page.onSave, "ui") or find(w.page.build, "ui")
  if page.ready then page.ready(_ENV, ui) end
  page.set(ui, _ENV)
  ui.dirty = true
  run(3)
  return ui
end

-- Pressed, asked, no answer yet.
local function press()
  w.mute[UID] = true
  local from = w.cycle
  save()
  run(4)
  local asked = false
  for _, e in ipairs(w.requests) do asked = asked or (e.at > from and e.cmd == UID) end
  return from, asked
end

local function sentAt(from, cmd)
  for _, e in ipairs(w.log) do if e.at > from and e.cmd == cmd and #e.bytes > 0 then return e.at end end
end

for _, page in ipairs(PAGES) do
  local id = page[1]
  local ways = page.ways or { "back", "left", "silent", "offscreen", "again" }
  for _, way in ipairs(ways) do
    local label = id .. ", " .. way
    start(page, way == "landing")
    local from, asked = press()
    check(asked, label .. ": the flight controller is asked and has not answered (control)")
    check(not (page.writes and sentAt(from, page.writes)) and not (page.card and onCard(page.card)), label .. ": and nothing is out (control)")
    if way == "back" then
      hidden("onBack")("key")
      run(3)
      check(pageOpen() and w.state.menu.getCurrentMenuId() == id and not w.state.leavePromptVisible, label .. ": the page stays until the save is on its way",
        pageOpen() and tostring(w.state.menu.getCurrentMenuId()) .. (w.state.leavePromptVisible and ", asked" or "") or "tool closed")
    elseif way == "left" or way == "silent" or way == "unanswered" then
      w.left = true
      if way == "unanswered" then w.mute[page.writes] = true end
      run(4)
    elseif way == "offscreen" then
      w.full = false
      run(4)
    elseif way == "reload" then
      hidden("onReload")()
      run(4)
    elseif way == "again" then
      save()
      run(4)
    end
    if way ~= "silent" then w.mute[UID] = nil end
    local told
    for _ = 1, 300 do
      run(1)
      told = told or pageOpen() and said()
    end
    if way == "unanswered" then
      check(not pageOpen(), label .. ": the tool is closed (control)")
      w.mute[page.writes], w.left, w.full = nil, nil, true
      reopenPage("settings_general_page", true, true)
      for _ = 1, 60 do run(1); told = told or said() end
    end
    if way == "left" or way == "silent" or way == "offscreen" then check(not pageOpen(), label .. ": the tool is closed (control)") end
    w.mute[UID] = nil
    local out = page.writes and sentAt(from, page.writes) or page.card and onCard(page.card)
    -- Off the screen the tool is dropped in that very pass; an ESC write needs no page and goes out also then.
    if way == "silent" or (way == "offscreen" and page.card) then
      check(not out, label .. ": nothing is written (control)")
      w.left, w.full = nil, true
      reopenPage("settings_general_page", true, true)
      for _ = 1, 60 do
        run(1)
        told = told or said()
      end
      check(told and (string.find(told, "page_changed", 1, true) or string.find(told, "fc_unanswered", 1, true)),
        label .. ": and that is said when the tool is opened again", told)
    else
      check(out or way == "unanswered", label .. ": the save is carried out", told)
    end
    -- The page's close hook lets go of what the write is for: it has to come behind the write.
    if page.release and out and (way == "left" or way == "offscreen" or way == "back") then
      local gone = sentAt(from, page.release)
      check(gone ~= nil or way == "back", label .. ": the page lets go of it (control)")
      check(not gone or out < gone, label .. ": and only behind the write", tostring(out) .. ", released " .. tostring(gone))
    end
    if way == "unanswered" then
      check(told and string.find(told, "write_unconfirmed", 1, true), label .. ": no answer to the write, said when the tool is opened again", told)
    end
    if way == "again" then check(not told or not (string.find(told, "busy", 1, true) or string.find(told, "read_required", 1, true)), label .. ": and the second press is not refused", told) end
    if way == "reload" then
      local first = sentAt(from, page.writes)
      local target = sentAt(from, 244)
      check(first and (not target or first < target), label .. ": the values go out before the reload reads", tostring(first) .. ", reload " .. tostring(target))
      local ui = find(w.page.onSave, "ui") or find(w.page.build, "ui")
      check(ui.saving ~= true, label .. ": and the page does not stay in its saving view")
    end
  end
end
finish()
