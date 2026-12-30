-- While a save runs, the header's Save cannot be pressed: from the press until the whole save is over, its restart and the read of
-- what was stored included. It comes back in every ending, and with it the change that was made meanwhile can be saved.
-- The button as it is drawn, on the real dashboard with the real tool, its pages, the pipeline and the queue, with two scripted
-- boards. Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_button.lua [setup_ports_page | ... | elsewhere] [--verbose]
local only = arg[1] and string.match(arg[1], "^[%a_]+$") and table.remove(arg, 1)
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("the header's Save")

local control = dofile("bin/settings_core/power_control.lua")

-- Can the pilot press Save now? The radio asks the button itself, again and again; nil where none is drawn.
local function lit()
  local onSave = hidden("onSave")
  local answer, seen = nil, {}
  local function walk(node)
    if type(node) ~= "table" or seen[node] then return end
    seen[node] = true
    if node.type == "button" and node.press == onSave then answer = node.active() == true end
    for _, child in pairs(node) do walk(child) end
  end
  walk(Stubs.lvgl.trees)
  return answer
end
local function redraw()
  w.state.pendingBuildUI = true
  run(3)
end
local function saves() return _G.rfsuite.tasks.savePipeline end
local function busy()
  local shared, visit = saves(), find(w.page.onSave, "ui").runtime
  local pending = type(visit) == "table" and visit.readPending
  return w.state.pendingSaveAction ~= nil or shared and shared.run ~= nil or Msp().pageWrite() ~= nil
    or type(visit) == "table" and (visit.needsRead == true or type(pending) == "table" and pending.afterSave ~= nil) or false
end
local function continue()
  Pipeline().dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  redraw()
end

-- Runs until nothing of the save is left. Answers in how many passes Save was lit though something of it was going on.
local function through(limit)
  local wrong, seen, quiet = 0, 0, 0
  for _ = 1, limit or 2500 do
    if not pageOpen() then break end
    if Pipeline().isDismissible() or Pipeline().hasOutcome() or w.state.saveOutcome then continue() end
    if busy() then
      seen, quiet = seen + 1, 0
      if lit() then wrong = wrong + 1 end
    else
      quiet = quiet + 1
      if quiet > 40 and w.queue:isProcessed() then break end
    end
    run(1)
  end
  redraw()
  return wrong, seen
end

-- A page, the command it writes, and how a value of it is changed.
local function field(path, key) return function(ui) ui[path][key] = ui[path][key] + 1 end end
local PAGES = {
  { "setup_ports_page", 55, function(ui) ui.portsWorking[1].msp_baud_index = ui.portsWorking[1].msp_baud_index + 1 end },
  { "setup_mixer_swashgeometry_page", 43, field("config", "swash_phase") },
  { "flight_tuning_pids_page", 202, field("config", "pid_0_P") },
}
local function opened(page)
  openPage(page[1], true)
  run(60)
  redraw()
  local ui = find(w.page.onSave, "ui")
  assert(pcall(page[3], ui) or pcall(function() local k = next(ui.config) ui.config[k] = ui.config[k] end))
  ui.dirty = true
  run(5)
  check(lit() == true, page[1] .. ": lit before the press (control)", lit())
  return ui
end
local function pressed(page, ending)
  save()
  run(1)
  check(lit() ~= true, page[1] .. ", " .. ending .. ": dark right behind the press", lit())
end
local function over(page, ending, wrong, seen)
  local label = page[1] .. ", " .. ending
  check(seen > 0, label .. ": something of the save was going on (control)", seen)
  check(wrong == 0, label .. ": never lit meanwhile", wrong .. " of " .. seen .. " passes")
  check(lit() == true, label .. ": lit again when it is over", lit())
end

