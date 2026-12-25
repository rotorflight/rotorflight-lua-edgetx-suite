-- Six governor settings on their pages: the autorotation timeout on Setup > Governor > General, the fallback drop and four switches
-- of the governor flags on Flight Tuning > Governor. Which rows a mode shows, what each of them changes in the record, and that
-- every other byte and bit goes back as it was read. A profile switch, the armed model, Reload, Discard and the question for
-- unsaved changes hold for the new rows as for the ones beside them. The controls are the ones the pages build, on the real
-- dashboard with a scripted board. Offline, from the repository root:
--   lua5.3 bin/governor/verify_missing_settings.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("six governor settings")

local STATUS, FEATURES, BATTERY = 101, 36, 32
local CONFIG, SET_CONFIG, PROFILE, SET_PROFILE = 142, 143, 148, 149
local GENERAL, TUNING = "setup_governor_general_page", "flight_tuning_governor_page"
local LIMIT, DIRECT, ELECTRIC, NITRO = 1, 2, 3, 4
local ADC, ESC = 1, 2
local TIMEOUT_BYTE, DROP_BYTE, FLAGS_BYTE = 14, 15, 16

local text, helpText = {}, {}
do
  local bundle = assert(loadfile("src/rfsuite/i18n/en.lua"))()
  local pages = bundle.app.pages
  for key, from in pairs({ timeout = { "setup_governor", "autorotation_timeout" }, drop = { "flight_tuning_governor", "fallback_drop" },
    precomp = { "flight_tuning_governor", "fallback_precomp" }, spoolup = { "flight_tuning_governor", "governed_spoolup" },
    voltage = { "flight_tuning_governor", "voltage_comp" }, voltageAdc = { "flight_tuning_governor", "voltage_comp_adc" },
    minimum = { "flight_tuning_governor", "dyn_min_throttle" }, gain = { "flight_tuning_governor", "gain" },
    off = { "setup_governor", "timeout_off" } }) do
    text[key] = pages[from[1]][from[2]]
    check(type(text[key]) == "string", "the text " .. from[1] .. "." .. from[2] .. " exists")
    text[key] = text[key] or "(no text " .. key .. ")"
  end
  local german = assert(loadfile("src/rfsuite/i18n/de.lua"))().app.pages
  for key, from in pairs({ timeout = { "setup_governor", "help_autorotation_timeout" }, drop = { "flight_tuning_governor", "help_fallback_drop" },
    precomp = { "flight_tuning_governor", "help_fallback_precomp" }, spoolup = { "flight_tuning_governor", "help_governed_spoolup" },
    voltage = { "flight_tuning_governor", "help_voltage_comp" }, minimum = { "flight_tuning_governor", "help_dyn_min_throttle" } }) do
    helpText[key] = pages[from[1]][from[2]] or "(no help " .. key .. ")"
    check(pages[from[1]][from[2]] and german[from[1]][from[2]], "the help " .. from[1] .. "." .. from[2] .. " exists in both languages")
  end
  for _, key in ipairs({ "fallback_drop", "behaviour", "fallback_precomp", "governed_spoolup", "voltage_comp", "voltage_comp_adc", "dyn_min_throttle" }) do
    check(german.flight_tuning_governor[key] ~= nil, "the German text " .. key .. " exists")
  end
  check(german.setup_governor.autorotation_timeout and german.setup_governor.timeout_off, "the German texts of the timeout exist")
end
-- The four switches with their bits (firmware pg/governor.h, govFlags_e).
local SWITCHES = { { "precomp", 2 }, { "spoolup", 4 }, { "voltage", 3 }, { "minimum", 6 } }

local function copy(from) return { table.unpack(from) } end
local function said(bytes) return table.concat(bytes, ",") end
local function u16(value) return value & 0xFF, value >> 8 & 0xFF end

