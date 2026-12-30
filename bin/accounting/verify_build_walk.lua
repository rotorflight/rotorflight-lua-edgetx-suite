-- The lvgl stub walks every tree it is given, to collect its reactive references. On a radio that walk
-- is C and costs no instruction, so no count may hold it (stubs/edgetx.lua, README.md *The stubs*).
--
-- Counted the way measure.lua counts: a hook on every instruction around the measured call.
--
--   lua5.3 bin/accounting/verify_build_walk.lua
local Stubs = dofile("bin/accounting/stubs/edgetx.lua")
Stubs.install(".")

local failures = 0
local function check(ok, label)
  print((ok and "ok   " or "FAIL ") .. label)
  if not ok then failures = failures + 1 end
end

local tally = 0
local function bill() tally = tally + 1 end
local function count(fn, ...)
  tally = 0
  debug.sethook(bill, "", 1)
  local ok, err = pcall(fn, ...)
  debug.sethook()
  assert(ok, err)
  return tally
end

-- A screen of `lines` lines with eight points each, every line with one reactive function.
local function screen(lines)
  local nodes = {}
  for i = 1, lines do
    local pts = {}
    for k = 1, 8 do pts[k] = { i, k } end
    nodes[i] = { type = "line", pts = pts, color = function() return i end }
  end
  return { { type = "rectangle", children = nodes } }
end

local small, large = screen(1), screen(400)

-- What a pass pays for a tree handed over ready made: the call, and nothing for what is in it.
lvgl.clear()
local few = count(lvgl.build, small)
lvgl.clear()
local many = count(lvgl.build, large)
check(many == few, string.format("400 lines of eight points cost what one line costs (%d, %d)", many, few))
check(few < 60, string.format("the call itself stays small (%d)", few))

-- The walk still does its work: the sweep rows rest on it.
check(#Stubs.lvgl.refs == 400, "every reactive function of the tree is collected (" .. #Stubs.lvgl.refs .. ")")

-- The suite's own work in the same pass is counted, before the call and behind it: the count goes on.
local LOOP = 5000
local function pass(before, behind)
  return function()
    for _ = 1, before do end
    lvgl.build(large)
    for _ = 1, behind do end
  end
end
local plain = count(pass(0, 0))
check(count(pass(LOOP, 0)) - plain == LOOP, "work before the build is counted to the instruction")
check(count(pass(0, LOOP)) - plain == LOOP, "work behind the build is counted to the instruction")

-- A theme that makes its own many tables pays for making them; only the walk is free.
local function making(lines) return function() lvgl.build(screen(lines)) end end
check(count(making(400)) > 100 * count(making(1)) / 2, "a tree built in the pass is paid for by its size")

-- A tree the walk cannot take raises in the call, as it did, and the count goes on behind it.
local caught, message
local function failing(behind)
  return function()
    caught, message = pcall(lvgl.build, nil)
    for _ = 1, behind do end
  end
end
local bare = count(failing(0))
check(count(failing(LOOP)) - bare == LOOP, "work behind a build that raised is counted to the instruction")
check(caught == false and message ~= nil, "the error reaches the caller")

-- The walk runs no Lua of a table's own, which it would hide from the count: a radio goes through it raw.
local asked = 0
local own = setmetatable({ color = function() end }, { __pairs = function(t) asked = asked + 1 return next, t, nil end })
lvgl.clear()
lvgl.build({ own })
check(asked == 0 and #Stubs.lvgl.refs == 1, "a table's own __pairs is not called, and its functions are collected")

-- Outside a count nothing is left behind, and a hook of another kind comes back as it was.
lvgl.build(small)
check(debug.gethook() == nil, "without a count there is no hook behind the build")
local function other() end
debug.sethook(other, "", 1000)
lvgl.build(small)
local hook, mask, every = debug.gethook()
debug.sethook()
check(hook == other and mask == "" and every == 1000, "a hook that was set is set again, with its interval")

Stubs.releaseCard()
print(failures == 0 and "PASS" or "FAILED: " .. failures)
os.exit(failures == 0 and 0 or 1)