for _, page in ipairs(PAGES) do
  if not only or only == page[1] then
  -- Stored, with the restart where the page has one; a change made meanwhile is saved by the next press.
  local ui = opened(page)
  pressed(page, "stored")
  over(page, "stored", through())
  ui.dirty = true
  local from = w.cycle
  if lit() then save() end
  check((outcome() or {}).saved == true and got("A", from, { [EEPROM] = true }) == "250", page[1] .. ": the next Save goes through")

  opened(page)
  w.mute[page[2]] = true
  pressed(page, "write not answered")
  local wrong, seen = through()
  w.mute[page[2]] = nil
  over(page, "write not answered", wrong, seen)

  opened(page)
  w.mute[EEPROM] = true
  pressed(page, "commit not answered")
  wrong, seen = through()
  w.mute[EEPROM] = nil
  over(page, "commit not answered", wrong, seen)

  opened(page)
  w.mute[UID] = true
  pressed(page, "flight controller silent")
  wrong, seen = through()
  w.mute[UID] = nil
  over(page, "flight controller silent", wrong, seen)

  -- The link goes at one place of the save after the other.
  local cut = 0
  for _, passes in ipairs({ 2, 6, 12, 25 }) do
    opened(page)
    pressed(page, "link lost after " .. passes)
    run(passes)
    local began = busy()
    lose(10)
    back("A")
    wrong, seen = through()
    check(wrong == 0 and lit() == true, page[1] .. ", link lost after " .. passes .. ": dark while it goes on, and lit again", lit())
    if began then cut = cut + 1 end
  end

  check(cut >= 2, page[1] .. ": the link was lost in the middle of a save (control)", cut)

  -- The link does not come back while the page reads back what was stored: once the read is given up, Save is given back.
  opened(page)
  pressed(page, "read-back given up")
  for _ = 1, 1500 do
    if Pipeline().isDismissible() then Pipeline().dismiss() end
    local visit = Msp().getState().pageVisit
    if saves().run == nil and visit.readsBack and visit.readsBack() then break end
    run(1)
  end
  check(lit() ~= true, page[1] .. ": dark while it reads back", lit())
  w.mute = setmetatable({}, { __index = function(_, cmd) return cmd ~= UID and cmd ~= 101 end })
  wrong, seen = through()
  w.mute = {}
  local runtime = find(w.page.onSave, "ui").runtime
  if type(runtime) == "table" and runtime.readFailed then
    check(wrong == 0 and lit() == true, page[1] .. ": the read-back was given up, and Save given back", lit())
  else
    check(false, page[1] .. ": the read-back was not given up (control)", seen)
  end

  -- Left while it runs, and opened again.
  opened(page)
  pressed(page, "closed")
  run(3)
  w.full = false
  run(60, function() return not pageOpen() end)
  run(20)
  pcall(reopenPage, page[1], true, true)
  w.page = hidden("getActivePageModule")()
  run(60)
  through()
  check(lit() == true, page[1] .. ", closed and opened again: lit when it is over", lit())

  -- A pass stopped by the instruction limit, at places all over the save.
  local stops, dark = 0, 0
  for at = 1, 24 do
    opened(page)
    save()
    run(at % 12)
    local hit = false
    -- The hook is set and taken off inside the protected call: a count that ends right behind the pass must not raise in this file.
    pcall(function()
      debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", 150 * at)
      pcall(pass)
      debug.sethook()
    end)
    debug.sethook()
    if hit then stops = stops + 1 end
    through()
    if pageOpen() and lit() ~= true then dark = dark + 1 end
  end
  check(stops > 8, page[1] .. ": passes of the save were stopped (control)", stops)
  check(dark == 0, page[1] .. ": lit again behind every stopped pass", dark .. " of " .. stops)
  end
end

