-- Settings > Audio > Events and Setup > Model write into two stores. Neither is written while the radio's settings are
-- not read, also where the radio save is the one that refuses.
-- Run at the repository root with Lua 5.3:  lua5.3 bin/settings/verify_two_store_saves_unread.lua
-- Exit status 0: every check passed and every control was valid; 1: a check failed or a control was void.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
Stubs.install(".")
local nativePrint = print
local pilotReads = dofile("bin/settings_core/pilot_reads.lua")
local UNREAD_TEXT = "could not be read from the SD card"
local failures, voids = 0, 0

local function fail(label)
  failures = failures + 1
  nativePrint("FAIL " .. label)
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for _, value in ipairs(nested) do
    local found = find(value, wanted, seen)
    if found ~= nil then return found end
  end
end

-- Settings > Audio > Events > ESC with a model-scoped level and a radio-wide switch changed. The model's file and the radio's
-- file are counted; the radio's settings are marked as not read (marked) or read (control).
local function audioLeg(marked)
  local rows, modelWrites, radioWrites, reports = {}, 0, 0, {}
  local Controls = { STATIC_SECTION_H = 30 }
  function Controls.appendStaticSectionHeader() return 30 end
  function Controls.appendNumberField(_, _, _, _, label, o)
    rows[#rows + 1] = { label = type(label) == "function" and label or function() return label end, get = o.get, set = o.set }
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
  local Store = {}
  function Store.buildPath(id) return id .. ".lua" end
  -- The model file's writer (lib/settings_core/model_page_changes.lua), counted.
  local Editor = {}
  function Editor.save(session, _, changes)
    modelWrites = modelWrites + 1
    for _, change in ipairs(changes) do session.modelPreferences.audio_events[change.key] = change.value end
    return true
  end
  _G.getTime = function() return 0 end
  _G.loadScript = function(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == "ui/controls.lua" then return function() return Controls end end
    if relative == "lib/model_preferences.lua" then return function() return Store end end
    if relative == "lib/settings_core/model_page_changes.lua" then return function() return Editor end end
    if relative == "tasks/msp/runtime.lua" then
      -- A board that is connected and has said which one it is.
      return function() return { setModelPreferences = function() return true end, getState = function()
        return { lastConnected = true, link = { up = true, cleaned = true, id = "aaaa" }, values = { mcuId = "aaaa" } }
      end } end
    end
    return loadfile("src/rfsuite/" .. relative)
  end
  _G.rfsuite = { palette = {}, session = { mcu_id = "aaaa", modelPreferencesFile = "aaaa.lua",
    modelPreferences = { modelStoreRead = true, audio_events = { esc_threshold = 70, esc_critical = 80 } } },
    paths = dofile("src/rfsuite/lib/paths.lua") }
  local radio = { audio_events = { esc_threshold = 90, esc_critical = 110, esc_temperature = true } }
  if marked then radio.loadError = "the file could not be read" end
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/settings/audio/events/esc/page.lua"))())
  local rebuilds = 0
  local ctx = { preferences = radio, requestRebuild = function() rebuilds = rebuilds + 1 end,
    savePreferences = function() radioWrites = radioWrites + 1; return true end,
    reportSave = function(r) reports[#reports + 1] = r end }
  local function build() rows = {}; ctx.children, ctx.x, ctx.y, ctx.w, ctx.h = {}, 0, 0, 400, 400; page.build(ctx) end
  build()
  local warning, switch
  -- The first one is the ESC's; the MCU's comes after it.
  for _, r in ipairs(rows) do
    if string.sub(r.label(), 1, 7) == "Warning" and not warning then warning = r end
    if not switch and r.get() == true and string.find(r.label(), "ESC", 1, true) then switch = r end
  end
  assert(warning, "the ESC page drew no Warning row")
  warning.set(99)
  assert(switch, "the ESC page drew no ESC Temperature switch")
  switch.set(false)
  -- One pass of the host: the page's wakeup, then the build it asked for.
  local before = rebuilds
  if page.wakeup then page.wakeup(ctx) end
  if rebuilds ~= before then build() end
  local answer = page.onSave(ctx)
  if page.onClose then page.onClose() end
  local last = reports[#reports]
  return modelWrites, radioWrites, answer, pilotReads(last)
end

-- Setup > Model with its radio part (model name sync) and its board part changed. The radio save and
-- the board write through the save pipeline are counted.
-- `answer` is what the radio save answers, where it does not write.
local function setupModelLeg(marked, answer)
  local radioWrites, starts, reports = 0, 0, {}
  local Pipeline = { start = function() starts = starts + 1; return true end }
  _G.getTime = function() return 0 end
  _G.loadScript = function(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == "ui/controls.lua" or relative == "ui/loading_overlay.lua" then return function() return {} end end
    if relative == "tasks/msp/save_pipeline.lua" then return function() return Pipeline end end
    if relative == "tasks/msp/runtime.lua" then return function() return { getState = function() return {} end } end end
    return loadfile("src/rfsuite/" .. relative)
  end
  _G.rfsuite = { palette = {}, session = {}, paths = dofile("src/rfsuite/lib/paths.lua") }
  local radio = { general = {} }
  if marked then radio.loadError = "the file could not be read" end
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/setup/model/page.lua"))())
  page.getHeaderActions()
  local pagePrefs = assert(find(page.onSave, "prefs"), "Setup > Model holds no radio part")
  local ui = assert(find(page.onSave, "ui"), "Setup > Model holds no page state")
  pagePrefs.loaded, pagePrefs.changed = true, { syncname = true }
  ui.loaded, ui.dirty = true, true
  local ctx = { preferences = radio,
    savePreferences = function()
      radioWrites = radioWrites + 1
      if answer then return false, answer, "refused" end
      return true
    end,
    reportSave = function(r) reports[#reports + 1] = r end }
  page.onSave(ctx)
  local last = reports[#reports]
  return radioWrites, starts, pilotReads(last)
end

local function r8()
  local okA, a1, a2, a3 = pcall(audioLeg, false)
  local okB, b1, b2, b3, b4 = pcall(audioLeg, true)
  if not (okA and okB) then
    voids = voids + 1
    nativePrint("VOID R8-AUDIO NOT RUN " .. tostring(okA and b1 or a1))
  elseif not (a1 == 1 and a2 == 1 and a3 == true) then
    voids = voids + 1
    nativePrint(string.format("VOID R8-AUDIO control: read settings did not write both files (model=%s radio=%s answer=%s)",
      tostring(a1), tostring(a2), tostring(a3)))
  else
    local line = string.format("control model=%d radio=%d; marked model=%d radio=%d answer=%s message=%s",
      a1, a2, b1, b2, tostring(b3), tostring(b4))
    if b1 == 0 and b2 == 0 and b3 == false and type(b4) == "string" and string.find(b4, UNREAD_TEXT, 1, true) then
      nativePrint("CASE R8-AUDIO GREEN neither file is written while the radio's settings are not read | " .. line)
    else
      fail("R8-AUDIO the Audio Events save wrote a store while the radio's settings were not read | " .. line)
    end
  end
  local okC, c1, c2 = pcall(setupModelLeg, false)
  local okD, d1, d2, d3 = pcall(setupModelLeg, true)
  if not (okC and okD) then
    voids = voids + 1
    nativePrint("VOID R8-SETUP-MODEL NOT RUN " .. tostring(okC and d1 or c1))
  elseif not (c1 == 1 and c2 == 1) then
    voids = voids + 1
    nativePrint(string.format("VOID R8-SETUP-MODEL control: read settings did not save both parts (radio=%s pipeline=%s)",
      tostring(c1), tostring(c2)))
  else
    local line = string.format("control radio=%d pipeline=%d; marked radio=%d pipeline=%d message=%s", c1, c2, d1, d2, tostring(d3))
    if d1 == 0 and d2 == 0 and type(d3) == "string" and string.find(d3, UNREAD_TEXT, 1, true) then
      nativePrint("CASE R8-SETUP-MODEL GREEN no board write is queued while the radio's settings are not read | " .. line)
    else
      fail("R8-SETUP-MODEL Setup > Model saved a part while the radio's settings were not read | " .. line)
    end
  end
  -- The table carries no mark, and the radio save itself refuses it as not read: the board's part
  -- is not written either. Another refusal of the radio's file leaves the board's part as it was.
  local okE, e1, e2 = pcall(setupModelLeg, false, "io")
  local okF, f1, f2, f3 = pcall(setupModelLeg, false, "unread")
  if not (okE and okF) then
    voids = voids + 1
    nativePrint("VOID R8-SETUP-MODEL-LATE NOT RUN " .. tostring(okE and f1 or e1))
  elseif not (e1 == 1 and e2 == 1) then
    voids = voids + 1
    nativePrint(string.format("VOID R8-SETUP-MODEL-LATE control: a radio save refused with io did not leave the board write (radio=%s pipeline=%s)",
      tostring(e1), tostring(e2)))
  else
    local line = string.format("control io: radio=%d pipeline=%d; unread: radio=%d pipeline=%d message=%s", e1, e2, f1, f2, tostring(f3))
    if f2 == 0 and type(f3) == "string" and string.find(f3, UNREAD_TEXT, 1, true) then
      nativePrint("CASE R8-SETUP-MODEL-LATE GREEN a radio save refused as not read queues no board write | " .. line)
    else
      fail("R8-SETUP-MODEL-LATE Setup > Model queued the board write after the radio save was refused as not read | " .. line)
    end
  end
end

r8()
Stubs.releaseCard()
nativePrint(string.format("RESULT failures=%d void=%d", failures, voids))
os.exit((failures == 0 and voids == 0) and 0 or 1)
