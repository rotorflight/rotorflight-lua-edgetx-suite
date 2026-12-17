-- Settings > Audio > Events > ESC and Setup > Power > Preferences show settings of the model that is
-- connected. The page can be open before the model is known, over a lost link, and while another model
-- takes its place: what it then saves has to be what was read for, or changed for, that very model.
-- Offline, from the repository root:
--
--   lua5.3 bin/settings/verify_settings_own_model.lua [--verbose] [--every]
--
-- The ESC page's save is stopped at every tenth line, other ones in each series, before and after each
-- file write and at the lines that follow one. --every stops it at each instruction (some minutes).
--
-- The real page modules, the real settings/common.lua and the real power/model_preferences.lua run. The
-- models' files are tables here, the session is set as tasks/msp/runtime.lua publishes it, and the controls
-- are recorded, so a value is changed through the row the page has drawn.
--
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local verbose, every = false, false
for i = 1, #(arg or {}) do
  if arg[i] == "--verbose" then verbose = true
  elseif arg[i] == "--every" then every = true
  else io.stderr:write("usage: lua5.3 bin/settings/verify_settings_own_model.lua [--verbose] [--every]\n") os.exit(2) end
end

local checks, failures = 0, 0
local scenario = ""
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. scenario .. ": " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  elseif verbose then
    print("ok   " .. scenario .. ": " .. label)
  end
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local out = {}
  for k, v in pairs(value) do out[k] = copy(v) end
  return out
end

