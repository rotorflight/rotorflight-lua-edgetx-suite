-- The Rotorflight model template against the in-flight tuning set-up's own check: a model created
-- from the template has to be one that "Set up radio" finds nothing left to write on.
--
-- The rules are setup.lua's and setup_plan.lua's, both the real files. What this script adds is the
-- reading of the template: its mixer lines, inputs, logical switches and variables are turned into
-- what EdgeTX's Lua answers for them, spelling by spelling as EdgeTX reads a model file
-- (radio/src/storage/yaml/yaml_datastructs_funcs.cpp). A spelling it does not know is an error, never
-- a value left out.
debug.getmetatable("").__index = nil

local TEMPLATE = "src/templates/5.Rotorflight/Rotorflight.yml"
local CORE = "src/rfsuite"

local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

-- --------------------------------------------------------------------------- the model file

--- The file as nested tables: `key: value`, nested blocks, and lists whose items start at a line
-- holding only a dash. Values stay text; an index such as `63:` stays the text "63".
local function parse(text)
  local lines = {}
  for raw in string.gmatch(string.gsub(text, "\r", "") .. "\n", "([^\n]*)\n") do
    if string.find(raw, "%S") then
      assert(not string.find(raw, "%s$"), "EdgeTX keeps a space at the end of a value: " .. raw)
      lines[#lines + 1] = { indent = #string.match(raw, "^ *"), text = string.match(raw, "^%s*(.-)%s*$") }
    end
  end
  local at = 1
  local function block(indent)
    local out = {}
    while at <= #lines and lines[at].indent == indent do
      local line = lines[at].text
      at = at + 1
      local deeper = lines[at] ~= nil and lines[at].indent > indent and lines[at].indent or nil
      if line == "-" then
        assert(deeper, "an empty list item")
        out[#out + 1] = block(deeper)
      else
        local key, value = string.match(line, "^([%w_]+):%s*(.*)$")
        assert(key, "not a line this reader knows: " .. line)
        assert(out[key] == nil, "a key twice in one block: " .. key)
        if value ~= "" then
          out[key] = string.match(value, '^"(.*)"$') or value
        else
          out[key] = deeper and block(deeper) or {}
        end
      end
    end
    assert(at > #lines or lines[at].indent < indent, "an indent that belongs to no block")
    return out
  end
  return block(0)
end

-- --------------------------------------------------------------------------- its spellings as numbers

-- The numbers are stand-ins; what counts is that one name always gives one number, and that a
-- variable, a logical switch and MAX give the ones the globals below answer with.
local LS_BASE, SOURCE_INPUT, SOURCE_GVAR, SOURCE_LS, SOURCE_MIN, SOURCE_MAX = 200, 1, 400, 700, 899, 900
local GVAR_LIMIT = 1024   -- gvars.h: GVAR_MAX, and GVAR_MIN its negative
local SOURCES = { MIN = SOURCE_MIN, MAX = SOURCE_MAX, Rud = 801, Ele = 802, Thr = 803, Ail = 804, P1 = 811, P2 = 812, P3 = 813 }
local TRIM_SWITCHES = { "TrimRudLeft", "TrimRudRight", "TrimEleDown", "TrimEleUp", "TrimThrDown", "TrimThrUp",
  "TrimAilLeft", "TrimAilRight", "TrimT5Down", "TrimT5Up", "TrimT6Down", "TrimT6Up" }
local MULTIPLEX = { ADD = 0, MUL = 1, REPL = 2 }
local FUNCTIONS = { FUNC_NONE = 0, FUNC_APOS = 5 }

local function number(value)
  if value == nil then return 0 end   -- the radio clears the model before it reads the file
  -- EdgeTX reads decimal digits and stops at anything else.
  assert(string.match(value, "^%-?%d+$"), "not a whole decimal number: " .. value)
  return math.tointeger(tonumber(value))
end

local function source(value)
  local input = string.match(value, "^I(%d+)$")
  if input then return SOURCE_INPUT + tonumber(input) end
  -- gv(0) is GV1.
  local gvar = string.match(value, "^gv%((%d+)%)$")
  if gvar then return SOURCE_GVAR + tonumber(gvar) + 1 end
  return assert(SOURCES[value], "a source this reader does not know: " .. value)
end

--- A weight or an offset: a number, or a source, which Lua reads moved up by 1024.
local function numberOrSource(value)
  if value == nil or tonumber(value) then return number(value) end
  return 1024 + source(value)
end

local function switch(value)
  if value == nil or value == "NONE" then return 0 end
  local ls = string.match(value, "^L(%d+)$")
  if ls then return LS_BASE + tonumber(ls) - 1 end
  for i, name in ipairs(TRIM_SWITCHES) do
    if name == value then return 100 + i end
  end
  error("a switch this reader does not know: " .. value)
end

local function flightModes(value)
  if value == nil then return 0 end
  assert(string.match(value, "^[01][01][01][01][01][01][01][01][01]$"), "not a flight mode mask: " .. value)
  local mask = 0
  for i = 1, 9 do
    if string.sub(value, i, i) == "1" then mask = mask + 2 ^ (i - 1) end
  end
  return math.tointeger(mask)
end

local function line(entry)
  local curve = entry.curve or {}
  return {
    name = entry.name or "", source = source(entry.srcRaw), weight = numberOrSource(entry.weight),
    offset = numberOrSource(entry.offset), switch = switch(entry.swtch), curveType = number(curve.type),
    curveValue = numberOrSource(curve.value), flightModes = flightModes(entry.flightModes)
  }
end

--- The lines of every channel, found the way EdgeTX's Lua finds them (api_model.cpp, getFirstMix and
-- getMixesCountFromFirst): the walk stops at the first line of this channel or a higher one, so a line
-- out of channel order hides the channels behind it.
local function byChannel(lines)
  local out = {}
  for ch = 0, 31 do
    out[ch] = {}
    local first = 1
    while lines[first] ~= nil and lines[first].channel < ch do first = first + 1 end
    while lines[first] ~= nil and lines[first].channel == ch do
      out[ch][#out[ch] + 1] = lines[first].line
      first = first + 1
    end
  end
  return out
end

local function modelFrom(text)
  local file = parse(text)
  local m = { ls = {}, gvars = {}, file = file }
  local mixes, inputs = {}, {}
  for _, entry in ipairs(assert(file.mixData, "no mixer lines")) do
    local mix = line(entry)
    mix.multiplex = assert(MULTIPLEX[entry.mltpx or "ADD"], "a multiplex this reader does not know")
    mix.carryTrim, mix.mixWarn = number(entry.carryTrim) ~= 0, number(entry.mixWarn)
    for _, key in ipairs({ "delayPrec", "speedPrec", "delayUp", "delayDown", "speedUp", "speedDown" }) do
      mix[key] = number(entry[key])
    end
    mixes[#mixes + 1] = { channel = number(entry.destCh), line = mix }
  end
  for _, entry in ipairs(assert(file.expoData, "no input lines")) do
    inputs[#inputs + 1] = { channel = number(entry.chn), line = line(entry) }
  end
  m.mixes, m.inputs = byChannel(mixes), byChannel(inputs)

  for k = 0, 63 do m.ls[k] = { func = 0, v1 = 0, v2 = 0, v3 = 0, ["and"] = 0, delay = 0, duration = 0 } end
  for k, entry in pairs(file.logicalSw or {}) do
    local v1, v2 = string.match(entry.def, "^([^,]+),(%-?%d+)$")
    assert(v1, "a logical switch this reader does not know: " .. tostring(entry.def))
    m.ls[number(k)] = {
      func = assert(FUNCTIONS[entry.func], "a function this reader does not know: " .. tostring(entry.func)),
      v1 = source(v1), v2 = number(v2), v3 = 0, ["and"] = switch(entry.andsw),
      delay = number(entry.delay), duration = number(entry.duration)
    }
  end

  -- The two ends of a variable's range are stored as their distance from the widest range.
  for g = 0, 8 do
    local entry = (file.gvars or {})[tostring(g)] or {}
    m.gvars[g] = {
      name = entry.name or "", min = -GVAR_LIMIT + number(entry.min), max = GVAR_LIMIT - number(entry.max),
      prec = number(entry.prec), unit = number(entry.unit), popup = number(entry.popup) ~= 0
    }
  end
  return m
end

-- --------------------------------------------------------------------------- the radio

local current

local function refuse(name)
  return function() error("the check writes nothing, and it called " .. name) end
end

model = {
  getMixesCount = function(ch) return #current.mixes[ch] end,
  getMix = function(ch, l) return current.mixes[ch][l + 1] end,
  getInputsCount = function(i) return #current.inputs[i] end,
  getInput = function(i, l) return current.inputs[i][l + 1] end,
  getLogicalSwitch = function(k) return current.ls[k] end,
  getGlobalVariableDetails = function(g) return current.gvars[g] end,
  getFlightMode = function(fm) return fm < 9 and { switch = 0, trimsModes = { 0, 0, 0, 0, 0, 0 } } or nil end,
  getCustomFunction = function() return { switch = 0, value = 0 } end,
  getTimer = function() return { switch = 0 } end,
  insertMix = refuse("insertMix"), deleteMix = refuse("deleteMix"),
  setLogicalSwitch = refuse("setLogicalSwitch"), setGlobalVariableDetails = refuse("setGlobalVariableDetails")
}
getSwitchIndex = function(name) return name == "L01" and LS_BASE or nil end
getSourceIndex = function(name)
  local gvar = string.match(name, "^GV(%d+)$")
  return gvar and SOURCE_GVAR + tonumber(gvar) or nil
end
getFieldInfo = function(name) return name == "ls1" and { id = SOURCE_LS } or nil end
getSourceName = function(index) return "source " .. tostring(index) end
getSwitchName = function(index) return "switch " .. tostring(index) end
MIXSRC_MAX = SOURCE_MAX
LS_FUNC_APOS = FUNCTIONS.FUNC_APOS

local quietLog = { wanted = function() return false end, emit = function() end }
rfsuite = {
  paths = { core = CORE },
  require = function(path)
    if path == "lib/log.lua" then return quietLog end
    return assert(loadfile(CORE .. "/" .. path))()
  end
}
loadScript = function(path) return loadfile(path) end

local Setup = rfsuite.require("widgets/dashboard/inflight/setup.lua")
local Plan = rfsuite.require("widgets/dashboard/inflight/setup_plan.lua")
Plan.bind(Setup, quietLog)

-- --------------------------------------------------------------------------- the two verdicts

--- What the settings page says about a model with nothing stored on the card yet: the set-up check,
-- and whether "Set up radio" has anything to write.
local function verdict(text)
  current = modelFrom(text)
  local radio = Setup.radio()
  local settings = Setup.loadRadioSettings({})
  local faults = Setup.check({ radio = radio, settings = settings }, settings, nil)
  local plan = Plan.plan(radio, settings, nil)
  local said = type(faults) == "table" and table.concat(faults, ", ") or tostring(faults)
  return said, plan.ok == true and plan.nothing == true, plan
end

local file = assert(io.open(TEMPLATE, "rb"))
local template = file:read("a")
file:close()

local said, nothing, plan = verdict(template)
check(said == "ok", "the set-up check passes on a model from the template, it says: " .. said)
check(nothing, string.format("nothing is left to write, the plan has %d variables, %d deletions, %d lines, %s logical switch",
  #plan.gvars, #plan.deletions, #plan.insertions, plan.ls and "a" or "no"))
-- Both channels rest at centre until the overlay drives them: the variables start at 0 where the file
-- gives no flight mode a value for them, and nothing on the model may set one.
check(current.file.flightModeData == nil and current.file.customFn == nil,
  "the template sets no variable, neither in a flight mode nor by a special function")

-- The same two verdicts on a template with one thing wrong, so that a pass above is a pass of the
-- check and not of a reader that hands it nothing.
local function broken(label, from, to, times, wantedSaid)
  local text, n = string.gsub(template, from, to)
  check(n == times, label .. ": the template holds what is changed here " .. times .. " times, found " .. n)
  if n ~= times then return end
  local saidNow, nothingNow = verdict(text)
  check(saidNow == wantedSaid, label .. ": the check says " .. saidNow .. ", expected " .. wantedSaid)
  check(not nothingNow, label .. ": there is something to write")
end

broken("the value line on the bank's variable", 'weight: "gv%(4%)"', 'weight: "gv(5)"', 1, "value_mix_weight")
broken("the pulse switch without its duration", "duration: 2", "duration: 0", 1, "value_mix_switch")
broken("the value line without a switch", 'swtch: "L64"', 'swtch: "NONE"', 1, "value_mix_switch")
broken("a variable with one decimal", '(name: "BNK".-)prec: 0', "%1prec: 1", 1, "bank_gvar_prec")
-- CH11's line behind CH12's: EdgeTX no longer finds it.
broken("the bank line behind the value line", "destCh: 10(.-)destCh: 11", "destCh: 11%1destCh: 10", 1,
  "bank_mix_missing, value_mix_weight, value_mix_switch")
-- Wide enough to work, so the check passes, but not what the set-up writes.
broken("a variable with the widest range", '(name: "VAL"%s+)min: 924(%s+)max: 924', "%1min: 0%2max: 0", 1, "ok")

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
