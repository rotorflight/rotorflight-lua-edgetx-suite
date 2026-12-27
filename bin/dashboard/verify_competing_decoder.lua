-- The waiting screen's line about the background decoder of the earlier Lua scripts. Offline:
--
--   lua5.3 bin/dashboard/verify_competing_decoder.lua
--   lua5.3 bin/dashboard/verify_competing_decoder.lua --source-root <other-checkout>
--
-- The dashboard's real runtime in the accounting world (bin/accounting/stubs), passes 0.1 s apart.
-- What is checked:
--   shown     an entry of the model that runs `rf2bg` puts the line into the information strip, in the
--             warning color, wherever the entry sits, and the connection reason stays below it;
--   goes      it goes when the entry is removed, unticked, or left without a switch, on the standing
--             screen and over a trip to the radio's own menus;
--   silent    `rfsbg` or any other script puts nothing there, nor does a zone with one line of text;
--   reads     the slots are read a few at a time with a pause between two looks, on no pass that
--             builds, and not at all with a flight controller there, armed, after a flight or with the
--             tool open;
--   changes   the line follows a change of zone, language and link, stands beside the first-start tile and
--             with a second dashboard, and waits while the suite compiles;
--   stops     each of the first three calls, the load of the module among them, cut off after any number
--             of instructions still ends in the right answer, on the waiting screen and in the connect task;
--   fits      the line is whole in both languages on the zones of the supported screens;
--   task      the connect task that adds the suite's own decoder judges a slot the same way.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end
local root = ROOT
if #arg == 2 and arg[1] == "--source-root" then
  root = arg[2]
elseif #arg > 0 then
  io.stderr:write("usage: lua5.3 bin/dashboard/verify_competing_decoder.lua [--source-root <checkout>]\n")
  os.exit(2)
end

local Stubs = assert(loadfile(root .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(root .. "/bin/accounting/stubs/fc.lua"))()

local LINE = "Remove rf2bg from Special Functions"
local LINE_DE = "rf2bg aus Spezialfunktionen entfernen"
local REASON = "Flight controller not detected"
local WAITING = "Waiting for MSP link"
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 4,
}

local failures, checks = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

local linkUp = false
local reads = 0

-- Who reads the slot: only the waiting screen's look is counted, not the connect task's own walk.
local function readByLook()
  for level = 3, 12 do
    local info = debug.getinfo(level, "S")
    if info == nil then return false end
    if string.find(info.source, "competing_decoder.lua", 1, true) and
        not string.find(info.source, "verify_", 1, true) then return true end
  end
  return false
end

local function world()
  Stubs.clearCard()
  Stubs.install(root)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  linkUp, reads = false, 0
  _G.getRSSI = function() return linkUp and 90 or 0, 45, 42 end
  local read = model.getCustomFunction
  model.getCustomFunction = function(index)
    if readByLook() then reads = reads + 1 end
    return read(index)
  end
end

local function entry(name, active, switch)
  return { switch = switch or 1, func = FUNC_PLAY_SCRIPT, name = name, active = active or 1, repetition = 0 }
end

local EMPTY = { switch = 0, func = 0, active = 0, repetition = 0 }

local function start(zone, intro)
  local Runtime = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  local widget = Runtime.new(zone or { x = 0, y = 0, w = 480, h = 272 }, {})
  widget.preferences = widget.preferences or {}
  widget.preferences.dashboard = { standby_intro_seen = not intro or nil }
  return widget
end

-- `each` sees every pass: what stood before it, and how many slots the look read in it.
local function pass(widget, count, event, each)
  for _ = 1, count do
    local job, before = widget._job, reads
    Stubs.tick()
    widget.refresh(widget, event, nil)
    if each then each(job, reads - before) end
  end
end

local function labelled(text)
  local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees] or {}
  for i = 1, #tree do
    local node = tree[i]
    if node.type == "label" and (type(node.text) == "function" and node.text() or node.text) == text then
      return node, i, tree
    end
  end
  return nil
end

-- Long enough for a pause, a whole look and the build after it.
local SETTLE = 90