local board
local function world(source)
  newWorld(false, function(replies)
    replies[FEATURES] = { 0, 0, 0, 4 } -- the GOVERNOR feature
    replies[BATTERY] = copy(replies[BATTERY])
    replies[BATTERY][4] = source
  end)
  board = { config = copy(FC.replies[CONFIG]), profiles = { [0] = copy(FC.replies[PROFILE]), copy(FC.replies[PROFILE]) }, active = 0,
    writes = {} }
  local sensors = _G.rfsuite.require("lib/sensors.lua")
  local value = sensors.getValue
  sensors.getValue = function(name, ...)
    if name == "pid_profile" then return board.active + 1 end
    return value(name, ...)
  end
  local inner = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = inner(cmd, data)
    if cmd == SET_CONFIG or cmd == SET_PROFILE then
      board.writes[#board.writes + 1] = { cmd = cmd, profile = board.active, bytes = said(data) }
      if cmd == SET_CONFIG then board.config = copy(data) else board.profiles[board.active] = copy(data) end
    elseif cmd == CONFIG then return board.config
    elseif cmd == PROFILE then return board.profiles[board.active]
    elseif cmd == STATUS then
      reply = copy(reply)
      reply[24] = board.active
    end
    return reply
  end
end

local function leave()
  w.full = false
  run(80, function() return not pageOpen() end)
  run(5)
end
local function quiet() run(300, function() return w.queue:isProcessed() end) run(5) end

-- What the page draws now: the control behind each label.
local helped
local function rows()
  local children, found, order = {}, {}, {}
  if not pageOpen() or find(w.page.onSave, "ui").runtime == nil then return found, order end -- left where it should have asked
  w.page.build({ children = children, x = 0, y = 0, w = 460, h = 300, i18n = w.state.i18n, requestRebuild = function() end,
    openHelp = function(help, label) helped = { help, label } end })
  for i, child in ipairs(children) do
    local label = children[i - 1]
    if (child.type == "numberEdit" or child.type == "toggle") and label and label.type == "label" then
      found[label.text] = { control = child, help = children[i + 1] and children[i + 1].type == "button" and children[i + 1] or nil }
      order[#order + 1] = label.text
    end
  end
  return found, order
end
local function set(label, value, name)
  local row = rows()[name]
  check(row ~= nil, label .. ": the row " .. name .. " is there")
  if row then row.control.set(value) end
  return row
end
local function shown(name)
  local row = rows()[name]
  if row then return row.control.get() end
end
-- Armed, with the page still up: the control takes nothing. A few passes on the tool is closed, and a control of the closed page
-- does nothing and raises nothing.
local function refusesArmed(label, name, value)
  local row = rows()[name]
  if not row then return end
  local was = row.control.get()
  Msp().getState().lastArmed = true
  row.control.set(value)
  check(row.control.get() == was and w.page.hasUnsavedChanges() ~= true, label .. ": armed, nothing is changed", row.control.get())
  Msp().getState().lastArmed = false
  w.armed = true
  run(20)
  check(not pageOpen(), label .. ": arming closes the tool (control)")
  local ok, err = pcall(row.control.set, value)
  check(ok and find(w.page.onSave, "ui").dirty ~= true, label .. ": and a control of the closed page does nothing", err)
  w.armed = false
  run(20)
end
local function dirty() return w.page.hasUnsavedChanges() == true end

local function dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  Pipeline().dismiss()
  run(3)
end
-- Save pressed: the writes of the two governor records it has sent.
local function press()
  local before = #board.writes
  save()
  outcome()
  quiet()
  dismiss()
  local sent = {}
  for i = before + 1, #board.writes do sent[#sent + 1] = board.writes[i] end
  return sent
end
local function one(label, sent, cmd, expected)
  check(#sent == 1 and sent[1].cmd == cmd, label .. ": the record is written once", #sent)
  check(sent[1] and sent[1].bytes == expected, label .. ": and nothing but the setting is changed",
    (sent[1] and sent[1].bytes or "nothing") .. " instead of " .. expected)
end
local function open(id, mode, profile)
  board.config[1] = mode
  if profile then board.profiles[0] = copy(profile) end
  reopenPage(id, true)
  quiet()
end
local function withFlags(flags)
  local profile = copy(FC.replies[PROFILE])
  profile[FLAGS_BYTE], profile[FLAGS_BYTE + 1] = u16(flags)
  return profile
end

-- ---------------------------------------------------------------------------------------------
-- Setup > Governor > General
-- ---------------------------------------------------------------------------------------------
world(ADC)
do
  board.config[TIMEOUT_BYTE], board.config[TIMEOUT_BYTE + 1] = 15, 0
  open(GENERAL, ELECTRIC)
  local label = "General"
  local found, order = rows()
  check(order[#order] == text.timeout and order[#order - 1] == "Throttle hold timeout", label .. ": the timeout is the last row, behind the throttle hold timeout", order[#order])
  local row = found[text.timeout]
  if row then
    local control = row.control
    check(control.min == 0 and control.max == 250, label .. ": 0 to 250", control.min .. " to " .. control.max)
    check(control.get() == 15, label .. ": shows what was read", control.get())
    check(control.display(0) == text.off and control.display(1) == "1s" and control.display(15) == "15s" and control.display(250) == "250s",
      label .. ": whole seconds, and a word for 0", control.display(0) .. " " .. control.display(1) .. " " .. control.display(250))
    check(row.help ~= nil, label .. ": the row has its ?")
    if row.help then
      helped = nil
      row.help.press()
      check(helped and helped[2] == text.timeout and helped[1] == helpText.timeout, label .. ": which opens its text")
    end
  end

  local from = w.cycle
  local expected = copy(board.config)
  set(label, 0, text.timeout)
  check(dirty(), label .. ": a change counts as not saved")
  expected[TIMEOUT_BYTE] = 0
  one(label .. ", switched off", press(), SET_CONFIG, said(expected))
  check(got("A", from, { [REBOOT] = true }) ~= "", label .. ": the flight controller is restarted")
  leave()

  world(ADC)
  board.config[TIMEOUT_BYTE], board.config[TIMEOUT_BYTE + 1] = 15, 0
  open(GENERAL, ELECTRIC)
  from, expected = w.cycle, said(board.config)
  find(w.page.onSave, "ui").dirty = true
  one(label .. ", unchanged", press(), SET_CONFIG, expected)
  check(got("A", from, { [REBOOT] = true }) == "", label .. ", unchanged: no restart")

  set(label, 40, text.timeout)
  hidden("onReload")(true)
  run(3)
  if w.confirm then w.confirm.confirm() w.confirm = nil end
  quiet()
  check(shown(text.timeout) == 15 and not dirty(), label .. ": Reload brings back what is stored", shown(text.timeout))

  set(label, 41, text.timeout)
  hidden("onBack")("key")
  run(3)
  check(w.state.leavePromptVisible == true, label .. ": leaving asks first")
  hidden("onBack")("key") -- back on the question: stay
  run(3)
  check(shown(text.timeout) == 41 and dirty(), label .. ": and staying keeps the change", shown(text.timeout))

  hidden("onReload")(true)
  run(3)
  if w.confirm then w.confirm.confirm() w.confirm = nil end
  quiet()
  refusesArmed(label, text.timeout, 77)
  leave()
end

for mode = 0, NITRO do
  open(GENERAL, mode)
  check(rows()[text.timeout] ~= nil, "General, mode " .. mode .. ": the timeout is there in every mode")
  leave()
end

-- ---------------------------------------------------------------------------------------------
-- Flight Tuning > Governor: which rows, and what each of them writes
-- ---------------------------------------------------------------------------------------------
world(ADC)
local OF_MODE = {
  [LIMIT] = {}, [DIRECT] = {},
  [ELECTRIC] = { drop = true, precomp = true, spoolup = true, voltage = true, minimum = true },
  [NITRO] = { drop = true, precomp = true, spoolup = true },
}
for mode = LIMIT, NITRO do
  open(TUNING, mode, withFlags(0))
  local found, order = rows()
  for _, key in ipairs({ "drop", "precomp", "spoolup", "voltage", "minimum" }) do
    check((found[text[key]] ~= nil) == (OF_MODE[mode][key] == true), "mode " .. mode .. ": the row " .. key, found[text[key]] ~= nil)
  end
  check(found[text.voltageAdc] == nil, "mode " .. mode .. ": no word about ADC, which is the source")
  if mode == ELECTRIC then
    check(order[3] == "Max throttle (%)" and order[4] == text.drop and order[5] == text.gain, "the drop stands behind the throttle limits", order[4])
    local sheet = w.page.onHelp({ i18n = w.state.i18n }).message
    check(string.find(sheet, helpText.drop, 1, true) ~= nil, "the drop has its line in the page's help")
    for _, switch in ipairs(SWITCHES) do
      local row = found[text[switch[1]]]
      check(row and row.help, switch[1] .. ": has its ?")
      if row and row.help then
        helped = nil
        row.help.press()
        check(helped and helped[2] == text[switch[1]] and helped[1] == helpText[switch[1]], switch[1] .. ": which opens its text")
      end
    end
  end
  leave()
end

for _, mode in ipairs({ ELECTRIC, NITRO }) do
  local label = "mode " .. mode .. ", drop"
  open(TUNING, mode, withFlags(0xA5C3))
  local row = rows()[text.drop]
  check(row and row.control.min == 0 and row.control.max == 50, label .. ": 0 to 50")
  check(shown(text.drop) == 10, label .. ": shows what was read", shown(text.drop))
  set(label, 33, text.drop)
  check(dirty(), label .. ": a change counts as not saved")
  local expected = withFlags(0xA5C3)
  expected[DROP_BYTE] = 33
  one(label, press(), SET_PROFILE, said(expected))
  check(shown(text.drop) == 33 and not dirty(), label .. ": read back", shown(text.drop))
  leave()
end

-- Each switch alone, with every other bit set and with none, and the bit pattern of a record read with nothing in common.
for _, mode in ipairs({ ELECTRIC, NITRO }) do
  for _, switch in ipairs(SWITCHES) do
    if OF_MODE[mode][switch[1]] then
      for _, flags in ipairs({ 0xFFFF, 0x0000, 0xA5A5 }) do
        local label = string.format("mode %d, %s in %04X", mode, switch[1], flags)
        local name, bit = text[switch[1]], 1 << switch[2]
        open(TUNING, mode, withFlags(flags))
        local on = flags & bit ~= 0
        check(shown(name) == on, label .. ": shows what was read", shown(name))
        set(label, on and 0 or 1, name) -- as the radio gives it, a number
        check(shown(name) == not on and dirty(), label .. ": switched, and not saved yet", shown(name))
        one(label, press(), SET_PROFILE, said(withFlags(flags ~ bit)))
        check(shown(name) == not on and not dirty(), label .. ": read back", shown(name))
        leave()
      end
    end
  end
end

-- Another setting saved: what the page does not show goes back as it was read, and so does a value beyond its range.
for mode = LIMIT, NITRO do
  local label = "mode " .. mode .. ", another setting saved"
  local record = withFlags(0xFFFF)
  record[DROP_BYTE] = 80
  open(TUNING, mode, record)
  if mode >= ELECTRIC then check(shown(text.drop) == 50, label .. ": a drop of 80 is shown at the end of the range", shown(text.drop)) end
  set(label, 90, "Max throttle (%)")
  local expected = copy(record)
  expected[13] = 90
  one(label, press(), SET_PROFILE, said(expected))
  leave()
end

-- ---------------------------------------------------------------------------------------------
-- The pilot changes his mind, the profile or the model's state
-- ---------------------------------------------------------------------------------------------
for _, case in ipairs({ { "drop", 10, 21 }, { "precomp", false, true }, { "spoolup", false, true }, { "voltage", false, true },
  { "minimum", false, true } }) do
  local name, was, now = text[case[1]], case[2], case[3]
  local label = case[1]
  open(TUNING, ELECTRIC, withFlags(0))
  board.profiles[1] = withFlags(0x5C)
  board.profiles[1][DROP_BYTE] = 44

  set(label, now, name)
  hidden("onReload")(true)
  run(3)
  if w.confirm then w.confirm.confirm() w.confirm = nil end
  quiet()
  check(shown(name) == was and not dirty(), label .. ": Reload brings back what is stored", shown(name))

  local held = set(label, now, name) -- the control as it was drawn before the switch
  local count = #board.writes
  board.active = 1
  run(60)
  check(shown(name) == now and dirty(), label .. ": a profile switch keeps the change on the page", shown(name))
  for _, row in ipairs({ held, rows()[name] }) do row.control.set(was) end
  check(shown(name) == now, label .. ": but it cannot be changed under the other profile", shown(name))
  local ready, why = w.page.canSave()
  check(ready == false and why == "profile_changed", label .. ": nor saved into it", why)
  press()
  check(#board.writes == count, label .. ": nothing is written", #board.writes - count)
  board.active = 0
  run(60)
  local sent = press()
  check(#sent == 1 and sent[1].profile == 0, label .. ": back on its own profile it is saved there", sent[1] and sent[1].profile)

  board.active = 1
  run(60)
  quiet()
  check(shown(name) == (case[1] == "drop" and 44 or true), label .. ": with nothing changed the page shows the other profile", shown(name))
  board.active = 0
  run(60)
  quiet()

  local before = shown(name)
  refusesArmed(label, name, was)
  if not pageOpen() then reopenPage(TUNING, true) end
  quiet()
  check(shown(name) == before, label .. ": and it stands as before", shown(name))

  set(label, was, name)
  hidden("onBack")("key")
  run(3)
  check(w.state.leavePromptVisible == true, label .. ": leaving asks first")
  local discard = hidden("leavePromptDiscard")
  count = #board.writes
  if discard and w.state.leavePromptVisible then discard() end
  -- Opened as the page the tool starts on, so leaving it closes the tool.
  check(run(80, function() return not pageOpen() end) and #board.writes == count, label .. ": Discard leaves and writes nothing",
    tostring(pageOpen()) .. ", " .. #board.writes - count .. " writes")
  leave()
  reopenPage(TUNING, true)
  quiet()
  check(shown(name) == now, label .. ": and what is stored is shown again", shown(name))
  leave()
end

-- ---------------------------------------------------------------------------------------------
-- The voltage source, and a record that ends before the two fields
-- ---------------------------------------------------------------------------------------------
for _, source in ipairs({ 0, ESC, 3, 4 }) do
  local label = "voltage source " .. source
  world(source)
  open(TUNING, ELECTRIC, withFlags(0))
  local found = rows()
  check(found[text.voltage] == nil and found[text.voltageAdc] ~= nil, label .. ": the row says that it needs ADC")
  set(label, true, text.voltageAdc)
  one(label, press(), SET_PROFILE, said(withFlags(1 << 3)))
  _G.rfsuite.session.battery_config = nil
  check(rows()[text.voltage] ~= nil, label .. ": with the source unknown it says nothing about it")
  leave()
end

world(ADC)
do
  local label = "a record of 14 bytes"
  local short = { table.unpack(FC.replies[PROFILE], 1, 14) }
  local Api = assert(loadfile("src/rfsuite/tasks/msp/api/governor_profile.lua"))()
  check(said(Api.buildWritePayload(Api.parse(short))) == said(short), label .. ": goes back as it was read")
  board.config[1] = ELECTRIC
  board.profiles[0] = short
  reopenPage(TUNING, true, true)
  run(900, function() return find(w.page.onSave, "ui").runtime.readFailed end)
  local view = w.page.getViewState(function() end, w.state.i18n)
  check(view == "failed" and w.page.canSave() ~= true, label .. ": is refused by the reader, the page has nothing to save", view)
  press()
  check(#board.writes == 0, label .. ": and nothing is written", #board.writes)
  leave()

  -- The page itself, behind a reader that lets such a record through.
  local load = _G.loadScript
  _G.loadScript = function(path, ...)
    local chunk = load(path, ...)
    if not string.find(path, "governor_profile.lua", 1, true) then return chunk end
    return function(...)
      local api = chunk(...)
      api.minimum = 14
      return api
    end
  end
  open(TUNING, ELECTRIC, short)
  local found = rows()
  check(found[text.gain] ~= nil, label .. ", let through: the other rows are there (control)")
  for _, key in ipairs({ "drop", "precomp", "spoolup", "voltage", "voltageAdc", "minimum" }) do
    check(found[text[key]] == nil, label .. ", let through: no row " .. key)
  end
  set(label, 77, text.gain)
  local expected = copy(short)
  expected[3] = 77
  one(label .. ", let through", press(), SET_PROFILE, said(expected))
  leave()
  _G.loadScript = load
end

finish()