-- Stopped at every line of the host (ui/home.lua) that the press and the passes behind it run through, one after the other: the save
-- is carried out or given up, Save is given back, and Back is not left without an effect.
if not only or only == "stops" then
  -- PIDs hands its save over at once; Power Preferences and Battery ask the flight controller first, as they write the model's file.
  for _, page in ipairs({ { "flight_tuning_pids_page", nil, field("config", "pid_0_P") },
    { "setup_power_preferences_page", nil, function(ui) ui.config.esc_current_limit = (ui.config.esc_current_limit or 20) % 40 + 1 end },
    { "setup_power_battery_page", nil, function() control(w.page.build, "reserve")(20 + w.cycle % 30) end } }) do
  local ui
  local function world()
    openPage(page[1], true)
    run(60)
    ui = find(w.page.onSave, "ui")
  end
  -- The press and the passes behind it; `at`: the line event of the host to stop at, nil: none. Answers the lines run through.
  local function go(at)
    page[3](ui)
    ui.dirty = true
    local n, lines, hit = 0, {}, false
    local function hook(_, line)
      if string.sub(debug.getinfo(2, "S").source, -11) ~= "ui/home.lua" then return end
      n = n + 1
      lines[n] = line
      if n == at then hit = true debug.sethook() error("CPU limit", 0) end
    end
    debug.sethook(hook, "l")
    pcall(save)
    for _ = 1, 12 do if not hit then debug.sethook(hook, "l") end pcall(pass) end
    debug.sethook()
    return lines, hit
  end
  world()
  local lines = go()
  through()
  -- Each line where it is run first, in the press and behind it.
  local targets, seen = {}, {}
  for n, line in ipairs(lines) do if not seen[line] then seen[line] = true targets[#targets + 1] = n end end
  local dark, stops = {}, 0
  for _, at in ipairs(targets) do
    local ran, hit = go(at)
    if hit then
      stops = stops + 1
      through(400)
      if hidden("saveHeld")() then
        dark[#dark + 1] = ran[at]
        world()
      elseif not pageOpen() or w.page ~= hidden("getActivePageModule")() then world() end
    end
  end
  check(stops > 100, page[1] .. ": the press and the passes behind it were stopped (control)", stops)
  check(#dark == 0, page[1] .. ": Save is given back behind every one of them", #dark .. " of " .. stops .. ", ui/home.lua:" .. table.concat(dark, " "))
  end
end

-- A save from elsewhere holds the slot as well.
if not only or only == "elsewhere" then
  opened(PAGES[3])
  w.mute[210] = true
  local link = Msp().getState().link
  assert(Pipeline().startBackground({ client = "elsewhere", pageId = "elsewhere", waits = true, ticket = {},
    steps = { { command = 210, payload = { 1 } } }, onDone = function() end }, { link = link, id = link.id }))
  check(lit() == false, "a write from the dashboard under way: dark", lit())
  w.mute[210] = nil
  run(400, function() return saves().run == nil end)
  check(lit() == true, "and lit again behind it", lit())

  -- A second one has to wait for the slot. The pass that puts it on the waiting list, and the one that takes it off, stopped at every
  -- instruction: nothing is left behind that says somebody waits.
  local evidence = { link = link, id = link.id }
  local function write(name)
    return { client = name, pageId = name, waits = true, ticket = {}, steps = { { command = 210, payload = { 1 } } }, onDone = function() end }
  end
  for part, name in ipairs({ "put on the waiting list", "taken off it" }) do
    local stops, kept, at, hit = 0, 0, 0, false
    repeat
      at, hit = at + (part == 1 and 1 or 3), false
      local function stopped(fn)
        pcall(function()
          debug.sethook(function() debug.sethook() hit = true error("CPU limit", 0) end, "", at)
          fn()
          debug.sethook()
        end)
      end
      assert(Pipeline().startBackground(write("one"), evidence))
      if part == 1 then stopped(function() Pipeline().startBackground(write("two"), evidence) end)
      else
        assert(Pipeline().startBackground(write("two"), evidence))
        run(300, function() return saves().run == nil or saves().run.desc.pageId == "one" and saves().run.result ~= nil end)
        stopped(function() Pipeline().wakeup() end)
      end
      if hit then stops = stops + 1 end
      if not run(300, function() return saves().run == nil and saves().waiting == nil and w.queue:isProcessed() end) then
        kept = kept + 1
        saves().waiting = nil
        run(100)
      end
    until not hit or stops >= 600
    check(stops > 100, "a write " .. name .. ": stopped (control)", stops)
    check(kept == 0 and hidden("saveHeld")() == false, "a write " .. name .. ": Save is given back behind every stop", kept .. " of " .. stops)
  end

  -- An ESC's write does not go through the pipeline (tasks/msp/page_identity.lua).
  local state = Msp().getState()
  state.pageWrite = { visit = state.pageVisit }
  check(lit() == false, "an ESC's write is out: dark", lit())
  state.pageWrite = nil
  check(lit() == true, "and lit again when it is answered", lit())

  -- Another flight controller answers the save.
  opened(PAGES[1])
  silentSwap(20)
  pressed(PAGES[1], "another flight controller")
  local wrong, seen = through()
  check(wrong == 0 and seen > 0, "another flight controller: dark while it is asked", wrong .. " of " .. seen)
  -- What is on the screen then is not this page's any more; a page that is opened now has its Save.
  check(hidden("saveHeld")() == false, "another flight controller: nothing keeps Save dark behind it")

  -- A page that saves the model's own file: the flight controller is only asked who it is.
  opened({ "setup_power_preferences_page", nil, function(ui) ui.config.esc_current_limit = 21 end })
  pressed({ "setup_power_preferences_page" }, "model's file")
  wrong, seen = through()
  over({ "setup_power_preferences_page" }, "model's file", wrong, seen)
end
finish()