-- Shown, wherever the entry sits.
for _, slot in ipairs({ 0, 5, 8, 63 }) do
  world()
  Stubs.customFunctions[slot] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE)
  local tag = "rf2bg in slot " .. slot
  local node, at, tree = labelled(LINE)
  check(node ~= nil, tag .. ": the line is shown")
  check(labelled(REASON) == nil, tag .. ": it stands in the strip, in the place of the general reason")
  check(labelled(WAITING) ~= nil, tag .. ": the connection reason stays below it")
  local warning = _G.rfsuite.require("lib/color_schemes.lua").colors(nil).warning
  check(at ~= nil and tree[at - 1].type == "rectangle" and tree[at - 1].color == warning,
    tag .. ": its marker has the warning color")
end

-- In full screen as well.
do
  world()
  Stubs.customFunctions[3] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE, 0)
  check(labelled(LINE) ~= nil, "full screen: the line is shown")
end

-- Goes, on the standing screen.
for _, change in ipairs({
  { "removed", EMPTY }, { "unticked", entry("rf2bg", 0) }, { "left without a switch", entry("rf2bg", 1, 0) },
  { "replaced by rfsbg", entry("rfsbg") },
}) do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, change[1] .. ": the line stands first")
  Stubs.customFunctions[5] = change[2]
  pass(widget, SETTLE)
  check(labelled(LINE) == nil and labelled(REASON) ~= nil, change[1] .. ": the line goes, the general reason is back")
  -- And back again, on the same screen.
  Stubs.customFunctions[5] = entry("rf2bg")
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, change[1] .. ": an entry that comes back is shown again")
end

-- Goes over a trip to the radio's menus, where the widget runs in the background.
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, "menu trip: the line stands first")
  for _ = 1, 5 do Stubs.tick(); widget:background() end
  Stubs.customFunctions[5] = EMPTY
  local seen = false
  pass(widget, SETTLE, nil, function() if widget._treeKind == "standby" and labelled(LINE) then seen = true end end)
  check(widget._treeKind == "standby" and not seen, "menu trip: with the entry removed the line does not come back")
end

-- Silent.
for _, other in ipairs({ { "rfsbg", entry("rfsbg") }, { "another script", entry("other") },
    { "rf2bg unticked", entry("rf2bg", 0) }, { "rf2bg without a switch", entry("rf2bg", 1, 0) },
    { "a sound named rf2bg", { switch = 1, func = FUNC_PLAY_SCRIPT + 1, name = "rf2bg", active = 1, repetition = 0 } } }) do
  world()
  Stubs.customFunctions[5] = other[2]
  local widget = start()
  pass(widget, SETTLE)
  check(widget._treeKind == "standby" and labelled(REASON) ~= nil and labelled(LINE) == nil,
    other[1] .. " alone: no line")
end

-- A zone with one line of text keeps the connection reason in it.
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local widget = start({ x = 0, y = 0, w = 480, h = 120 })
  pass(widget, SETTLE)
  check(labelled(REASON) ~= nil and labelled(LINE) == nil, "a zone with one line of text keeps the connection reason")
  check(reads == 0, "a zone with one line of text reads no slot", reads)
end

-- Reads: a few a pass, none beside a build, and a pause between two looks.
do
  world()
  local widget = start()
  local most, beside, total, quiet, longest = 0, 0, 0, 0, 0
  pass(widget, 200, nil, function(job, n)
    most, total = math.max(most, n), total + n
    if job ~= nil then beside = beside + n end
    if n == 0 then quiet = quiet + 1; longest = math.max(longest, quiet) else quiet = 0 end
  end)
  check(total > 0, "reads: the waiting screen reads the slots", total)
  check(most <= 8, "reads: at most eight slots a pass", most)
  check(beside == 0, "reads: none on a pass that builds", beside)
  check(longest >= 48, "reads: about five seconds between two looks", longest)
end

