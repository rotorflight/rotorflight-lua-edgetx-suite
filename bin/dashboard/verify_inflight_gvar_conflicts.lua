-- The in-flight tuning page warns of a variable another line drives, not of its own line. Offline:
--
--   lua5.3 bin/dashboard/verify_inflight_gvar_conflicts.lua
--
-- *Set up the model* writes one mixer line for each of the two variables, on the channel configured
-- for it. The warning under the fields named exactly those lines, on a model the page's own check
-- calls right. The real walk and the real judgement run here (widgets/dashboard/inflight/setup.lua)
-- over models made of mixer and input lines, in one go as in the standalone tool and in slices as in
-- the tool opened from the dashboard.
--
-- What is checked:
--   own       a model that was set up: nothing is named;
--   other     a line on another channel or an input is named, before the own line and after it;
--   second    a second line on one of the two channels is named;
--   crossed   the value variable on the enable channel is named: that is not the line it belongs on;
--   foreign   a line on the right channel that is not of the form the set-up writes is named: another
--             source, a negated weight, an offset, replacing instead of adding, a curve, a delay;
--   offset    a variable used as an offset counts like one used as a weight;
--   negated   so does a negated reference;
--   changed   the findings kept from one walk answer for another pair of variables and channels;
--   free      which variables are free is answered as before.
-- Exit status: 0 green, 1 failed expectations.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
Stubs.install(ROOT)
Stubs.reset()
local Setup = assert(_G.rfsuite.require("widgets/dashboard/inflight/setup.lua"))

local failures, checks = 0, 0
local function check(got, want, label)
  checks = checks + 1
  if got ~= want then
    failures = failures + 1
    print(string.format("FAIL %s: %s, expected %s", label, tostring(got), tostring(want)))
  end
end

-- A variable as a line spells it: a weight at or above the reference base is a source.
local function GV(n) return Setup.MIX_WEIGHT_GVAR_BASE + 200 + n end

local MAX, STICK = 90, 7
local function line(n, field, value)
  local mix = { source = MAX, weight = GV(n), offset = 0, multiplex = 0, switch = 0, curveType = 0, flightModes = 0,
    delayUp = 0, delayDown = 0, speedUp = 0, speedDown = 0 }
  if field then mix[field] = value end
  return mix
end

-- A radio whose model has `mixes` and `inputs`, each a list of lines per channel or input number.
local function radioWith(mixes, inputs)
  return {
    mixsrcMax = function() return MAX end,
    sourceIndex = function(name) return 200 + tonumber(string.sub(name, 3)) end,
    mixesCount = function(channel) if channel <= 32 then return #(mixes[channel] or {}) end end,
    mix = function(channel, line0) return mixes[channel][line0 + 1] end,
    inputsCount = function(input) if input < 32 then return #(inputs[input + 1] or {}) end end,
    input = function(input, line0) return inputs[input + 1][line0 + 1] end,
  }
end

local SETTINGS = { value_gvar = 5, bank_gvar = 6, value_ch = 12, bank_ch = 11 }

local function text(conflicts)
  if conflicts == nil then return "nil" end
  local parts = {}
  for _, c in ipairs(conflicts) do parts[#parts + 1] = "GV" .. c.index .. " " .. c.where end
  return table.concat(parts, ", ")
end

local function expect(label, mixes, inputs, want, settings)
  local radio = radioWith(mixes, inputs or {})
  check(text(Setup.gvarConflicts(radio, settings or SETTINGS)), want, label .. " (one go)")
  local walk = Setup.newGvarWalk(radio)
  while not Setup.gvarWalkStep(walk, 5) do end
  check(text(Setup.conflictsFromUsed(walk.used, settings or SETTINGS)), want, label .. " (in slices)")
  return walk.used
end

local function setUp(more)
  local mixes = { [1] = { { source = STICK, weight = 100 } }, [11] = { line(6) }, [12] = { line(5) } }
  for channel, lines in pairs(more or {}) do mixes[channel] = lines end
  return mixes
end

expect("own: a model that was set up", setUp(), nil, "")
expect("own: nothing on the model", {}, nil, "")
expect("other: a channel before the own line", setUp({ [3] = { { weight = GV(5) } } }), nil, "GV5 CH3")
expect("other: a channel after the own line", setUp({ [20] = { { weight = 50 }, { weight = GV(6) } } }), nil, "GV6 CH20")
expect("other: an input", setUp(), { [2] = { { weight = GV(5) } } }, "GV5 IN2")
expect("other: both variables", setUp({ [3] = { { weight = GV(5) } }, [4] = { { weight = GV(6) } } }), nil, "GV5 CH3, GV6 CH4")
expect("second: a second line on the value channel", setUp({ [12] = { line(5), line(5) } }), nil, "GV5 CH12")
expect("foreign: a stick scaled by the variable", setUp({ [12] = { { source = STICK, weight = GV(5) } } }), nil, "GV5 CH12")
expect("foreign: a negated weight", setUp({ [12] = { { source = MAX, weight = -GV(5) } } }), nil, "GV5 CH12")
expect("foreign: an offset as well", setUp({ [12] = { { source = MAX, weight = GV(5), offset = 10 } } }), nil, "GV5 CH12")
expect("crossed: the value variable on the enable channel", { [11] = { line(5) } }, nil, "GV5 CH11")
for field, value in pairs({ multiplex = 2, curveType = 1, curveValue = -50, flightModes = 4, delayUp = 5 }) do
  expect("foreign: " .. field, setUp({ [12] = { line(5, field, value) } }), nil, "GV5 CH12")
end
expect("offset: on another channel", setUp({ [7] = { { weight = 100, offset = GV(6) } } }), nil, "GV6 CH7")
expect("offset: weight and offset of one line", setUp({ [12] = { { source = MAX, weight = GV(5), offset = GV(5) } } }), nil, "GV5 CH12")
expect("negated: on another channel", setUp({ [7] = { { weight = -GV(6) } } }), nil, "GV6 CH7")

local used = expect("changed: before", setUp({ [3] = { { weight = GV(1) } } }), nil, "")
check(text(Setup.conflictsFromUsed(used, { value_gvar = 1, bank_gvar = 6, value_ch = 12, bank_ch = 11 })), "GV1 CH3", "changed: another variable")
check(text(Setup.conflictsFromUsed(used, { value_gvar = 5, bank_gvar = 6, value_ch = 13, bank_ch = 11 })), "GV5 CH12", "changed: another channel")

local free = Setup.freeGvars(radioWith(setUp(), {}))
check(table.concat(free, " "), "1 2 3 4 7 8 9", "free: every variable no line refers to")
check(text(Setup.gvarConflicts({}, SETTINGS)), "nil", "no mixer readers: no answer")

-- That the page asks again for a changed channel is only looked up in its source, not driven here.
local page = assert(io.open(ROOT .. "/src/rfsuite/app/pages/settings/dashboard/inflight/page.lua", "r")):read("a")
check(string.find(page, 'elseif key == "value_ch" or key == "bank_ch" then', 1, true) ~= nil, true, "changed: the page asks again")

print(string.format("%d checks, %d failed", checks, failures))
Stubs.releaseCard()
os.exit(failures == 0 and 0 or 1)
