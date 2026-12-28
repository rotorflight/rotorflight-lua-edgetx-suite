-- What a setup page puts in as it lets its override go -- the value it had tried live taken back, then the release -- reaches the
-- flight controller also where the link falls right behind that, or where the page's close is stopped by the instruction limit.
-- Firmware without a time for overrides would otherwise hold its outputs until it is restarted. On the real dashboard with the
-- real tool, all five pages that use app/pages/lib/live_override.lua. Offline, from the repository root:
--   lua5.3 bin/msp/verify_release_arrives.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("release arrives")

local function trim(key) return function(ui) ui.config[key] = ui.config[key] + 7 end end
local function servo(ui) ui.config.mid = ui.config.mid + 7 end
-- The page, the command of its override, the outputs it names, how a value is changed, and the write that carries it.
local PAGES = {
  { id = "setup_mixer_trims_page", cmd = OVERRIDE, inputs = 4, change = trim("swash_trim_0"), write = MIXER },
  { id = "setup_mixer_tail_page", cmd = OVERRIDE, inputs = 1, change = trim("tail_center_trim"), write = MIXER },
  { id = "setup_mixer_swashgeometry_page", cmd = OVERRIDE, inputs = 4, change = trim("swash_phase"), write = MIXER },
  { id = "setup_servos_pwm_page", cmd = 196, inputs = 1, change = servo, write = 213 },
  { id = "setup_servos_bus_page", cmd = 196, inputs = 1, change = servo, write = 213 },
}

local ui, trial
local function star()
  w.confirm = nil
  w.page.onStar({ requestRebuild = function() end })
  run(2)
  local yes = w.confirm and (w.confirm.confirm or w.confirm.onConfirm)
  if yes then yes() end