-- Reads: none once a flight controller is there, in flight, after it, or with the tool open.
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  local widget = start({ x = 0, y = 0, w = 800, h = 458 })
  pass(widget, SETTLE)
  check(reads > 0 and labelled(LINE) ~= nil, "connect: the waiting screen read the slots first, the control", reads)
  linkUp = true
  local MspRuntime = _G.rfsuite.require("tasks/msp/runtime.lua")
  local there = 0
  pass(widget, 400, nil, function(_, n) if MspRuntime.getState().lastConnected == true then there = there + n end end)
  check(widget.connectionReady == true and widget._treeKind ~= "standby", "connect: the dashboard is up", widget._treeKind)
  check(there == 0, "connect: no slot is read with a flight controller there", there)
  check(labelled(LINE) == nil, "connect: the line is gone")
  check(widget._standbyCache == nil, "connect: nothing of the look is kept")
  check(#Stubs.customFunctionWrites == 0, "connect: the suite adds no decoder beside rf2bg", #Stubs.customFunctionWrites)
  -- Back on the bench without a flight: the screen waits again, looks again, and says so.
  linkUp = false
  pass(widget, 150)
  check(widget._treeKind == "standby" and labelled(LINE) ~= nil, "link lost on the ground: the line is back", widget._treeKind)
  linkUp = true
  pass(widget, 400)
  check(widget.connectionReady == true and labelled(LINE) == nil, "link back: the dashboard is up again")
  reads = 0
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  pass(widget, 60)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"] = 4, 50
  pass(widget, 120)
  check(widget.flightMode == "inflight" and reads == 0, "in flight: no slot is read", reads)
  linkUp = false
  pass(widget, 100)
  check(widget.state.armed == true and reads == 0 and labelled(LINE) == nil, "link lost in flight: no slot is read", reads)
  linkUp = true
  pass(widget, 120)
  Stubs.sensors["ARM"], Stubs.sensors["Thr%"], Stubs.sensors["Gov"] = 0, 0, 0
  pass(widget, 200)
  linkUp = false
  pass(widget, 100)
  check(reads == 0 and widget._treeKind ~= "standby", "after the flight: no slot is read", reads)
end
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE, 0)
  check(reads > 0, "tool: the waiting screen read the slots first, the control", reads)
  reads = 0
  widget._toolHost = { phase = "run", home = { run = function() return 0 end }, cpuHits = 0 }
  pass(widget, SETTLE, 0)
  check(reads == 0, "tool: no slot is read while it is open", reads)
end

-- The control for the check above: the same connect without the entry adds the suite's decoder.
do
  world()
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  local widget = start({ x = 0, y = 0, w = 800, h = 458 })
  linkUp = true
  pass(widget, 400)
  check(#Stubs.customFunctionWrites == 1, "connect: without rf2bg the suite adds its decoder", #Stubs.customFunctionWrites)
end

-- Changes: zone, language, the first-start tile, a second dashboard, the compile pass.
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local widget = start()
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, "zone: the line stands first")
  widget.zone = { x = 0, y = 0, w = 480, h = 120 }
  pass(widget, 30)
  -- The page's own rectangle says which zone the screen was built for. The reason is worked out ten
  -- times a second, so the first screen after the change may still name the script.
  check(Stubs.lvgl.trees[#Stubs.lvgl.trees][1].h == 120 and labelled(LINE) == nil and labelled(REASON) ~= nil,
    "zone: made low, it goes back to the general reason")
  widget.zone = { x = 0, y = 0, w = 480, h = 272 }
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, "zone: made high again, the line is back")
  widget.i18n = _G.rfsuite.require("i18n/init.lua").new("de")
  pass(widget, 30)
  check(labelled(LINE_DE) ~= nil and labelled(LINE) == nil, "language: the line is in German")
end
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  -- The tile shows in a zone about the size of the screen, and steps down to a font the stubs lack.
  LCD_W, LCD_H, TINSIZE = 480, 272, TINSIZE or 0x500
  local widget = start({ x = 0, y = 0, w = 480, h = 270 }, true)
  pass(widget, SETTLE)
  check(labelled("Getting started") ~= nil and labelled(LINE) ~= nil, "first start: the tile and the line stand together")
end
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local first, second = start(), start({ x = 0, y = 0, w = 390, h = 222 })
  for _ = 1, SETTLE do pass(first, 1); pass(second, 1) end
  check(first.state.standbyInfoKind == "competing_decoder" and second.state.standbyInfoKind == "competing_decoder",
    "two dashboards: both say so")
  first:background()
  Stubs.customFunctions[5] = EMPTY
  pass(second, SETTLE)
  check(second.state.standbyInfoKind == "controller_missing", "two dashboards: one gone, the other still looks",
    second.state.standbyInfoKind)
