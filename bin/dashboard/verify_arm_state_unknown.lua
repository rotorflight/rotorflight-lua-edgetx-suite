-- What the shipped themes say of the arm state: nothing may call a model disarmed, safe or ready to arm before that was read
-- from the flight controller. Offline, through the real dashboard on a stubbed radio, in the zone and in full screen:
--
--   lua5.3 bin/dashboard/verify_arm_state_unknown.lua [--verbose]
--
--   never    no sensor carries the arm state: a dash, on the ground and with the rotor turning, in every shipped theme;
--   other    another flight controller: the reasons against arming of the one before are gone;
--   reasons  the arm state is read and the reasons against arming are not: disarmed, and not ready;
--   there    both are read: each theme says what it said before (WORDS), and a reason against arming is shown;
--   late     the first reading says armed: no theme says disarmed before it, and it says armed as soon as it is read;
--   refused  a reading is refused while the model counts as armed: it stays armed;
--   governor no sensor carries the governor's state: an armed model's is not called off, and it is as soon as 0 is read;
--   box      the text and the colour of the governor box follow the first reading, also where every value stays the same.
--
-- Exit status: 0 green, 1 failed expectations.
local verbose = arg and arg[1] == "--verbose"
local SRC = "src/rfsuite/"

local failures, checks = 0, 0
local function expect(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1 end
  if ok and not verbose then return end
  print((ok and "ok   " or "FAIL ") .. label .. ((not ok and detail ~= nil) and (": " .. tostring(detail)) or ""))
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local function list(folder, pattern)
  local names, pipe = {}, assert(io.popen("ls -1 " .. folder))
  for name in pipe:lines() do if string.find(name, pattern) then names[#names + 1] = name end end
  pipe:close()
  table.sort(names)
  return names
end
local API_DIR = SRC .. "tasks/msp/api"
local apiFiles = list(API_DIR, "%.lua$")
local themes = list(SRC .. "widgets/dashboard/themes", ".")

-- The dashboard's files as the packager leaves them, their texts filled in.
local English = assert(loadfile(SRC .. "i18n/en.lua"))()
local function packaged(path)
  local file = io.open(SRC .. string.match(path, "core/(.+)$"), "rb")
  if file == nil then return nil end
  local text = string.gsub(file:read("a"), "@i18n%(([%w_%.]+)%)(:?[%w%(%)]*)@", function(key, upper)
    local node = English
    for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
    if type(node) ~= "string" then return nil end
    return upper == ":upper()" and string.upper(node) or node
  end)
  file:close()
  return load(text, "@" .. path)
end

local event = nil
local function run(w, n)
  for _ = 1, n do
    Stubs.tick()
    w.refresh(w, event, nil)
  end
end

-- `sensors`: the arm state's own, nil for one that no row carries.
local function dashboard(theme, arm, reasons)
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, apiFiles)
  Stubs.clearCard()
  local real = _G.loadScript
  _G.loadScript = function(path, ...)
    if string.find(path, "core/widgets/dashboard/", 1, true) then
      local chunk = packaged(path)
      if chunk then return chunk end
    end
    return real(path, ...)
  end
  for k, v in pairs({ ["Vbat"] = 24.6, ["Curr"] = 0, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6, ["Hspd"] = 0, ["RQly"] = 96,
    ["1RSS"] = -42, ["RFMD"] = 6, ["Thr%"] = 0, ["Gov"] = 0, ["EscT"] = 40, ["Tmcu"] = 44, ["Vbec"] = 8.1 }) do
    Stubs.sensors[k] = v
  end
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"], Stubs.sensors["STAT"] = arm, reasons, nil
  _G.getRSSI = function() return 100 end
  local w = _G.rfsuite.require("widgets/dashboard/runtime.lua").new({ x = 0, y = 0, w = 800, h = 480 }, {})
  w.preferences = { general = {}, dashboard = { theme_preflight = "system/" .. theme, standby_intro_seen = true } }
  event = nil
  for _ = 1, 500 do run(w, 1); if w.connectionReady and w.built and w.themePath == "system/" .. theme then break end end
  expect(w.connectionReady == true and w.built == true and w.themePath == "system/" .. theme, "control: " .. theme .. " is on the dashboard")
  return w
end

-- Every text on screen.
local function texts()
  local out, seen = {}, {}
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      if type(node) == "table" and not seen[node] then
        seen[node] = true
        local text = node.text
        if type(text) == "function" then text = text() end
        if type(text) == "string" then out[#out + 1] = text end
        if type(node.children) == "table" then walk(node.children) end
        if node.type == nil then walk(node) end
      end
    end
  end
  walk(Stubs.lvgl.trees)
  return out
end
-- The words on screen that speak of the arm state, in the order they stand there.
local function words()
  local out = {}
  for _, text in ipairs(texts()) do
    local low = string.lower(text)
    if string.find(low, "disarm", 1, true) or low == "safe" or string.find(low, "ready", 1, true) or low == "armed" then out[#out + 1] = text end
  end
  return table.concat(out, ", ")
end

local function dashes()
  local n = 0
  for _, text in ipairs(texts()) do if text == "-" or text == "--" then n = n + 1 end end
  return n
end

-- What each theme says of a model that was read as disarmed, with nothing in the way of arming.
local WORDS = { deck = "Disarmed, Safe", grid = "Disarmed", urban = "Safe, Ready, Disarmed", default = "", ["@srb-rc"] = "" }

for _, theme in ipairs(themes) do
  for _, full in ipairs({ false, true }) do
    local where = theme .. (full and ", full screen" or ", zone")
    local w = dashboard(theme, nil, nil)
    event = full and 0 or nil
    run(w, 30)
    expect(w.state.armedTaken ~= true, "control: " .. where .. ": the arm state is not known")
    expect(words() == "", where .. ": says nothing of an arm state that was never read", words())
    Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Hspd"], Stubs.sensors["Curr"] = 4, 60, 1900, 40
    run(w, 40)
    expect(words() == "", where .. ": nor with the rotor turning", words())
    local unknown = dashes()

    w = dashboard(theme, 0, nil)
    event = full and 0 or nil
    run(w, 30)
    local want = WORDS[theme] or "DISARMED"
    expect(words() == (string.gsub(want, "Ready, ", "")), where .. ": disarmed, and not ready while the reasons were not read", words())
    Stubs.sensors["ARMD"] = 0
    run(w, 60)
    expect(w.state.armDisableSeen == true and words() == want, where .. ": with both read it says what it said before", words())
    expect(want == "" or unknown > dashes(), where .. ": and where nothing was read stood a dash", unknown .. ", " .. dashes())
    Stubs.sensors["ARMD"] = 128
    run(w, 30)
    local reason = string.find(table.concat(texts(), "|"), "Throttle", 1, true) ~= nil
    expect(want == "" or reason, where .. ": and shows a reason against arming")
  end
end

-- The first reading comes late, and says armed.
for _, theme in ipairs({ "rfstatus", "deck", "grid", "urban", "@kse4" }) do
  local w = dashboard(theme, nil, nil)
  run(w, 20)
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = 1, 0
  local said, passes = nil, 0
  while w.state.armed ~= true and passes < 200 do run(w, 1); passes = passes + 1; if words() ~= "" and w.state.armed ~= true then said = words() end end
  expect(w.state.armed == true and said == nil, theme .. ": the first reading says armed, and nothing said disarmed before it", said or w.state.armed)
  run(w, 30)
  expect(not string.find(string.lower(words()), "disarm", 1, true) and not string.find(words(), "Safe", 1, true), theme .. ": nor behind it", words())
  if WORDS[theme] then expect(string.find(words() .. table.concat(texts(), "|"), "Armed", 1, true) ~= nil, theme .. ": and it says armed", words()) end
end

-- An armed model whose governor state no sensor carries, and then one that says 0.
for _, theme in ipairs({ "rfstatus", "deck", "grid", "urban", "@kse4" }) do
  local w = dashboard(theme, 1, 0)
  Stubs.sensors["Gov"], w.state.governorSeen, w.state.governor = nil, false, 0
  _G.rfsuite.require("lib/sensors.lua").reset()
  run(w, 40)
  local off = English.widgets.governor.OFF
  local function saysOff()
    for _, text in ipairs(texts()) do if string.lower(text) == string.lower(off) or string.lower(text) == "throttle off" then return text end end
    return nil
  end
  expect(w.state.armed == true and saysOff() == nil, theme .. ": a governor state that was never read is not off", saysOff() or tostring(w.state.armed))
  Stubs.sensors["Gov"] = 0
  run(w, 330)
  expect(w.state.governorSeen == true and (saysOff() ~= nil or theme == "grid"), theme .. ": and off as soon as it is read", table.concat(texts(), "|"))
end

-- The governor's state counts as read only once its value stands: a call may be stopped in between, and the value before it can
-- be another model's.
do
  local w, noted = dashboard("grid", 1, 0), nil
  expect(getmetatable(w.state) == nil, "control: the state is a plain table")
  w.state.governor, w.state.governorSeen = 0, nil
  setmetatable(w.state, { __newindex = function(t, k, v)
    if k == "governorSeen" and v == true and noted == nil then noted = t.governor end
    rawset(t, k, v)
  end })
  Stubs.sensors["Gov"] = 4
  run(w, 330)
  setmetatable(w.state, nil)
  expect(noted == 4, "the governor's state counts as read behind its value, not before", noted)
end

-- Another flight controller: what stood in the way of arming the one before is not said of it.
do
  local w = dashboard("grid", 0, 128)
  run(w, 60)
  expect(w.state.armDisableFlags == 128, "control: a reason against arming was read", w.state.armDisableFlags)
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = nil, nil
  _G.getRSSI = function() return 0 end
  run(w, 60)
  local reply = FC.dynamicReply
  FC.dynamicReply = function(cmd)
    local answer = reply and reply(cmd) or FC.replies[cmd]
    if cmd ~= 160 or answer == nil then return answer end
    local other = {}
    for i = 1, #answer do other[i] = answer[i] end
    other[1] = (other[1] + 1) & 0xFF
    return other
  end
  _G.getRSSI = function() return 100 end
  for _ = 1, 500 do run(w, 1); if w.connectionReady and w.state.fblConnected then break end end
  run(w, 60)
  expect(w.state.fblConnected == true and w.state.armDisableSeen == false and w.state.armDisableFlags == 0, "another flight controller: no reason of the one before",
    tostring(w.state.fblConnected) .. " " .. tostring(w.state.armDisableSeen) .. " " .. w.state.armDisableFlags)
  FC.dynamicReply = reply
end

-- Straight at the two places that say it: a reading refused in flight, and a first reading that changes no value.
do
  local w = dashboard("deck", 1, 0)
  run(w, 30)
  local UD = assert(packaged("core/widgets/dashboard/themes/deck/common.lua"))()
  local state = { rfConnected = true, armed = true, armedTaken = false, armDisableSeen = true, throttlePercent = 50, themeConfig = {} }
  expect(UD.armedText(state)() == "Armed" and UD.throttleText(state)() == "50%", "a refused reading: the model stays armed", UD.armedText(state)())
  expect(UD.armKnown(state) == true, "and the status pages say so as well")
  state.armed = false
  expect(UD.armKnown(state) == false and UD.readyKnown(state) == false, "a refused reading of a model that is not known to be armed says nothing")
  local Utils, Box = _G.rfsuite.require("widgets/dashboard/objects/common.lua"), _G.rfsuite.require("widgets/dashboard/objects/text/governor.lua")
  state = { armed = false, armFlags = 0, armDisableFlags = 0, governor = 0, armedTaken = false, armDisableSeen = false }
  local nodes = {}
  Box.render(nodes, { x = 0, y = 0, w = 200, h = 80 }, { type = "text", subtype = "governor", textcolor = BLUE, warningcolor = RED }, state, nil, Utils)
  local label = nodes[#nodes]
  local function shows() return label.text(), type(label.color) == "function" and label.color() or label.color end
  local text, color = shows()
  expect(text == "--" and color ~= RED, "the governor box before the first reading: a dash, and no warning colour", text)
  state.armedTaken, state.armDisableSeen = true, true
  text, color = shows()
  expect(string.upper(text) == "DISARMED" and color == RED, "the governor box behind it: disarmed", text)
  state.armedTaken, state.armed, state.armFlags, state.governor, state.governorSeen = true, true, 1, 0, false
  expect(shows() == "UNKNOWN", "the governor box, armed, no governor state read", (shows()))
  state.governor = 4
  text, color = shows()
  expect(text == "UNKNOWN", "nor from a value left over", text)
  local seen = color
  state.governor, state.governorSeen = 4, true
  text, color = shows()
  expect(text == "ACTIVE" and color ~= seen, "the governor box takes the colour with the first reading", text)
  state.governor = 0
  expect(shows() == "OFF", "the governor box behind the first one, which is 0", (shows()))
  state.armedTaken, state.governor = false, 4
  expect(shows() == "ACTIVE", "the governor box, a refused reading in flight: the governor's state stays", (shows()))
end

print(string.format("%d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