local function dump(value)
  if type(value) ~= "table" then return tostring(value) end
  local keys = {}
  for k in pairs(value) do keys[#keys + 1] = k end
  table.sort(keys)
  for i, k in ipairs(keys) do keys[i] = k .. "=" .. dump(value[k]) end
  return "{" .. table.concat(keys, " ") .. "}"
end

-- --- the world --------------------------------------------------------------------------------------

local A, B, NEW = "aaaa", "bbbb", "cccc"
local files, radio, rows, reports, rebuilds
local page, ctx
local radioFile -- what the last save of the radio's settings has stored
local radioFails -- the radio's file cannot be written
local runtimeId -- the id tasks/msp/runtime.lua has and has not put into the session yet

local Controls = { STATIC_SECTION_H = 30 }
function Controls.appendStaticSectionHeader() return 30 end
function Controls.appendNumberField(_, _, _, _, label, opts)
  rows[#rows + 1] = { label = type(label) == "function" and label or function() return label end, get = opts.get, set = opts.set }
  return 40
end
function Controls.appendComboSelect(_, _, _, _, label, _, selected, onSelect)
  rows[#rows + 1] = { label = function() return label end, get = function() return selected end, set = onSelect }
  return 40
end
function Controls.appendRadioSwitch(_, _, _, _, label, get, set)
  rows[#rows + 1] = { label = function() return label end, get = type(get) == "function" and get or function() return get end, set = set }
  return 40
end

-- A place a stop can come at: before a file is written, and after it.
local stopHere = nil
local function stopPoint() if stopHere then stopHere() end end

local Store = {}
function Store.saveByMcuId(id, prefs)
  -- As the real store: settings that were not read are not saved.
  if type(prefs) ~= "table" or prefs.loadError ~= nil then return false, "unread" end
  stopPoint()
  files[id] = copy(prefs)
  stopPoint()
  return true
end
function Store.buildPath(id) return id .. ".lua" end

function _G.getTime() return 0 end
function _G.loadScript(path)
  local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
  if relative == "ui/controls.lua" then return function() return Controls end end
  if relative == "lib/model_preferences.lua" then return function() return Store end end
  if relative == "tasks/msp/runtime.lua" then
    return function() return { getState = function() return { values = { mcuId = runtimeId or _G.rfsuite.session.mcu_id } } end } end
  end
  return loadfile("src/rfsuite/" .. relative)
end

local function newWorld()
  files = {
    [A] = { audio_events = { esc_threshold = 70, esc_critical = 80 }, inflight = { step = 7 },
      battery = { smartfuel_model_type = 1, smartfuel_source = 1, smartfuel_publish = false,
        esc_current_limit = 120, esc_current_limit_origin = "am32" } },
    [B] = { audio_events = { esc_threshold = 75, esc_critical = 85 }, inflight = { step = 8 },
      battery = { smartfuel_model_type = 2, smartfuel_source = 2, smartfuel_publish = true,
        esc_current_limit = 60, esc_current_limit_origin = "yge" } },
    [NEW] = { inflight = { step = 9 } }
  }
  radio = { audio_events = { esc_threshold = 90, esc_critical = 110, mcu_temperature = false, esc_temperature = true } }
  radioFile = copy(radio)
  reports, rebuilds, runtimeId, radioFails = {}, 0, nil, false
  _G.rfsuite = { palette = {}, session = {}, paths = dofile("src/rfsuite/lib/paths.lua") }
end

-- As publish() leaves the session: the id and that model's settings together, or neither.
local function connect(id)
  _G.rfsuite.session.mcu_id = id
  _G.rfsuite.session.modelPreferences = id and copy(files[id]) or nil
end

local function build()
  rows = {}
  ctx.children, ctx.x, ctx.y, ctx.w, ctx.h = {}, 0, 0, 400, 400
  page.build(ctx)
end

local function open(path)
  page = page or assert(loadfile("src/rfsuite/app/pages/" .. path .. "/page.lua"))()
  ctx = {
    preferences = radio,
    savePreferences = function() if radioFails == "stopped" then error("CPU limit", 0) end if radioFails then return false, "io" end
      stopPoint()
      radioFile = copy(radio)
      stopPoint()
      return true
    end,
    requestRebuild = function() rebuilds = rebuilds + 1 end,
    reportSave = function(report) reports[#reports + 1] = report end
  }
  build()
end

-- One pass of the host: the page's wakeup, then the build it asked for.
local function pass()
  local before = rebuilds
  if page.wakeup then page.wakeup(ctx) end
  if rebuilds ~= before then build() end
end

local function row(prefix)
  for _, r in ipairs(rows) do
    if string.sub(r.label(), 1, #prefix) == prefix then return r end
  end
  error(scenario .. ": no row " .. prefix)
end

local function refused(words)
  local last = reports[#reports]
  equal(last ~= nil and last.ok ~= true and string.find(last.message, words, 1, true) ~= nil, true, "the pilot is told: " .. words)
end
local CHANGED, GONE = "not loaded for the connected model", "Connect the flight controller"
local UNREAD = "this model's settings have not been read from the SD card"

-- --- the pages --------------------------------------------------------------------------------------

local ESC = {
  path = "settings/audio/events/esc", row = "Warning", value = 99,
  own = function(id) local e = files[id].audio_events return e and (e.esc_threshold .. "/" .. e.esc_critical) end,
  edited = "99/80", shownA = 70, shownB = 75, shownNone = 90
}
local POWER = {
  path = "setup/power/preferences", row = "ESC Current Limit", value = 99,
  own = function(id)
    local b = files[id].battery
    return b and table.concat({ b.smartfuel_model_type, b.smartfuel_source, tostring(b.smartfuel_publish), b.esc_current_limit,
      tostring(b.esc_current_limit_origin) }, "/")
  end,
  edited = "1/1/false/99/hand", shownA = 120, shownB = 60, shownNone = 0
}

local function begin(name, P, id)
  scenario = P.path .. ", " .. name
  if page then page.onClose() end
  page = nil
  newWorld()
  connect(id)
  open(P.path)
end

for _, P in ipairs({ ESC, POWER }) do
  local function untouched(first)
    for _, id in ipairs({ A, B, NEW }) do equal(dump(files[id]), first[id], "file of " .. id .. " untouched") end
  end
  local function snapshot() return { [A] = dump(files[A]), [B] = dump(files[B]), [NEW] = dump(files[NEW]) } end

  begin("one model all the time, one value changed", P, A)
  equal(row(P.row).get(), P.shownA, "the model's value is shown")
  row(P.row).set(P.value)
  pass()
  equal(page.onSave(ctx), true, "saved")
  equal(P.own(A), P.edited, "only that value is changed")
  equal(files[A].inflight.step, 7, "the rest of the file stays")
  equal(page.hasUnsavedChanges(), false, "clean after the save")

  for _, withPass in ipairs({ true, false }) do
    begin("opened before the model, nothing changed, " .. (withPass and "shown" or "saved at once"), P, nil)
    local first, own = snapshot(), P.own(A)
    equal(row(P.row).get(), P.shownNone, "without a model")
    connect(A)
    if withPass then
      pass()
      equal(row(P.row).get(), P.shownA, "the model's value is shown once it is there")
      local asked = rebuilds
      pass()
      equal(rebuilds, asked, "one build for it")
    end
    equal(page.onSave(ctx), true, "saved")
    equal(P.own(A), own, "the model keeps its values")
    equal(dump(files[B]), first[B], "no other model is written")
  end

  begin("opened before the model, changed, then the model comes", P, nil)
  local first = snapshot()
  local radioFirst = dump(radio)
  row(P.row).set(P.value)
  connect(A)
  pass()
  equal(row(P.row).get(), P.value, "the change stays on the page")
  equal(page.onSave(ctx), false, "refused")
  refused(CHANGED)
  untouched(first)
  equal(dump(radio), radioFirst, "the radio's settings untouched")
  equal(page.hasUnsavedChanges(), true, "still not saved")
  page.onClose()
  build()
  equal(row(P.row).get(), P.shownA, "opened again it shows the model's value")
  row(P.row).set(P.value)
  equal(page.onSave(ctx), true, "and saves a change of it")
  equal(P.own(A), P.edited, "to the model")

  begin("changed, the link is lost, the same model is back", P, A)
  first = snapshot()
  row(P.row).set(P.value)
  connect(nil)
  pass()
  equal(page.onSave(ctx), false, "refused while it is away")
  refused(GONE)
  untouched(first)
  equal(dump(radio), radioFirst, "the radio's settings untouched")
  equal(row(P.row).get(), P.value, "the change stays on the page")
  connect(A)
  pass()
  equal(page.onSave(ctx), true, "saved when it is back")
  equal(P.own(A), P.edited, "to the model")

  begin("another model, nothing changed", P, A)
  first = snapshot()
  connect(nil)
  pass()
  connect(B)
  pass()
  equal(row(P.row).get(), P.shownB, "its value is shown")
  local ownB = P.own(B)
  equal(page.onSave(ctx), true, "saved")
  equal(P.own(B), ownB, "it keeps its values")
  equal(dump(files[A]), first[A], "the first model is not written")

  begin("another model, changed for the first", P, A)
  first = snapshot()
  row(P.row).set(P.value)
  connect(nil)
  pass()
  connect(B)
  pass()
  equal(page.onSave(ctx), false, "refused")
  refused(CHANGED)
  untouched(first)
  equal(dump(radio), radioFirst, "the radio's settings untouched")

  begin("another model with the same values, changed for it", P, A)
  files[B].audio_events, files[B].battery = copy(files[A].audio_events), copy(files[A].battery)
  connect(B)
  pass()
  row(P.row).set(P.value)
  equal(page.onSave(ctx), true, "saved")
  equal(P.own(B), P.edited, "to that model")

  begin("the id is there, the model's settings are not", P, nil)
  first = snapshot()
  page.onClose()
  _G.rfsuite.session.mcu_id = A
  build()
  row(P.row).set(P.value)
  connect(A)
  equal(page.onSave(ctx), false, "refused")
  untouched(first)
end

-- --- a read stopped on the way --------------------------------------------------------------------------
-- Opened from the dashboard, a pass can be stopped at any line by the radio's instruction limit. Here every
-- further line of it raises too, so that nothing of the pass comes after the stop. The page's wakeup is stopped at each of its lines in turn.

-- True when the wakeup was stopped, false once it has fewer lines than `n`. The rebuilds it asked for stay.
local function stoppedWakeup(n)
  local count, out = 0, false
  pcall(function()
    debug.sethook(function()
      local source = debug.getinfo(2, "S").source
      if string.find(source, "verify_settings_own_model", 1, true) then return end
      count = count + 1
      if count >= n then out = true error("CPU limit", 0) end
    end, "l")
    page.wakeup(ctx)
  end)
  debug.sethook()
  return out
end

for _, P in ipairs({ ESC, POWER }) do
  for _, way in ipairs({ { "it comes, then goes", nil, A, nil }, { "another and back", A, B, A }, { "it stays", nil, A, A }, { "it goes and is back", A, nil, A } }) do
    local label, first, second, last = way[1], way[2], way[3], way[4]
    local stops, radioOff, fileOff, shownOff, n = 0, 0, 0, 0, 0
    repeat
      n = n + 1
      begin("a stopped read, " .. label, P, first)
      local radioWas, filesWere = radio.audio_events.esc_threshold .. "/" .. radio.audio_events.esc_critical, { [A] = P.own(A), [B] = P.own(B) }
      connect(second)
      local stopped = stoppedWakeup(n)
      if stopped then stops = stops + 1 end
      -- Saved at once for the model that is there then.
      connect(last)
      page.onSave(ctx)
      if radio.audio_events.esc_threshold .. "/" .. radio.audio_events.esc_critical ~= radioWas then radioOff = radioOff + 1 end
      if P.own(A) ~= filesWere[A] or P.own(B) ~= filesWere[B] then fileOff = fileOff + 1 end
      -- And again, shown first by the passes that follow.
      begin("a stopped read, " .. label, P, first)
      connect(second)
      local asked = rebuilds
      stoppedWakeup(n)
      if rebuilds ~= asked then build() end
      connect(last)
      pass()
      pass()
      if last ~= nil and (row(P.row).get() ~= P.shownA or (P == ESC and row(P.row).label() ~= "Warning [Model]")) then shownOff = shownOff + 1 end
    until not stopped or n > 2000
    equal(stops > 0 and n < 2000, true, "the wakeup was stopped at its lines")
    equal(radioOff, 0, "stops after which the radio's levels changed")
    equal(fileOff, 0, "stops after which a model's file changed")
    equal(shownOff, 0, "stops after which the page does not show the model's value")
  end
end

-- An edit made after a stopped read is the one thing a save changes, and it is never lost.
for _, P in ipairs({ ESC, POWER }) do
  local wrong, n, stopped = 0, 0, nil
  repeat
    n = n + 1
    begin("edited after a stopped read", P, A)
    connect(B)
    stopped = stoppedWakeup(n)
    local shown = row(P.row).get()
    row(P.row).set(P.value)
    connect(A)
    pass()
    local ok = page.onSave(ctx)
    local stored = P.own(A) == P.edited
    -- Read through for B before the edit, or still A's page: refused for A then, or saved.
    if row(P.row).get() ~= P.value or ok ~= (shown == P.shownA) or stored ~= ok then wrong = wrong + 1 end
  until not stopped or n > 2000
  equal(wrong, 0, "stops after which the edit is lost, or more than it is saved")
end

-- The setter of a row stopped at each of its lines: the value shown is never taken for an unchanged one.
do
  local wrong, n, count, stopped = 0, 0, 0, false
  repeat
    n, count, stopped = n + 1, 0, false
    begin("a stopped change", POWER, A)
    local set = row(POWER.row).set
    pcall(function()
      debug.sethook(function()
        if string.find(debug.getinfo(2, "S").source, "verify_settings_own_model", 1, true) then return end
        count = count + 1
        if count >= n then stopped = true error("CPU limit", 0) end
      end, "l")
      set(POWER.value)
    end)
    debug.sethook()
    local changed = row(POWER.row).get() == POWER.value
    connect(nil)
    pass()
    connect(A)
    pass()
    if changed and row(POWER.row).get() ~= POWER.value then wrong = wrong + 1 end
  until not stopped or n > 200
  equal(wrong, 0, "stops after which a change is taken away again")
end

-- --- a save stopped on the way --------------------------------------------------------------------------
-- The ESC page's save stopped on its way, and before and after each of the two files is written.
-- Once: the pass goes on where the stop is caught; on: every further line of it raises too. After it the
-- pilot saves again, opens the page again, or another model comes first. Then each value on the page is in
-- the file that owns it, or the page says that it is not saved.

-- Answers whether it was stopped, the steps it counted, and which of them were at a file write.
local function stoppedSave(n, on)
  local count, out, writes = 0, false, {}
  local function step()
    count = count + 1
    if count == n or (on and count > n) then out = true error("CPU limit", 0) end
  end
  stopHere = function() writes[#writes + 1] = count + 1 step() end
  pcall(function()
    debug.sethook(function()
      if not string.find(debug.getinfo(2, "S").source, "verify_settings_own_model", 1, true) then step() end
    end, every and "" or "l", every and 1 or 0)
    page.onSave(ctx)
  end)
  debug.sethook()
  stopHere = nil
  return out, count, writes
end

local function inItsFile()
  local id = _G.rfsuite.session.mcu_id
  local own = id and files[id].audio_events
  local warning = own and own.esc_threshold or radioFile.audio_events.esc_threshold
  return row("Warning").get() == warning and row("MCU").get() == radioFile.audio_events.mcu_temperature
end

local AFTER = {
  { "saved again", function() return page.onSave(ctx) == true and inItsFile() and not page.hasUnsavedChanges() end },
  { "set back and saved", function(first)
    row("Warning").set(first)
    return page.onSave(ctx) == true and inItsFile() and not page.hasUnsavedChanges()
  end },
  { "opened again", function()
    page.onClose()
    build()
    if not (inItsFile() or page.hasUnsavedChanges()) then return false end
    return page.onSave(ctx) == true and inItsFile()
  end },
  { "another model in between", function(first, id)
    connect(nil)
    pass()
    connect(B)
    pass()
    page.onSave(ctx)
    if files[B].audio_events.esc_threshold ~= 75 or files[B].audio_events.esc_critical ~= 85 then return false end
    if id and radioFile.audio_events.esc_threshold ~= 90 then return false end
    connect(nil)
    pass()
    connect(id)
    pass()
    return page.onSave(ctx) == true and inItsFile()
  end },
  { "set back, another model in between", function(first, id)
    row("Warning").set(first)
    connect(nil)
    pass()
    connect(B)
    pass()
    -- The whole radio file is written by a save that the other model is there for.
    if page.onSave(ctx) and radioFile.audio_events.esc_threshold ~= 90 then return false end
    if files[B].audio_events.esc_threshold ~= 75 or (id and radioFile.audio_events.esc_threshold ~= 90) then return false end
    connect(nil)
    pass()
    connect(id)
    pass()
    -- Without a model the page goes on showing the last one's until it is saved.
    if id and row("Warning").get() ~= first then return false end
    return page.onSave(ctx) == true and inItsFile() and row("Warning").get() == first
  end }
}

local series = 0
for _, id in ipairs({ A, NEW, "none" }) do
  for _, on in ipairs({ false, true }) do
    for _, after in ipairs(AFTER) do
      local wrong, firstWrong, stops = 0, nil, 0
      local model = id ~= "none" and id or nil
      local function try(n)
        begin("a save stopped on the way, model " .. id .. (on and ", on" or ", once") .. ", " .. after[1], ESC, model)
        local first = row("Warning").get()
        row("Warning").set(99)
        row("MCU").set(true)
        local stopped, steps, writes = stoppedSave(n, on)
        local ran, good = pcall(after[2], first, model)
        if not (ran and good) then wrong, firstWrong = wrong + 1, firstWrong or n end
        if stopped then stops = stops + 1 end
        return steps, writes
      end
      -- Not stopped at first: how many steps there are, and where the files are written.
      local steps, writes = try(math.huge)
      equal(wrong, 0, "a save that is not stopped")
      equal(#writes, model and 4 or 2, "each file is written once")
      series = series + 1
      local stride = every and 1 or 10
      local at = {}
      for n = every and 1 or series % stride + 1, steps, stride do at[n] = true end
      for i = 1, #writes do
        for n = writes[i], writes[i] + (i % 2 == 0 and 15 or 0) do at[n] = true end
      end
      for n = 1, steps do if at[n] then try(n) end end
      equal(stops > 20, true, "the save was stopped on its way")
      equal(wrong, 0, "stops of " .. stops .. " after which a value is neither stored nor said to be unsaved, first " .. tostring(firstWrong))
    end
  end
end

-- Only a row of the radio's changed: a save of it stopped on its way leaves nothing of the model waiting,
-- and the next save does not need the model back.
for _, on in ipairs({ false, true }) do
  local wrong, firstWrong, stops = 0, nil, 0
  local function try(n)
    begin("a save of a radio-wide row stopped on the way" .. (on and ", on" or ", once"), ESC, A)
    local own = dump(files[A])
    row("MCU").set(true)
    local stopped, steps = stoppedSave(n, on)
    if stopped then stops = stops + 1 end
    connect(nil)
    pass()
    connect(B)
    pass()
    local good = row("Warning").get() == 75 and page.onSave(ctx) == true
    if not (good and radioFile.audio_events.mcu_temperature == true and radioFile.audio_events.esc_threshold == 90
        and files[B].audio_events.esc_threshold == 75 and dump(files[A]) == own) then
      wrong, firstWrong = wrong + 1, firstWrong or n
    end
    return steps
  end
  local steps = try(math.huge)
  for n = 1, steps, every and 1 or 5 do try(n) end
  equal(stops > 20, true, "the save was stopped on its way")
  equal(wrong, 0, "stops of " .. stops .. " after which it is refused or stores a wrong value, first " .. tostring(firstWrong))
end

-- --- ESC: the radio's own settings on the same page ---------------------------------------------------

-- Settings that were not read from the card are the declared defaults, marked: the store refuses to save them
-- (lib/model_preferences.lua saveByMcuId), and the page says why.
begin("a level changed while the model's settings are marked", ESC, A)
_G.rfsuite.session.modelPreferences = { loadError = "CPU limit" }
page.onReload(ctx)
build()
row(ESC.row).set(99)
equal(page.onSave(ctx), false, "the level is refused")
refused(UNREAD)
equal(radioFile.audio_events.esc_threshold, 90, "the radio keeps its level")
equal(ESC.own(A), "70/80", "the model's file is unchanged")
-- What the notice asks: the flight controller connected again, the page opened again.
connect(A)
page.onReload(ctx)
build()
equal(row(ESC.row).get(), 70, "opened again, the page shows the model's own level")
row(ESC.row).set(99)
equal(page.onSave(ctx), true, "and stores what is changed after that")
equal(ESC.own(A), "99/80", "the model has that level and keeps its other one")

begin("a level changed while the model's settings are marked, the board gone by the Save", ESC, A)
_G.rfsuite.session.modelPreferences = { loadError = "CPU limit" }
page.onReload(ctx)
build()
row(ESC.row).set(99)
connect(nil)
pass()
equal(page.onSave(ctx), false, "the level is refused")
refused(GONE)
equal(radioFile.audio_events.esc_threshold, 90, "the radio keeps its level")
equal(ESC.own(A), "70/80", "the model's file is unchanged")

begin("a radio-wide change before the model comes", ESC, nil)
row("MCU").set(true)
connect(A)
pass()
equal(row(ESC.row).label(), "Warning [Model]", "the level is marked as the model's")
equal(row(ESC.row).get(), 70, "and is the model's")
equal(page.hasUnsavedChanges(), true, "the change still waits")
equal(page.onSave(ctx), true, "saved")
equal(radio.audio_events.mcu_temperature, true, "the radio-wide change is stored")
equal(radio.audio_events.esc_threshold, 90, "the radio's level stays")
equal(ESC.own(A), "70/80", "the model's levels stay")

begin("nothing of the model changed, saved during a loss", ESC, A)
row("MCU").set(true)
connect(nil)
pass()
equal(page.onSave(ctx), true, "saved")
equal(radio.audio_events.mcu_temperature, true, "the radio-wide change is stored")
equal(radio.audio_events.esc_threshold .. "/" .. radio.audio_events.esc_critical, "90/110", "the model's levels do not become the radio's")

begin("the model's file takes the levels, the radio's file fails", ESC, A)
row(ESC.row).set(99)
row("MCU").set(true)
radioFails = true
equal(page.onSave(ctx), false, "reported")
equal(ESC.own(A), "99/80", "the model has its level")
radioFails = false
connect(nil)
pass()
equal(page.onSave(ctx), true, "the radio's part is saved without the model")
equal(radio.audio_events.mcu_temperature, true, "and stored")
equal(radio.audio_events.esc_threshold, 90, "without the model's level")
begin("the same, then the level is set back", ESC, A)
row(ESC.row).set(99)
radioFails = true
page.onSave(ctx)
radioFails = false
row(ESC.row).set(70)
connect(B)
pass()
equal(row(ESC.row).get(), 70, "that is an edit and stays")
equal(page.onSave(ctx), false, "and is not saved for another model")
refused(CHANGED)

for _, there in ipairs({ B, "none" }) do
  begin("a level and a radio-wide row changed, then " .. there, ESC, A)
  row(ESC.row).set(99)
  row("MCU").set(true)
  connect(there ~= "none" and there or nil)
  pass()
  equal(page.onSave(ctx), false, "refused")
  equal(radio.audio_events.mcu_temperature, false, "the radio-wide change is not stored either")
  refused("Nothing on this page was saved")
end

for _, how in ipairs({ true, "stopped" }) do
begin("the radio's file fails (" .. tostring(how) .. "), the level is set back, a model without levels comes", ESC, nil)
row(ESC.row).set(99)
radioFails = how
local ran, answer = pcall(page.onSave, ctx)
equal(ran and answer, false, "not saved")
radioFails = false
equal(row(ESC.row).get(), 99, "the change stays on the page")
row(ESC.row).set(90)
connect(NEW)
pass()
equal(row(ESC.row).get(), 90, "the radio's level is shown")
equal(page.onSave(ctx), true, "saved")
equal(radioFile.audio_events.esc_threshold, 90, "and stays the radio's")
end

begin("a radio level out of range, a model without levels", ESC, nil)
radio.audio_events.esc_threshold = 50
connect(NEW)
page.onReload(ctx)
equal(row(ESC.row).get(), 60, "shown within the range")
equal(page.onSave(ctx), true, "saved")
equal(radioFile.audio_events.esc_threshold, 60, "and the radio has the level shown")
equal(files[NEW].audio_events, nil, "the model none")

begin("a model loses its own level on the card", ESC, NEW)
row(ESC.row).set(99)
equal(page.onSave(ctx), true, "saved")
files[NEW].audio_events = nil
connect(nil)
connect(NEW)
page.onSave(ctx)
equal(radioFile.audio_events.esc_threshold, 90, "it does not become the radio's")
equal(files[NEW].audio_events and files[NEW].audio_events.esc_threshold, 99, "the model has it again, as the page shows")

begin("a save stopped before the model's file is written, then the model anew", ESC, NEW)
row(ESC.row).set(99)
local write = Store.saveByMcuId
Store.saveByMcuId = function() error("CPU limit", 0) end
equal(pcall(page.onSave, ctx), false, "stopped")
Store.saveByMcuId = write
equal(page.hasUnsavedChanges(), true, "still not saved")
equal(page.onSave(ctx), true, "saved again")
equal(files[NEW].audio_events and files[NEW].audio_events.esc_threshold, 99, "and written by that save")
connect(nil)
connect(NEW)
equal(page.onSave(ctx), true, "saved once more")
equal(radioFile.audio_events.esc_threshold, 90, "the radio's level stays")
equal(files[NEW].audio_events and files[NEW].audio_events.esc_threshold, 99, "the model has its level")

begin("changed and saved without a model", ESC, nil)
equal(row(ESC.row).label(), "Warning", "no mark")
row(ESC.row).set(95)
equal(page.onSave(ctx), true, "saved")
equal(radio.audio_events.esc_threshold, 95, "to the radio")
-- The rows drawn before the save are the ones the pilot goes on using.
row(ESC.row).set(97)
row("MCU").set(true)
equal(row(ESC.row).get(), 97, "a change right after it is shown")
equal(page.hasUnsavedChanges(), true, "and waits")
equal(page.onSave(ctx), true, "and is saved")
equal(radio.audio_events.esc_threshold, 97, "to the radio")
equal(radio.audio_events.mcu_temperature, true, "with the row beside it")
page.onClose()
build()
equal(page.hasUnsavedChanges(), false, "opened again nothing waits")
row(ESC.row).set(96)
equal(page.onSave(ctx), true, "saved again")
connect(NEW)
pass()
equal(row(ESC.row).get(), 96, "a model without levels shows what the radio has now")
connect(A)
pass()
equal(row(ESC.row).get(), 70, "a model that comes then is shown")
equal(page.onSave(ctx), true, "and saved")
equal(ESC.own(A), "70/80", "with its own levels")

begin("a model without levels of its own", ESC, nil)
connect(NEW)
pass()
equal(page.onSave(ctx), true, "saved")
equal(files[NEW].audio_events, nil, "gets none by a save")
row(ESC.row).set(95)
equal(page.onSave(ctx), true, "saved after a change")
equal(files[NEW].audio_events and files[NEW].audio_events.esc_threshold, 95, "gets the level changed")
equal(files[NEW].audio_events and files[NEW].audio_events.esc_critical, nil, "and only that")
equal(radio.audio_events.esc_threshold, 90, "the radio's level stays")

-- --- Power > Preferences: a model that stores nothing yet ----------------------------------------------

begin("a model without stored values", POWER, nil)
equal(_G.rfsuite.session.modelPreferences, nil, "the page puts no settings where there are none")
connect(NEW)
pass()
row(POWER.row).set(POWER.value)
equal(page.onSave(ctx), true, "a change made for it is saved")
equal(files[NEW].battery and files[NEW].battery.esc_current_limit, 99, "to it")
equal(files[NEW].inflight.step, 9, "and the rest of its file stays")

-- The answer with the id can be stopped by the instruction limit before the settings are loaded for it:
-- the runtime has the id then, and one pass later the session has it too, without settings.
begin("the id's answer is stopped before the settings are loaded", POWER, nil)
local stored = dump(files[A])
runtimeId = A
equal(page.onSave(ctx), false, "refused while only the runtime has the id")
refused(GONE)
_G.rfsuite.session.mcu_id = A
pass()
equal(page.onSave(ctx), false, "refused while the session has the id alone")
refused(UNREAD)
equal(dump(files[A]), stored, "the model's file untouched")

begin("Preferences with the model's settings marked", POWER, A)
_G.rfsuite.session.modelPreferences = { loadError = "CPU limit" }
page.onReload(ctx)
build()
equal(row(POWER.row).get(), 0, "shows its default while unread")
row(POWER.row).set(99)
equal(page.onSave(ctx), false, "refuses while unread")
refused(UNREAD)
equal(files[A].battery.esc_current_limit, 120, "the model's file is unchanged")

if failures > 0 then
  print(string.format("%d of %d checks failed", failures, checks))
  os.exit(1)
end
print(string.format("settings belong to the model they were read for: %d checks passed", checks))
