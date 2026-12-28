-- A Save that writes the connected model's own file asks the flight controller on the link who it is first, on every
-- page that writes one. The page says so (`savesModelFile`, docs/reference/saving.md) and the host asks; where the page
-- says nothing, or cannot answer, nothing fails on the screen. So the question is looked for on the wire here.
-- The shared part of the tests of that rule, on top of bin/msp/board_world.lua:
--   local _ENV = assert(loadfile("bin/msp/model_file_save_world.lua"))("name of the test")
local TITLE = ...
local _ENV = assert(loadfile("bin/msp/board_world.lua"))(TITLE)

local function ui() return assert(find(w.page.onSave, "ui"), "no page state") end
-- The row's own setter: the first edit of a page takes the file's values with it, for the comparison at Save.
local function row(setter, value)
  return function() assert(find(w.page.build, setter), "no " .. setter)()(value) end
end
-- Board A connected, its model with a file of its own, the page open and drawn. `way`: opens it, where the menu does not have it at once.
local function openStored(menuId, way)
  newWorld()
  local MP, session = _G.rfsuite.require("lib/model_preferences.lua"), _G.rfsuite.session
  local prefs = MP.loadByMcuId(session.mcu_id, true)
  prefs.battery.flighttime, prefs.battery.consumption_warning_percentage, prefs.battery.smartfuel_publish = 300, 39, true
  prefs.audio_events.esc_threshold, prefs.audio_events.esc_critical = 70, 80
  assert(MP.saveByMcuId(session.mcu_id, prefs))
  Msp().setModelPreferences(MP.loadByMcuId(session.mcu_id, true))
  if way then way(menuId) else reopenPage(menuId, true) end
  assert(run(400, function() return w.queue:isProcessed() and not w.state.pendingBuildUI end), menuId .. " was not drawn")
end

local function watchFile()
  local id, open, seen = _G.rfsuite.session.mcu_id, io.open, { writes = 0 }
  io.open = function(path, mode)
    if type(mode) == "string" and string.find(mode, "w", 1, true) and string.find(path, id, 1, true) then
      seen.writes = seen.writes + 1
      seen.asked = seen.asked or got("A", seen.from, { [UID] = true })
    end
    return open(path, mode)
  end
  seen.release = function() io.open = open end
  return seen
end
local function settled() return w.state.saveOutcome ~= nil or Pipeline().hasOutcome() end

-- Every page of the list edited and saved, on its board and with another one answering behind the link.
local function savePages(PAGES)
  for _, page in ipairs(PAGES) do
    for _, swapped in ipairs({ false, true }) do
      local label = (page.name or page.id) .. (swapped and ", another flight controller answers" or "")
      openStored(page.id, page.way)
      page.edit()
      check(type(w.page.savesModelFile) == "function" and w.page.savesModelFile() == true, label .. ": the page says that it writes the model's file")
      if swapped then silentSwap(0) end
      local file = watchFile()
      file.from = w.cycle
      save()
      run(600, settled)
      file.release()
      if swapped then
        local progress = Pipeline().getProgress()
        check(file.writes == 0, label .. ": no file is written", file.writes)
        check(progress and progress.result and progress.result.reason == "other_board", label .. ": the pilot is told",
          progress and progress.result and progress.result.reason)
      else
        check(file.writes > 0, label .. ": the file is written (control)", file.writes)
        check(file.asked ~= nil and string.sub(file.asked, 1, 3) == tostring(UID), label .. ": the id is answered before the file is written", file.asked)
      end
    end
  end
end

-- ─── In the source: no page writes the file without saying so ───────────────────────────────────
-- What writes a model's file, directly or for the page that loads it.
local WRITERS = { "settings_core/model_page_changes.lua", "settings_core/model_changes.lua", "settings_core/power_card_changes.lua",
  "settings_core/esc_current_limit_changes.lua", "saveByMcuId(", "EditTarget.saveChanges(", "EditTarget.save(" }
-- Helpers of the pages: a page that loads one writes through it.
local HELPERS = { ["app/pages/setup/power/card_part.lua"] = true, ["app/pages/settings/dashboard/edit_target.lua"] = false,
  ["app/pages/settings/dashboard/theme_settings_io.lua"] = false, ["app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua"] = false }
-- Loaded without a Save of the page's own that would write the file.
local EXEMPT = {
  ["app/pages/settings/dashboard/edit_target.lua"] = "writes for Per-Model overrides and the theme settings, which say so",
  ["app/pages/settings/dashboard/theme_settings_io.lua"] = "the themes' editors, inside the theme settings page, which says so",
  ["app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua"] = "keeps the limit an ESC read brought, no Save",
  ["app/pages/setup/power/card_part.lua"] = "writes for Battery and SmartFuel, which say so",
}
local function writes(source)
  source = string.gsub(source, "%-%-[^\n]*", "")
  for i = 1, #WRITERS do if string.find(source, WRITERS[i], 1, true) then return WRITERS[i] end end
  for helper, forPage in pairs(HELPERS) do if forPage and string.find(source, helper, 1, true) then return helper end end
end
local function silent(path, source)
  local by = writes(source)
  if not by or EXEMPT[path] or string.find(source, "[%.:]savesModelFile%s*%(") then return nil, by end
  return by, by
end
check(silent("app/pages/x/page.lua", 'local C = loadModule("lib/settings_core/model_page_changes.lua")') ~= nil, "control: a page that writes and says nothing is found")
check(silent("app/pages/x/page.lua", 'local C = loadModule("app/pages/setup/power/card_part.lua")') ~= nil, "control: one that writes through a helper is found")
check(silent("app/pages/x/page.lua", '-- lib/settings_core/model_page_changes.lua') == nil, "control: a comment is no write")

-- Which test looks through which pages: the pages of one model's settings, the dashboard's, and all others.
local function MODEL_PAGES(path)
  for _, folder in ipairs({ "setup/power/", "setup/model/", "settings/audio/", "alerts_setup/", "wizards/", "tools/flight_log/" }) do
    if string.sub(path, 1, #folder + 10) == "app/pages/" .. folder then return true end
  end
  return false
end
local function DASHBOARD_PAGES(path) return string.sub(path, 1, 29) == "app/pages/settings/dashboard/" end

-- The pages `inside(path)` takes: none writes the file without saying so. The number of those that write.
local function scanPages(inside)
  local found, list = 0, io.popen("find src/rfsuite/app/pages -name '*.lua'")
  for path in list:lines() do
    local file = assert(io.open(path, "rb"))
    local relative = string.gsub(path, "^src/rfsuite/", "")
    local quiet, by
    if inside(relative) then quiet, by = silent(relative, file:read("a")) end
    file:close()
    if by then found = found + 1 end
    if inside(relative) then check(quiet == nil, relative .. ": writes the model's file and says so", quiet) end
  end
  list:close()
  return found
end

for name, value in pairs({ ui = ui, row = row, openStored = openStored, watchFile = watchFile, settled = settled, savePages = savePages,
  scanPages = scanPages, MODEL_PAGES = MODEL_PAGES, DASHBOARD_PAGES = DASHBOARD_PAGES }) do rawset(_ENV, name, value) end
return _ENV