end
local function writes(cmd, board, from)
  local out = {}
  for _, e in ipairs(w.log) do
    if e.cmd == cmd and e.board == (board or "A") and e.at > (from or 0) then out[#out + 1] = table.concat(e.bytes, ",") end
  end
  return out
end
-- The outputs whose last write was not a release, by what the flight controller has got.
local function held(page)
  local last, n, names = {}, 0, {}
  for _, e in ipairs(w.log) do
    if e.cmd == page.cmd and e.board == "A" then
      local at = page.cmd == OVERRIDE and 2 or 1
      local value = e.bytes[at] + e.bytes[at + 1] * 256
      last[at == 2 and e.bytes[1] or 0] = value ~= 2501 and value ~= 2001
    end
  end
  for index, on in pairs(last) do if on then n, names[#names + 1] = n + 1, index end end
  table.sort(names)
  return n, table.concat(names, ",")
end
-- The page with its override on and a changed value out live.
local function live(page)
  newWorld()
  reopenPage(page.id, true)
  run(60)
  ui = find(w.page.onSave, "ui")
  star()
  run(40)
  page.change(ui)
  ui.dirty = true
  run(20)
  local sent = writes(page.write)
  trial = sent[#sent]
  return held(page) == page.inputs and trial ~= nil
end
local function takenBack(page)
  local sent = writes(page.write)
  return sent[#sent] ~= trial
end

local WAYS = {
  { "Back", function() w.state.lastBackTick = 0 hidden("leaveCurrentPage")() end },
  { "the tool closed", function() w.home.requestClose() end },
  { "the tool dropped", function() _G.rfsuite.require("widgets/dashboard/tool_host.lua").abandon(w.widget, "test") end },
  { "*", star, stays = true },
  -- Opened from the tool's own menu, which stays: the page is let go as the menu is drawn.
  { "Back to the menu", function() w.state.landingMenuId, w.state.lastBackTick = nil, 0 hidden("leaveCurrentPage")() end },
}

-- The link falls a few passes behind it, and is back with the same flight controller, once or after a second loss before that has
-- given its id; or with another one, which gets nothing.
for _, page in ipairs(PAGES) do
  for _, way in ipairs(WAYS) do
    local name = page.id .. ", " .. way[1]
    local bad, values, on = nil, nil, true
    for _, passes in ipairs({ 0, 2, 7 }) do
      on = live(page) and on
      way[2]()
      run(passes)
      lose(15)
      back("A")
      run(120)
      local n, names = held(page)
      if n > 0 then bad = (bad and bad .. "; " or "") .. passes .. " passes: " .. names end
      if not way.stays and not takenBack(page) then values = passes end
    end
    check(on, name .. ": the override is on and a value is out live (control)")
    check(bad == nil, name .. ", then the link is lost: every output is let go once it is back", bad)
    check(values == nil, name .. ", then the link is lost: and the value tried is taken back", values)
  end
end
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  live(page)
  WAYS[1][2]()
  run(1)
  lose(15)
  w.mute, w.linkDown = { [UID] = true }, false
  run(4)
  lose(15)
  back("A")
  run(120)
  check(held(page) == 0 and takenBack(page), page.id .. ": let go and taken back behind two losses", (select(2, held(page))))

  live(page)
  WAYS[1][2]()
  run(1)
  local from = w.cycle
  lose(60)
  back("B")
  run(200)
  check(#writes(page.cmd, "B", from) == 0 and #writes(page.write, "B", from) == 0, page.id .. ": another flight controller gets nothing of it")

  -- Switched off once and the link kept: nothing goes out twice.
  live(page)
  from = w.cycle
  WAYS[1][2]()
  run(120)
  check(#writes(page.cmd, "A", from) == page.inputs and #writes(page.write, "A", from) == 1, page.id .. ": without a loss each goes out once (control)",
    #writes(page.cmd, "A", from) .. " and " .. #writes(page.write, "A", from))
end

-- The close is stopped by the instruction limit at a line of the page's close hook. The radio raises that once in a pass and
-- lets the rest of the pass go on (EdgeTX, luaHook). `twice`: also the close that follows, at every one of its lines.
local function closeStopped(page, way, line, twice)
  local on = live(page)
  local onClose, calls, reached = w.page.onClose, 0, false
  w.page.onClose = function(ctx)
    calls = calls + 1
    local stop = calls == 1 and line or calls == 2 and twice
    if not stop then return onClose(ctx) end
    local n = 0
    debug.sethook(function()
      n = n + 1
      if n == stop then
        debug.sethook()
        reached = reached or calls == 1
        error("CPU limit", 0)
      end
    end, "l")
    onClose(ctx)
    debug.sethook()
  end
  WAYS[way][2]()
  run(80)
  debug.sethook()
  return on and calls > 0, reached
end
for _, page in ipairs({ PAGES[1], PAGES[4] }) do
  for way = 1, 3 do
    local on, bad, value, stops = true, nil, nil, 0
    for line = 3, 900, 61 do
      local ok, reached = closeStopped(page, way, line)
      on = on and ok
      if held(page) > 0 then bad = bad or line end
      if not takenBack(page) then value = value or line end
      if not reached then break end
      stops = stops + 1
    end
    local name = page.id .. ", " .. WAYS[way][1] .. " and the close stopped"
    check(on and stops > 3, name .. ": it was, at lines over the whole hook (control)", stops)
    check(bad == nil, name .. ": every output is let go", bad and "line " .. bad)
    check(value == nil, name .. ": and the value tried is taken back", value and "line " .. value)
  end
  -- Stopped a second time as well: the tool goes on, and the page can be opened and used again.
  for _, second in ipairs({ 3, 60, 150 }) do
    closeStopped(page, 1, 60, second)
    w.page.onClose = nil
    local opened = pcall(reopenPage, page.id, true)
    if opened then
      run(60)
      ui = find(w.page.onSave, "ui")
      star()
      run(40)
      star()
      run(40)
    end
    check(opened and held(page) == 0, page.id .. ": the close stopped twice, at line " .. second .. " the second time: opened again, on, and off")
  end
end

-- Stopped beside the hook, in what calls it: at every line from its start on, the hook's own lines among them.
local BESIDE = {
  { WAYS[2], "releaseAll", function() return find(w.home.run, "PageRegistry") end },
  { WAYS[3], "releasePages", function() return w.home end },
  { WAYS[5], "release", function() return find(w.home.run, "PageRegistry") end },
}
for _, beside in ipairs(BESIDE) do
  local page, way, name, owner = PAGES[4], beside[1], beside[2], beside[3]
  local on, bad, value, stops = true, nil, nil, 0
  for line = 1, 34, 3 do
    on = live(page) and on
    local at, calls, reached = owner(), 0, false
    local fn = at[name]
    at[name] = function(...)
      calls = calls + 1
      if calls > 1 then return fn(...) end
      local n = 0
      debug.sethook(function()
        n = n + 1
        if n == line then
          debug.sethook()
          reached = true
          error("CPU limit", 0)
        end
      end, "l")
      local result = fn(...)
      debug.sethook()
      return result
    end
    way[2]()
    run(60)
    debug.sethook()
    if reached then stops = stops + 1 end
    if held(page) > 0 then bad = (bad and bad .. "," or "") .. line end
    if not takenBack(page) then value = (value and value .. "," or "") .. line end
  end
  check(on and stops == 12, way[1] .. ", stopped in " .. name .. ": it was, at every line tried (control)", stops)
  check(bad == nil, way[1] .. ", stopped in " .. name .. ": every output is let go", bad and "line " .. bad)
  check(value == nil, way[1] .. ", stopped in " .. name .. ": and the value tried is taken back", value and "line " .. value)
end
finish()