end
do
  world()
  Stubs.customFunctions[5] = entry("rf2bg")
  local Precompile = _G.rfsuite.require("lib/precompile.lua")
  local running = true
  Precompile.startIfStale = function() return true end
  Precompile.stepShared = function() end
  Precompile.isRunning = function() return running end
  Precompile.runsBehindConnection = function() return false end
  Precompile.needsRestart = function() return false end
  Precompile.getProgress = function() return 1, 10 end
  local widget = start()
  pass(widget, SETTLE)
  check(widget.state.standbyInfoKind == "suite_loading" and reads == 0, "compiling: its reason stands and no slot is read",
    tostring(widget.state.standbyInfoKind) .. ", " .. reads)
  running = false
  pass(widget, SETTLE)
  check(labelled(LINE) ~= nil, "compiling: once done, the line comes")
end

-- Stops: the first three calls, the load of the module among them, each cut off in turn after any
-- number of instructions.
local moduleChunk = loadfile(root .. "/src/rfsuite/lib/competing_decoder.lua")
check(moduleChunk ~= nil, "stops: the module is there")
if moduleChunk then
  world()
  -- On the radio these are C functions, so no stop falls inside them. A coroutine's resume is one as
  -- well, and the count hook below belongs to this thread alone.
  local function native(fn)
    return coroutine.wrap(function(...)
      local args = table.pack(...)
      while true do args = table.pack(coroutine.yield(fn(table.unpack(args, 1, args.n)))) end
    end)
  end
  local MODULE = "lib/competing_decoder.lua"
  model.getCustomFunction = native(function(index) return Stubs.customFunctions[index] end)
  local realLoadScript, now = loadScript, 0
  _G.loadScript = native(function(path, mode)
    if string.find(tostring(path), MODULE, 1, true) then return moduleChunk end
    return realLoadScript(path, mode)
  end)
  _G.getTime = native(function() return now end)
  _G.rfsuite.require("lib/log.lua")

  -- Runs `call` with a stop after `limit` instructions; true if it was cut.
  local function cutAt(call, limit)
    local cut = false
    -- Set and taken off inside the protected call, so the stop cannot fall on this file.
    pcall(function()
      debug.sethook(function() debug.sethook(); cut = true; error("CPU limit", 0) end, "", limit)
      call()
      debug.sethook()
    end)
    debug.sethook()
    return cut
  end
  -- `new` answers the call to repeat and a function that settles it and says whether it ended well.
  local function sweep(name, calls, new)
    local bad, cuts = {}, 0
    for whole = 0, calls - 1 do
      local limit = 0
      repeat
        limit = limit + 1
        local call, settled = new()
        for _ = 1, whole do call() end
        local cut = cutAt(call, limit)
        if cut then cuts = cuts + 1 end
        if not settled() then bad[#bad + 1] = whole .. "+" .. limit end
      until not cut or limit > 3000
      check(limit <= 3000, name .. ": the sweep reaches the end of call " .. (whole + 1), limit)
    end
    check(cuts > 100, name .. ": calls were cut off, the control", cuts)
    check(#bad == 0, name .. ": it ends well after a stop at any point", #bad .. " bad, " .. table.concat(bad, " ", 1, math.min(#bad, 8)))
  end

  -- A fresh screen module for every stop: what one of them kept must not carry the next.
  local standbyChunk = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/standby.lua"))
  check(type(standbyChunk().lookForDecoder) == "function", "stops: the waiting screen looks")
  if type(standbyChunk().lookForDecoder) == "function" then
    Stubs.customFunctions[9] = entry("rf2bg")
    sweep("stops, waiting screen", 3, function()
      _G.rfsuite.clearModule(MODULE)
      local Standby, cache = standbyChunk(), {}
      now = 1000
      local function call() Standby.lookForDecoder(cache, 272) end
      return call, function()
        -- One pause of five seconds is what a stop may cost.
        now = now + 501
        for _ = 1, 4 do call() end
        return cache.competingDecoder == "rf2bg"
      end
    end)
  end

  -- The task: with the entry it adds nothing, without it the suite's decoder, once.
  local taskChunk = assert(loadfile(root .. "/src/rfsuite/tasks/events/onconnect/tasks/function_script.lua"))
  for _, case in ipairs({ { "with rf2bg", entry("rf2bg"), 0 }, { "without it", EMPTY, 1 } }) do
    sweep("stops, connect task " .. case[1], 3, function()
      _G.rfsuite.clearModule(MODULE)
      for i = 0, 63 do Stubs.customFunctions[i] = EMPTY end
      Stubs.customFunctions[9] = case[2]
      Stubs.customFunctionWrites = {}
      local task = taskChunk()
      return task.wakeup, function()
        for _ = 1, 12 do
          if not task.isComplete() and not pcall(task.wakeup) then return false end
        end
        return task.isComplete() and #Stubs.customFunctionWrites == case[3]
      end
    end)
  end
end

-- Fits, by EdgeTX's own font widths.
do
  world()
  local Widths = assert(loadfile(ROOT .. "/bin/dashboard/edgetx_font_widths.lua"))()
  local Standby = _G.rfsuite.require("widgets/dashboard/standby.lua")
  local ZONES = {
    { "lrg", 800, 480 }, { "lrg", 800, 458 }, { "lrg", 800, 412 }, { "lrg", 700, 412 },
    { "std", 480, 320 }, { "std", 480, 270 }, { "std", 390, 270 },
    { "std", 480, 272 }, { "std", 480, 222 }, { "std", 390, 222 },
    -- Half the width, as in a layout of two columns.
    { "lrg", 400, 412 }, { "std", 240, 222 },
  }
  local missing = {}
  for _, locale in ipairs({ "en", "de" }) do
    local texts = assert(loadfile(root .. "/src/rfsuite/i18n/" .. locale .. ".lua"))().widgets.dashboard.standby
    local text = texts.info_competing_decoder
    check(type(text) == "string", locale .. ": the line has a text")
    for _, zone in ipairs(ZONES) do
      local font = Widths[zone[1]].XS
      lcd.sizeText = function(value)
        local width = 0
        for _, code in utf8.codes(tostring(value)) do
          if font[code] == nil then missing[#missing + 1] = code else width = width + font[code] end
        end
        return width, font.line
      end
      local tag = string.format("%s %dx%d", locale, zone[2], zone[3])
      local function strip(value)
        local children = Standby.build({ w = zone[2], h = zone[3] }, "Waiting", function(key, fallback)
          return texts[key] or fallback end, {}, {}, {}, { text = value, level = "warning" })
        for i = 1, #children do if children[i].type == "label" then return children[i] end end
      end
      local node = strip(text or "")
      check(text ~= nil and node.text == text and lcd.sizeText(node.text) <= node.w, tag .. ": the line is whole", node.text)
      check(strip(string.rep("W", 200)).text ~= string.rep("W", 200), tag .. ": a line too long is cut, the control")
    end
  end
  check(#missing == 0, "every character is in the font table", missing[1])
end

-- The connect task judges a slot the same way, and still adds the suite's decoder where nothing competes.
for _, case in ipairs({
  { "rf2bg active", entry("rf2bg"), 0 }, { "rf2bg unticked", entry("rf2bg", 0), 1 },
  { "rf2bg without a switch", entry("rf2bg", 1, 0), 1 }, { "rfsbg there", entry("rfsbg"), 0 },
  { "no script", EMPTY, 1 },
}) do
  world()
  Stubs.customFunctions[20] = case[2]
  _G.rfsuite.require("lib/log.lua")
  local task = assert(loadfile(root .. "/src/rfsuite/tasks/events/onconnect/tasks/function_script.lua"))()
  for _ = 1, 12 do task.wakeup() end
  check(task.isComplete(), "task, " .. case[1] .. ": it completes")
  check(#Stubs.customFunctionWrites == case[3], "task, " .. case[1] .. ": entries written", #Stubs.customFunctionWrites)
end

print(string.format("verify_competing_decoder: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
