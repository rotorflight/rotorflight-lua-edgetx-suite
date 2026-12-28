-- A theme shows a link lost in flight itself (`linkLost = true` in its init.lua): its in-flight page stays, and
-- the state says for how long. Offline:
--
--   lua5.3 bin/dashboard/verify_theme_shows_lost_link.lua [--verbose]
--
-- The dashboard's real runtime and the MSP runtime run in the accounting world (bin/accounting/stubs) against its
-- scripted flight controller, as in verify_summary_after_link_loss.lua. The themes are a pilot's own, written onto
-- the card in memory: the same files with the field and without it. What counts is the page that is drawn.
--
-- What is checked:
--   stays      link away 0.5 to 6 s, in the zone and at full screen, calls 0.1 to 0.6 s apart: with the field the
--              in-flight page stands through the loss and the return and is not built again; without it the waiting
--              screen comes, as for every theme. The summary follows the landing;
--   values     `linkLostSeconds` counts while the link is away, stands still from its return and is nil once the
--              dashboard is ready; `fuelBeforeLoss` is the level from before; `flightSeconds` runs on;
--   inside     the link goes in the middle of a call, behind each of the looks the suite takes at it there;
--   between    the stream ends between two sensors of one read, so that the ones behind it answer 0: no figure of the page,
--              its snapshot or the flight record takes one, and a 0 the flight controller sends still counts;
--   twice      a second loss counts on where the dashboard was not ready again yet, and from 0 where it was;
--   for good   the page still stands five minutes later, also where the model was landed meanwhile; a new connection
--              ends it, of the same flight controller and of another;
--   ends       a disarm behind the return, another flight controller, one that gives no id, one whose version is
--              refused, and a second flight before the id is there: the waiting screen and no value left over;
--   said       announcements and event history are the same with the field and without it;
--   presses    no press and no key on the page opens the tool or tuning or has anything sent or stored, then or later;
--   views      a view with readings, the theme's, the widget's or one in the zone, closes with the loss and opens again once the
--              dashboard is ready; at full screen a theme that leaves that to the quick menu has the waiting screen;
--   new page   a theme loaded anew during the loss is built anew;
--   off screen the loss falls into the time another screen of the radio is up;
--   not asked  a theme made of boxes, and Default in place of a theme that does not load: the waiting screen;
--   stopped    a pass stopped at the instruction limit, at many places of the loss and of the return: the waiting
--              screen is never drawn. And at every instruction of the few functions that note, end and forget a loss;
--   checker    bin/themes/validate.lua takes a theme whose page changes with the loss, and refuses one whose page does not.
-- Exit status: 0 green, 1 failed expectations, 2 invalid arguments.

local ROOT = "."
do
  local this = arg and arg[0]
  local dir = type(this) == "string" and string.match(this, "^(.*)[/\\][^/\\]*$") or nil
  if dir then ROOT = string.match(dir, "^(.*)[/\\]bin[/\\]dashboard$") or (dir .. "/../..") end
end

local verbose = false
for i = 1, #arg do
  if arg[i] == "--verbose" then
    verbose = true
  else
    io.stderr:write("usage: lua5.3 bin/dashboard/verify_theme_shows_lost_link.lua [--verbose]\n")
    os.exit(2)
  end
end

local Stubs = assert(loadfile(ROOT .. "/bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile(ROOT .. "/bin/accounting/stubs/fc.lua"))()

local API_DIR = ROOT .. "/src/rfsuite/tasks/msp/api"
local API_FILES = {}
do
  local p = io.popen('ls -1 "' .. API_DIR .. '"')
  for line in p:lines() do
    line = string.gsub(line, "\r", "")
    if string.sub(line, -4) == ".lua" then API_FILES[#API_FILES + 1] = line end
  end
  p:close()
  table.sort(API_FILES)
end

local MSP_API_VERSION, MSP_UID = 1, 160
local SENSORS = {
  ["Vbat"] = 24.6, ["Curr"] = 3.2, ["Capa"] = 850, ["Bat%"] = 74, ["Cel#"] = 6,
  ["Hspd"] = 1750, ["RQly"] = 96, ["1RSS"] = -42, ["2RSS"] = -45, ["Vbec"] = 8.1,
  ["EscT"] = 48, ["Tmcu"] = 39, ["Thr%"] = 12, ["PID#"] = 1, ["RTE#"] = 1, ["BatP"] = 1,
  ["ARM"] = 0, ["ARMD"] = 0, ["Gov"] = 0,
}

local failures, checks = 0, 0
local unsaid, cases = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if ok then
    if verbose then print("ok   " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
  else
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
  end
end

-- ---------------------------------------------------------------------------
-- The themes on the card
-- ---------------------------------------------------------------------------

local USER = "/SCRIPTS/RFSUITE/user/dashboard/"

local function put(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

-- A phase's page: its name as a fixed text, the figures of a lost link through functions, and at full screen a
-- press for everything a theme can ask the widget for.
local PAGE = [[
local PHASE = "%s"
if _G.pageFileRuns then _G.pageFileRuns() end
return {
  renderKey = function(zone) return PHASE .. "|" .. zone.w end,
  sources = function() return { "rate_profile", "throttle_percent", "esc_temp", "esc_load", "esc_status", "esc_status_live", "link_packet_rate",
    "link_floor", "link_diversity", "Vbec", "Tmcu", "Cel#" } end,
  build = function(zone, state, ctx)
    _G.pagesBuilt = (_G.pagesBuilt or 0) + 1
    local nodes = {
      { type = "label", x = 0, y = 0, text = "PAGE " .. PHASE },
      { type = "label", x = 0, y = 20, text = function()
        return state.linkLostSeconds and ("LINK LOST " .. state.linkLostSeconds) or "LINK"
      end },
    }
    if ctx then
      ctx.keys.pageDown, ctx.keys.sys, ctx.keys.tele = "openView:glance", "openTool", "openTool:tools_flight_log_page"
      for _, after in ipairs({ "openTool", "openTool:tools_flight_log_page", "openTuning", "openView:battery_pick",
        "openView:battery_profile", "openView:menu", "openView:glance", "closeView", "done" }) do
        nodes[#nodes + 1] = { type = "button", x = 0, y = 40, w = 9, h = 9, name = after, press = function() ctx.action(after) end }
      end
      for _, list in ipairs({ "quick", "profiles" }) do
        for _, entry in ipairs(ctx.list(list)) do
          nodes[#nodes + 1] = { type = "button", x = 0, y = 40, w = 9, h = 9, name = "entry " .. entry.id, press = function() ctx.run(entry) end }
        end
      end
      for _, id in ipairs({ "erase_blackbox", "inflight_tuning", "battery_pick", "tool", "flight_log", "battery_profile" }) do
        local entry = assert(ctx.entry(id), id)
        nodes[#nodes + 1] = { type = "button", x = 0, y = 40, w = 9, h = 9, name = "run " .. id, press = function() ctx.run(entry) end }
        for i, option in ipairs(entry.options and entry.options() or {}) do
          nodes[#nodes + 1] = { type = "button", x = 0, y = 40, w = 9, h = 9, name = "run " .. id .. " " .. i,
            press = function() ctx.run(entry, option) end }
        end
      end
    end
    return nodes
  end,
}
]]
local BOXES = [[return { layout = { cols = 1, rows = 1 }, boxes = { { col = 1, row = 1, type = "text", subtype = "telemetry",
  source = "rpm", title = "BOXES" } } }]]

local function writeTheme(name)
  put(USER .. name .. "/init.lua", string.format([[return { name = %q, preflight = "preflight.lua", inflight = "inflight.lua",
    postflight = "postflight.lua", %s fullscreenExit = "longRtn", %s
    views = { { id = "glance", module = "glance.lua" }, { id = "alarm", module = "alarm.lua", where = "both",
      openWhen = function() return _G.alarm == true end } } }]], name, name ~= "small" and 'fullscreen = "theme",' or "",
    name ~= "plain" and "linkLost = true," or ""))
  for _, phase in ipairs({ "preflight", "inflight", "postflight" }) do
    put(USER .. name .. "/" .. phase .. ".lua", name == "boxes" and BOXES or string.format(PAGE, phase))
  end
  put(USER .. name .. "/glance.lua", [[return { build = function(children)
    children[#children + 1] = { type = "label", x = 0, y = 0, text = "VIEW glance" } end }]])
  put(USER .. name .. "/alarm.lua", [[return { build = function(children)
    children[#children + 1] = { type = "label", x = 0, y = 0, text = "VIEW alarm" } end }]])
  if name == "broken" then put(USER .. "broken/inflight.lua", 'error("this module does not load", 0)') end
end

-- ---------------------------------------------------------------------------
-- One radio with its dashboard
-- ---------------------------------------------------------------------------

-- `board` picks the id the flight controller gives, `silent` the commands it does not answer.
local w

local function session() return _G.rfsuite.session end

-- The fixed texts of the tree on screen, and the nodes that can be pressed.
local function walk(nodes, visit)
  for _, node in pairs(nodes) do
    if type(node) == "table" then
      visit(node)
      if type(node.children) == "table" then walk(node.children, visit) end
      if #node > 0 then walk(node, visit) end
    end
  end
end

-- By the name in it, the tree that stands on screen: also while a new one is owed, since it stands until that is built.
local function standing()
  local name = nil
  walk(Stubs.lvgl.trees, function(node)
    if type(node.text) == "string" then name = name or string.match(node.text, "^PAGE (%a+)$") or string.match(node.text, "^VIEW (%a+)$") end
  end)
  return name
end

local function shown()
  if w.widget.built ~= true then return nil end
  return standing() or w.widget._treeKind
end

local function lostText()
  local text = nil
  walk(Stubs.lvgl.trees, function(node)
    if type(node.text) == "function" then
      local ok, value = pcall(node.text)
      if ok and type(value) == "string" and string.match(value, "^LINK") then text = value end
    end
  end)
  return text
end

-- From the call that has seen the loss until the dashboard is ready again behind the return, the in-flight page has to say
-- so in every call it is on screen, whatever the widget thinks of that page by then. Behind that its figures are current,
-- also where the dashboard waits once more, as it does behind a landing.
local function watch()
  if w.widget.connectionReady == true then
    w.stale = not w.linkUp and standing() == "inflight"
  elseif w.shows and w.stale and not w.offScreen and standing() == "inflight" and not string.match(tostring(lostText()), "^LINK LOST") then
    w.unsaid = w.unsaid + 1
  end
end

local function pass(event)
  for _ = 1, w.pace do Stubs.tick() end
  w.count = w.count + 1
  if w.offScreen then
    w.widget.background(w.widget)
    return
  end
  w.widget.refresh(w.widget, w.event and (event or w.event), nil)
  local page = shown()
  if page then
    w.page = page
    w.drawn[page] = (w.drawn[page] or 0) + 1
  end
  watch()
end

local function run(seconds, each)
  for _ = 1, math.ceil(seconds * 10 / w.pace) do
    pass()
    if each then each() end
  end
end

-- The theme on the card; false where something else may have been written there.
local onCard = false

local function world(opts)
  -- Emptying a card and writing a theme are processes and files: the sweeps take it as they left it.
  local theme = opts.theme or "shows"
  local same = opts.sweep == true and onCard == theme
  if not same then Stubs.clearCard() end
  Stubs.install(ROOT)
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  FC.loadReplies(API_DIR, API_FILES)
  if not same then writeTheme(theme) end
  onCard = theme
  for k, v in pairs(SENSORS) do Stubs.sensors[k] = v end
  w = { linkUp = true, count = 0, backAt = -100, board = 0, silent = {}, pace = 1, drawn = {}, looks = 0, sent = {},
    said = {}, reads = {}, unsaid = 0, stale = false, shows = (opts.theme or "shows") == "shows", event = opts.surface ~= "zone" and 0 or nil }
  _G.EVT_VIRTUAL_NEXT_PAGE, _G.EVT_SYS_BREAK, _G.EVT_TELEM_BREAK, _G.EVT_VIRTUAL_EXIT = 901, 902, 903, 904
  FC.dynamicReply = function(cmd)
    local reply = FC.replies[cmd]
    if reply == nil then return reply end
    if cmd == MSP_API_VERSION and w.oldVersion then return { 0, 12, 0 } end
    if cmd ~= MSP_UID or w.board == 0 then return reply end
    local other = {}
    for i = 1, #reply do other[i] = reply[i] end
    other[1] = (other[1] + w.board) & 0xFF
    return other
  end
  local push, swallow = Stubs.onPush, false
  Stubs.onPush = function(frameType, payload)
    local status = payload[3] or 0
    if (status & 0x10) ~= 0 then
      local at = ((status >> 5) & 0x03) == 3 and 4 or 5
      local cmd = (payload[at] or 0) | ((payload[at + 1] or 0) << 8)
      swallow = w.silent[cmd] == true
      w.sent[#w.sent + 1] = cmd
    end
    if swallow or not w.linkUp then return true end
    return push(frameType, payload)
  end
  -- `goneBehind`: the link goes behind that look of the running call.
  _G.getRSSI = function()
    w.looks = w.looks + 1
    if w.goneBehind and w.looks > w.goneBehind then w.linkUp = false end
    return w.linkUp and 90 or 0, 45, 42
  end
  local stubValue = _G.getValue
  _G.getValue = function(name)
    -- `goneAt`: the stream ends in front of that read of the running call.
    w.reads[#w.reads + 1] = name
    if w.goneAt and #w.reads >= w.goneAt then w.linkUp = false end
    if Stubs.sensors[name] ~= nil and not w.linkUp then return 0 end
    return stubValue(name)
  end
  -- Every row is an old one until it is received again, two passes behind the link. `noArm`: the arm state is not
  -- received at all any more.
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    local current = w.linkUp and w.count - w.backAt >= 2 and not (w.noArm and (name == "ARM" or name == "ARMD"))
    return value, current, current
  end
  local open = io.open
  if w.realOpen == nil then
    -- Every announcement has its file.
    io.open = function(path, mode)
      if type(path) == "string" and string.sub(path, 1, 8) == "/SOUNDS/" then return open(ROOT .. "/bin/accounting/budgets.lua", "r") end
      return open(path, mode)
    end
    w.realOpen = open
  end
  -- A clock that goes, so that an entry of the history made in another call has another time.
  _G.getDateTime = function()
    local s = _G.getTime() // 100
    return { year = 2026, mon = 1, day = 1, hour = 12 + s // 3600, min = s // 60 % 60, sec = s % 60 }
  end
  local function note(kind)
    return function(value) w.said[#w.said + 1] = string.format("%d %s %s", w.count, kind, tostring(value)) end
  end
  _G.playFile, _G.playNumber, _G.playTone, _G.playHaptic = note("file"), note("number"), note("tone"), note("haptic")
  local Runtime = assert(loadfile(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua"))()
  w.widget = Runtime.new({ x = 0, y = 0, w = 800, h = 458 }, {})
  w.widget.preferences = w.widget.preferences or {}
  w.widget.preferences.dashboard = { theme_preflight = "user/" .. (opts.theme or "shows"), standby_intro_seen = true }
  for _ = 1, 900 do
    if w.widget.connectionReady and w.widget.built and w.widget.state.fblConnected then break end
    pass()
  end
  run(6)
  w.pace = opts.pace or 1
end

-- No case is over without that having held from its first call to its last.
local function done()
  io.open = w.realOpen
  unsaid, cases = unsaid + w.unsaid, cases + 1
end

local function takeOff()
  Stubs.sensors["Gov"], Stubs.sensors["ARM"] = 2, 1
  run(2)
  Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Curr"] = 4, 50, 41
  run(8)
end

local function land()
  Stubs.sensors["ARM"], Stubs.sensors["Gov"], Stubs.sensors["Thr%"], Stubs.sensors["Curr"] = 0, 0, 0, 0
end

local function down()
  w.linkUp = false
  -- From here on the figures on the page are the last ones.
  if w.widget.connectionReady == true and standing() == "inflight" then w.stale = true end
end
local function up() w.linkUp, w.backAt = true, w.count + 1 end
local function fresh() w.drawn, _G.pagesBuilt = {}, 0 end

local function pages()
  local names = {}
  for name in pairs(w.drawn) do names[#names + 1] = name end
  table.sort(names)
  return string.format("%s, drawn: %s; %d built, ready %s, lost %s", tostring(w.widget.flightMode), table.concat(names, " "),
    _G.pagesBuilt or 0, tostring(w.widget.connectionReady), tostring(w.widget.state.linkLostSeconds))
end

local function only(name)
  for drawn in pairs(w.drawn) do if drawn ~= name then return false end end
  return w.drawn[name] ~= nil
end

local function untilReady(seconds)
  for _ = 1, math.ceil((seconds or 30) * 10 / w.pace) do
    if w.widget.connectionReady == true then return true end
    pass()
  end
  return w.widget.connectionReady == true
end

local function clean(tag)
  local state = w.widget.state
  check(state.linkLostSeconds == nil and state.fuelBeforeLoss == nil, tag .. ": no value is left over",
    tostring(state.linkLostSeconds) .. ", " .. tostring(state.fuelBeforeLoss))
end

-- ---------------------------------------------------------------------------
-- stays, values
-- ---------------------------------------------------------------------------

local function loss(theme, surface, pace, seconds)
  local tag = string.format("%s, %s, calls %.1f s apart, link away %.1f s", theme, surface, pace / 10, seconds)
  world({ theme = theme, surface = surface, pace = pace })
  takeOff()
  local state = w.widget.state
  check(w.page == "inflight" and w.widget.flightMode == "inflight", tag .. ": in flight", pages())
  clean(tag .. ", before the loss")
  local clock, fuel = state.flightSeconds, state.fuel
  fresh()
  down()
  local from, wrong, last = w.count, 0, nil
  if theme ~= "shows" then
    -- Nothing of it is there for a theme that does not ask for it.
    local values = 0
    local function none() if state.linkLostSeconds ~= nil or state.fuelBeforeLoss ~= nil then values = values + 1 end end
    run(seconds, none)
    up()
    for _ = 1, 60 do
      pass()
      none()
    end
    check(values == 0, tag .. ": no values for it", values)
    check(w.drawn.splash ~= nil and w.page == "inflight", tag .. ": the waiting screen, then the page again", pages())
    w.drawn = {}
    land()
    run(15)
    check(w.page == "postflight" and not w.drawn.preflight, tag .. ": the summary behind the landing", pages())
    done()
    return
  end
  run(seconds, function()
    local lost, away = state.linkLostSeconds, (w.count - from) * w.pace / 10
    -- Seen by the first logic tick behind it.
    if lost == nil then
      if away > 0.3 + pace / 5 then wrong = wrong + 1 end
    elseif math.type(lost) ~= "integer" or lost > away or lost < away - 1.3 - pace / 5 or (last and lost < last) then
      wrong = wrong + 1
    end
    last = lost
  end)
  check(wrong == 0 and last ~= nil, tag .. ": the seconds count with the loss", string.format("%d wrong, last %s", wrong, tostring(last)))
  check(state.fuel == 0 and state.fuelBeforeLoss == fuel and fuel > 0, tag .. ": the level from before",
    tostring(state.fuel) .. ", " .. tostring(state.fuelBeforeLoss) .. " of " .. tostring(fuel))
  check(state.flightSeconds > clock + seconds * 0.7 - 0.5, tag .. ": the flight's clock runs on",
    string.format("%.1f to %.1f", clock, state.flightSeconds))
  up()
  local moved = 0
  local function still() if state.linkLostSeconds ~= nil and state.linkLostSeconds > last then moved = moved + 1 end end
  pass()
  last = state.linkLostSeconds or last
  while w.widget.connectionReady ~= true and w.count - from < 600 do
    pass()
    still()
    if w.widget.connectionReady ~= true and state.linkLostSeconds == nil then moved = moved + 1 end
  end
  check(w.widget.connectionReady == true and moved == 0, tag .. ": it stands still from the return until the dashboard is ready", moved)
  clean(tag .. ", ready again")
  run(1)
  check(state.fuel > 0, tag .. ": the level is read again", state.fuel)
  run(2)
  check(only("inflight") and _G.pagesBuilt == 0, tag .. ": the page stands and is not built again", pages())
  run(3)
  w.drawn = {}
  land()
  run(15)
  check(w.page == "postflight" and not w.drawn.preflight, tag .. ": the summary behind the landing", pages())
  clean(tag .. ", landed")
  done()
end

for _, theme in ipairs({ "shows", "plain" }) do
  for _, surface in ipairs({ "full screen", "zone" }) do
    for _, seconds in ipairs({ 0.5, 1, 3, 6 }) do loss(theme, surface, 1, seconds) end
  end
end
for _, pace in ipairs({ 2, 3, 6 }) do
  loss("shows", "full screen", pace, 4.2)
  loss("shows", "zone", pace, 1.4)
end

-- ---------------------------------------------------------------------------
-- inside
-- ---------------------------------------------------------------------------

local places, disarmed = 0, 0
for call = 1, 6 do
  local n, last = 0, false
  while not last do
    local tag = string.format("the link goes in call %d behind look %d", call, n)
    world({ sweep = true })
    takeOff()
    local state = w.widget.state
    for _ = 1, call - 1 do pass() end
    local fuel = state.fuel
    fresh()
    w.looks, w.goneBehind = 0, n
    pass()
    last = n >= w.looks
    w.goneBehind = nil
    down()
    run(2)
    if state.armed ~= true then
      -- Behind this one look the dashboard has read the model as disarmed, with any theme: the flight has ended for it.
      disarmed = disarmed + 1
      -- One call, until the waiting screen is there.
      check(w.unsaid <= 1, tag .. ": read as a disarm, the page goes at once", w.unsaid)
      w.unsaid = 0
      check(state.linkLostSeconds == nil and w.page ~= "inflight", tag .. ": read as a disarm, nothing of a loss", pages())
    else
      check((state.linkLostSeconds == 1 or state.linkLostSeconds == 2) and state.fuelBeforeLoss == fuel, tag .. ": the values are there",
        tostring(state.linkLostSeconds) .. ", " .. tostring(state.fuelBeforeLoss))
      up()
      untilReady()
      run(2)
      check(only("inflight") and _G.pagesBuilt == 0, tag .. ": the page stands", pages())
    end
    places = places + 1
    done()
    n = n + 1
  end
end

check(places > 10 and disarmed <= 2, "inside: at many places, and nearly none is read as a disarm", disarmed .. " of " .. places)

-- ---------------------------------------------------------------------------
-- between
-- ---------------------------------------------------------------------------

do
  -- What a loss sets back or lets run on by itself, and what is no figure.
  local OWN = { fuel = true, previousSessionFuel = true, fuelTelemetrySeen = true, batteryTelemetrySeen = true, rfTelemetrySeen = true,
    flightSeconds = true, totalFlightSeconds = true, linkSeconds = true, linkLostSeconds = true, fuelBeforeLoss = true, packNotFull = true,
    cellsUnclear = true, cellsCounted = true, currentStopped = true, currentReadAt = true, eventGovernor = true, eventEsc = true, tasksDone = true,
    rfConnected = true, fblConnected = true, connectionReady = true, standbyInfoKind = true, writesHeld = true,
    linkRfModeTick = true, linkDiversityTick = true }
  local function figures()
    local out, state = {}, w.widget.state
    for name, value in pairs(state) do if not OWN[name] and type(value) ~= "table" then out[name] = value end end
    for name, value in pairs(state.derived) do out["derived." .. name] = value end
    for name, value in pairs(session().flight.current) do out["record." .. name] = value end
    for name, value in pairs(session().smartfuel or {}) do out["smartfuel." .. name] = value end
    local verdict = state.escStatusCache and state.escStatusCache.verdict or {}
    out["verdict"], out["live verdict"] = verdict.text, verdict.liveText
    return out
  end
  -- What differs from before, new names included.
  local function changes(before)
    local after, list = figures(), {}
    for name, value in pairs(before) do
      if after[name] ~= value then list[#list + 1] = string.format("%s %s, then %s", name, tostring(value), tostring(after[name])) end
    end
    for name, value in pairs(after) do
      if before[name] == nil then list[#list + 1] = string.format("%s nothing, then %s", name, tostring(value)) end
    end
    table.sort(list)
    return table.concat(list, "; ")
  end
  -- Calls until one has read all the sensors.
  local function untilRead()
    for _ = 1, 20 do
      w.reads = {}
      pass()
      if #w.reads > 20 then return end
    end
    check(false, "between: a call that reads the sensors")
  end
  local function back()
    down()
    run(1)
    up()
    untilReady()
    run(2)
  end

  SENSORS["Esc#"], SENSORS["EscF"], SENSORS["RFMD"], SENSORS["ANT"], SENSORS["Alt"] = 0x53, 4, 24, 1, 25
  -- A voltage that both counts of cells below can have.
  SENSORS["RTE#"], SENSORS["BatP"], SENSORS["PID#"], SENSORS["Vbat"] = 3, 2, 2, 26.4
  -- `board`: the fuel level is the flight controller's own, which SmartFuel hands on.
  for _, board in ipairs({ false, true }) do
    world({})
    local state = w.widget.state
    local function settings()
      state.escCurrentLimit, state.linkGeneration = 120, 4
      -- Another count than the sensor's, which counts where the sensor has never answered.
      local config = session().battery_config
      config.batteryCellCount = 7
      if board then
        session().apiVersion, session().smartfuel_config = "12.0.9", session().smartfuel_config or {}
        session().smartfuel_config.smartfuel_mode = 1
      end
    end
    settings()
    takeOff()
    run(6)
    local who = board and "fuel from the board" or "fuel worked out here"
    local smart = session().smartfuel or {}
    check(smart.board == board and (smart.fuel or 0) > 0 and state.derived.esc_status_live ~= nil and state.derived.link_floor == -112
      and state.escLoad ~= nil and state.batteryCellCount == 6, "between, " .. who .. ": everything there is to read is read", changes({}))
    local cut, places, wrong = {}, 0, {}
    for ahead = 0, 9 do
      -- The first read of a call is the runtime's look at the arm state, ahead of all of these.
      local n, ended = 2, 0
      -- A call may read less than the one before: only two in a row without that read end it.
      while ended < 2 do
        untilRead()
        for _ = 1, ahead do pass() end
        settings()
        local before, said = figures(), #w.said
        w.reads, w.goneAt = {}, n
        pass()
        w.goneAt = nil
        if #w.reads < n then
          ended = ended + 1
        else
          local name = w.reads[n]
          ended, places, cut[name] = 0, places + 1, true
          down()
          run(1.5)
          local what = changes(before)
          for i = said + 1, #w.said do what = what .. "; said " .. w.said[i] end
          if what ~= "" or state.linkLostSeconds == nil or state.armed ~= true then
            wrong[#wrong + 1] = string.format("call %d, read %d, %s: %s", ahead, n, name, what)
          end
          up()
          untilReady()
          run(1.5)
        end
        n = n + (ended == 0 and 1 or 0)
      end
    end
    check(#wrong == 0, string.format("between, %s: every figure is the last one at %d places", who, places), wrong[1] and (#wrong .. " wrong, " .. wrong[1]))
    local missed = {}
    for _, name in ipairs({ "Hspd", "RQly", "Tmcu", "EscT", "Vbec", "Thr%", "Curr", "Vbat", "Alt", "Gov", "PID#", "RTE#", "BatP", "ARM", "ARMD",
      "Cel#", "1RSS", "2RSS", "Esc#", "EscF", "RFMD", board and "Bat%" or "Capa" }) do
      if not cut[name] then missed[#missed + 1] = name end
    end
    check(#missed == 0, "between, " .. who .. ": in front of every sensor", table.concat(missed, " "))

    if not board then
      -- A figure read in front of the end counts, in the snapshot too, also where it is a 0. So does an air rate for
      -- which no floor is known: the one of the rate before is not its own.
      untilRead()
      local reads = #w.reads
      run(0.4)
      Stubs.sensors["Thr%"], Stubs.sensors["EscT"], Stubs.sensors["RFMD"] = 0, 51, 25
      w.reads, w.goneAt = {}, reads
      pass()
      w.goneAt = nil
      check(not w.linkUp and state.throttlePercent == 0 and state.derived.throttle_percent == 0 and state.escTemp == 51 and state.derived.esc_temp == 51
        and state.derived.link_packet_rate == "200Hz" and state.derived.link_floor == nil,
        "between: what was read in front of it is taken", string.format("%s, %s, %s, %s, %s", tostring(state.throttlePercent),
          tostring(state.derived.throttle_percent), tostring(state.escTemp), tostring(state.derived.esc_temp),
          tostring(state.derived.link_floor)))
      Stubs.sensors["Thr%"], Stubs.sensors["EscT"], Stubs.sensors["RFMD"] = 50, 48, 24
      back()

      -- A name the snapshot did not have before is not there rather than 0.
      untilRead()
      local names = w.widget._snapshotSources or w.widget.boxSources
      names[#names + 1] = "temp_esc"
      run(0.4)
      state.derived.temp_esc = nil
      w.reads, w.goneAt = {}, reads + 1
      pass()
      w.goneAt = nil
      check(not w.linkUp and w.reads[#w.reads] == "EscT" and state.derived.temp_esc == nil and state.derived["Cel#"] == 6,
        "between: a new name in the snapshot has no 0", string.format("%s, %s", w.reads[#w.reads], tostring(state.derived.temp_esc)))
      names[#names] = nil
      back()
      -- Nor has one of the radio's own extremes that is searched for just then.
      Stubs.sensors["TPWR+"] = 250
      untilRead()
      names = w.widget._snapshotSources or w.widget.boxSources
      names[#names + 1] = "TPWR+"
      run(0.4)
      state.derived["TPWR+"] = nil
      w.reads, w.goneAt = {}, reads + 1
      pass()
      w.goneAt = nil
      local at, value = w.reads[reads + 1], state.derived["TPWR+"]
      back()
      check(at == "TPWR+" and value == nil and state.derived["TPWR+"] == 250, "between: nor one of the radio's extremes",
        string.format("%s, %s, %s", tostring(at), tostring(value), tostring(state.derived["TPWR+"])))
      names[#names] = nil

      -- With the stream there a 0 is a figure like any other.
      Stubs.sensors["Thr%"], Stubs.sensors["EscT"], Stubs.sensors["RTE#"], Stubs.sensors["EscF"] = 0, 0, 0, 0
      run(2)
      check(state.throttlePercent == 0 and state.escTemp == 0 and state.rateProfile == 0 and state.derived.esc_temp == 0
        and state.derived.esc_status_live ~= state.derived.esc_status and session().flight.current.minEscTemp == 0,
        "between: a 0 the flight controller sends is taken", tostring(state.escTemp))
      Stubs.sensors["Tmcu"] = nil
      run(2)
      check(state.derived.Tmcu == nil, "between: a sensor that is gone with the stream there is not kept", tostring(state.derived.Tmcu))
    end
    done()
  end

  -- In-flight tuning reads its own two sensors past the common place: the function the board reports a step of, then its
  -- new value. The stream ends between the two.
  world({})
  takeOff()
  Stubs.sensors["AdjF"], Stubs.sensors["AdjV"] = 13, 51
  local tuning = _G.rfsuite.require("widgets/dashboard/inflight/setup.lua").radio()
  check(tuning.sensor("AdjF") == 13 and tuning.sensor("AdjV") == 51, "between, in-flight tuning: a step is read", tostring(tuning.sensor("AdjV")))
  w.reads, w.goneAt = {}, 2
  local step, value = tuning.sensor("AdjF"), tuning.sensor("AdjV")
  w.goneAt = nil
  check(step == 13 and value == nil, "between, in-flight tuning: no 0 for the value of a step", tostring(value))
  run(1)
  check(tuning.sensor("AdjV") == 0, "between, in-flight tuning: without a link as before", tostring(tuning.sensor("AdjV")))
  done()

  -- On the ground a loss is read as before.
  world({})
  check(w.widget.state.rss1 == -42, "between: on the ground, before the loss", tostring(w.widget.state.rss1))
  down()
  run(1.5)
  check(w.widget.state.rss1 == 0, "between: on the ground a loss is read as before", tostring(w.widget.state.rss1))
  done()
  for _, name in ipairs({ "Esc#", "EscF", "RFMD", "ANT", "Alt" }) do SENSORS[name] = nil end
  SENSORS["RTE#"], SENSORS["BatP"], SENSORS["PID#"], SENSORS["Vbat"] = 1, 1, 1, 24.6
end

-- ---------------------------------------------------------------------------
-- twice
-- ---------------------------------------------------------------------------

for _, between in ipairs({ 0.2, 1, 10 }) do
  local tag = string.format("two losses, %.1f s between them", between)
  world({})
  takeOff()
  local state = w.widget.state
  local fuel = state.fuel
  fresh()
  down()
  run(3)
  up()
  run(between)
  local ready, stood = w.widget.connectionReady, state.linkLostSeconds
  check((ready == true) == (between == 10) and (stood == nil) == (between == 10), tag .. ": the dashboard is ready in between, or not", pages())
  down()
  local first = nil
  run(3, function() first = first or state.linkLostSeconds end)
  if between < 10 then
    check(first == stood and (state.linkLostSeconds or 0) >= (stood or 0) + 2, tag .. ": it counts on",
      string.format("%s, %s, then %s", tostring(stood), tostring(first), tostring(state.linkLostSeconds)))
  else
    check(first == 0 and (state.linkLostSeconds == 2 or state.linkLostSeconds == 3), tag .. ": it counts from 0", tostring(state.linkLostSeconds))
  end
  check(state.fuelBeforeLoss ~= nil and state.fuelBeforeLoss <= fuel and state.fuelBeforeLoss > 0, tag .. ": the level from before", tostring(state.fuelBeforeLoss))
  up()
  untilReady()
  run(8)
  check(only("inflight") and _G.pagesBuilt == 0, tag .. ": the page stands", pages())
  land()
  run(15)
  check(w.page == "postflight", tag .. ": the summary", pages())
  clean(tag)
  done()
end

-- ---------------------------------------------------------------------------
-- for good
-- ---------------------------------------------------------------------------

for _, surface in ipairs({ "full screen", "zone" }) do
  for _, board in ipairs({ 0, 7 }) do
    local tag = string.format("gone for good, %s, then %s", surface, board == 0 and "the same flight controller" or "another one")
    world({ surface = surface })
    takeOff()
    local state = w.widget.state
    local id = session().mcu_id
    fresh()
    down()
    local away = surface == "full screen" and board == 0 and 300 or 45
    run(4)
    -- Landed and switched off without a link: nothing says so.
    land()
    run(away - 4)
    check(only("inflight") and _G.pagesBuilt == 0, tag .. ": the page stands " .. away .. " s later", pages())
    check(state.linkLostSeconds == away - 1 or state.linkLostSeconds == away, tag .. ": the seconds count on", tostring(state.linkLostSeconds))
    w.board = board
    up()
    -- Until the first arm reading of the new connection the model counts as armed, and the page stands.
    for _ = 1, 80 do
      pass()
      if state.linkLostSeconds == nil then break end
    end
    pass()
    check(state.linkLostSeconds == nil and standing() ~= "inflight", tag .. ": the return without an armed model ends it", pages())
    clean(tag)
    run(28)
    check(session().mcu_id ~= nil and (session().mcu_id == id) == (board == 0), tag .. ": it is that one", tostring(session().mcu_id))
    check(w.page == "preflight" or w.page == "postflight", tag .. ": the ground page", pages())
    done()
  end
end

-- ---------------------------------------------------------------------------
-- ends
-- ---------------------------------------------------------------------------

do
  local tag = "landed while the dashboard is not ready yet"
  world({})
  takeOff()
  down()
  run(3)
  up()
  run(0.6)
  check(w.widget.connectionReady ~= true and w.widget.state.linkLostSeconds ~= nil and w.page == "inflight", tag .. ": the page stands", pages())
  land()
  for _ = 1, 20 do
    pass()
    if w.widget.state.armed ~= true then break end
  end
  check(w.widget.state.armed ~= true and (standing() ~= "inflight" or string.match(tostring(lostText()), "^LINK LOST") ~= nil),
    tag .. ": the page says so until it is gone", pages())
  pass()
  check(standing() ~= "inflight", tag .. ": it is gone in the next call", pages())
  clean(tag)
  run(15)
  check(w.page == "postflight", tag .. ": the summary", pages())
  done()
end

for _, case in ipairs({ "another flight controller", "one that gives no id" }) do
  local tag = case .. " comes back armed"
  world({})
  takeOff()
  local id = session().mcu_id
  down()
  run(3)
  if case == "one that gives no id" then w.silent[MSP_UID] = true else w.board = 7 end
  up()
  run(8)
  clean(tag .. ", ready")
  land()
  w.drawn = {}
  run(30)
  check(session().mcu_id ~= id and not w.drawn.postflight, tag .. ": no summary is drawn", pages())
  clean(tag)
  done()
end

for _, case in ipairs({ "refused", "another one" }) do
  -- The arm state is not received any more, so the last reading stands, armed; the flight controller is asked all the same.
  local tag = "no arm state behind the return, " .. case
  world({})
  takeOff()
  down()
  run(3)
  w.noArm = true
  if case == "refused" then w.oldVersion = true else w.board = 7 end
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = nil, nil
  up()
  run(3)
  check(w.page == "inflight" and w.widget.state.linkLostSeconds ~= nil and w.widget.state.armed == true, tag .. ": the page stands", pages())
  w.drawn = {}
  run(12)
  check(w.page ~= "inflight" and w.widget.state.linkLostSeconds == nil, tag .. ": it ends the page", pages())
  if case == "refused" then
    local msp = _G.rfsuite.require("tasks/msp/runtime.lua").getState()
    check(msp.unsupportedApi == true and w.widget.state.armed == true, tag .. ": the version is refused, and the model counts as armed",
      tostring(msp.unsupportedApi) .. " " .. tostring(w.widget.state.armed))
  end
  clean(tag)
  done()
end

do
  -- A theme loaded in the very call in which the loss ends: its files meet nothing of it.
  local tag = "a theme loaded as the loss ends"
  world({})
  takeOff()
  down()
  run(3)
  w.noArm, w.oldVersion = true, true
  Stubs.sensors["ARM"], Stubs.sensors["ARMD"] = nil, nil
  up()
  local loads, met = 0, 0
  _G.pageFileRuns = function()
    local state = w.widget.state
    if w.ends then loads = loads + 1 end
    if w.ends and (state.linkLostSeconds ~= nil or state.fuelBeforeLoss ~= nil) then met = met + 1 end
  end
  local utils = nil
  for i = 1, 60 do
    local name, value = debug.getupvalue(w.widget.background, i)
    if name == nil then break end
    if name == "utils" then utils = value end
  end
  local finish = assert(utils, "utils").endLostLink
  utils.endLostLink = function(...)
    w.ends = true
    return finish(...)
  end
  -- `true`: carried off a telemetry read already, so the load runs in whichever call comes, the one in question too.
  run(12, function() w.widget._themeReloadPending = true end)
  utils.endLostLink = finish
  _G.pageFileRuns = nil
  check(w.ends == true and loads > 0 and met == 0, tag .. ": its files meet nothing of it", loads .. " loads, " .. met)
  clean(tag)
  done()
end

do
  local tag = "a second flight before the id is read"
  world({})
  takeOff()
  down()
  run(1)
  up()
  run(8)
  w.silent[MSP_API_VERSION], w.silent[MSP_UID] = true, true
  land()
  run(6)
  w.silent[MSP_API_VERSION] = nil
  for _ = 1, 400 do
    if w.widget.state.fblConnected then break end
    pass()
  end
  takeOff()
  check(w.widget.flightMode == "inflight" and w.widget.theme == nil and w.page == "splash", tag .. ": no theme is loaded", pages())
  w.drawn = {}
  down()
  run(3)
  check(only("splash"), tag .. ": the waiting screen stands over a loss", pages())
  up()
  run(6)
  w.silent[MSP_UID] = nil
  land()
  run(20)
  clean(tag)
  done()
end

-- ---------------------------------------------------------------------------
-- said
-- ---------------------------------------------------------------------------

for _, surface in ipairs({ "full screen", "zone" }) do
  for _, seconds in ipairs({ 0.5, 3, 40 }) do
    local heard, history = {}, {}
    for _, theme in ipairs({ "plain", "shows" }) do
      world({ theme = theme, surface = surface })
      w.widget.preferences.audio_events = w.widget.preferences.audio_events or {}
      takeOff()
      w.said = {}
      down()
      run(seconds)
      Stubs.sensors["Bat%"] = 9
      up()
      run(20)
      down()
      run(3)
      up()
      run(8)
      land()
      run(20)
      heard[theme] = table.concat(w.said, "\n")
      local kinds = {}
      for _, entry in ipairs(w.widget.state.eventLog or {}) do
        kinds[#kinds + 1] = string.format("%s %s %s %s %s", tostring(entry.kind), tostring(entry.value), tostring(entry.text),
          tostring(entry.level), tostring(entry.time))
      end
      history[theme] = table.concat(kinds, "\n")
      done()
    end
    local tag = string.format("said, %s, link away %.1f s", surface, seconds)
    check(#heard.plain > 0 and heard.plain == heard.shows, tag .. ": the announcements are the same", heard.plain .. "\n--\n" .. heard.shows)
    check(#history.plain > 0 and history.plain == history.shows, tag .. ": the event history is the same", history.plain .. "\n--\n" .. history.shows)
  end
end

-- ---------------------------------------------------------------------------
-- presses
-- ---------------------------------------------------------------------------

-- What a flight with a loss sends and stores, with every press and key tried on the page during it, or none.
local function flight(name)
  world({})
  w.widget.preferences.general = w.widget.preferences.general or {}
  w.widget.preferences.general.preview_inflight_tuning = true
  w.widget.preferences.inflight = { enabled = true }
  -- Two packs and two battery profiles to choose from, so that there is something to press for them.
  w.widget.state.batteryPick.candidates = { { id = "a", name = "A", cap = 2200, targetProfile = 0 }, { id = "b", name = "B", cap = 3300, targetProfile = 1 } }
  local config = session().battery_config or {}
  session().battery_config = config
  for i = 0, 1 do config["batteryCapacity_" .. i] = 2200 + i end
  takeOff()
  local Preferences, Model = _G.rfsuite.require("lib/preferences.lua"), _G.rfsuite.require("lib/model_preferences.lua")
  local stored = 0
  for _, module in ipairs({ Preferences, Model }) do
    for _, key in ipairs({ "save", "saveByMcuId" }) do
      local plain = module[key]
      if type(plain) == "function" then
        module[key] = function(...)
          stored = stored + 1
          return plain(...)
        end
      end
    end
  end
  down()
  run(2)
  w.sent = {}
  local tried, opened = 0, 0
  if name then
    local names = {}
    walk(Stubs.lvgl.trees, function(node) if type(node.press) == "function" and node.name then names[#names + 1] = node.name end end)
    if name == "names" then done() return names end
    walk(Stubs.lvgl.trees, function(node)
      if type(node.press) == "function" and node.name == name then
        tried = tried + 1
        node.press()
      end
    end)
    if type(name) == "number" then
      tried = 1
      pass(name)
    end
    run(1, function() if w.widget._toolHost ~= nil or w.widget.inflightFullscreen == true then opened = opened + 1 end end)
    -- Whatever view it opened: what can be pressed there is pressed as well.
    if w.page ~= "inflight" then
      local presses = {}
      walk(Stubs.lvgl.trees, function(node) if type(node.press) == "function" then presses[#presses + 1] = node.press end end)
      for _, press in ipairs(presses) do pcall(press) end
      run(1, function() if w.widget._toolHost ~= nil or w.widget.inflightFullscreen == true then opened = opened + 1 end end)
    else
      run(1)
    end
  else
    run(2)
  end
  up()
  run(8, function() if w.widget._toolHost ~= nil or w.widget.inflightFullscreen == true then opened = opened + 1 end end)
  land()
  run(12)
  table.sort(w.sent)
  local result = { sent = table.concat(w.sent, " "), stored = stored, tried = tried, opened = opened }
  done()
  return result
end

do
  local control, names = flight(nil), flight("names")
  local listed = " " .. table.concat(names, ", ") .. ","
  for _, name in ipairs({ "run battery_pick 1", "run battery_pick 3", "run battery_profile 2", "run erase_blackbox", "run tool" }) do
    check(string.find(listed, " " .. name .. ",", 1, true) ~= nil, "presses: '" .. name .. "' is there to try", listed)
  end
  check(#control.sent > 0, "presses: something is sent in the flight without any", control.sent)
  names[#names + 1], names[#names + 2], names[#names + 3] = 901, 902, 903
  for _, name in ipairs(names) do
    local got = flight(name)
    check(got.tried > 0 and got.opened == 0, "press '" .. name .. "': neither the tool nor tuning opens", got.opened)
    check(got.sent == control.sent and got.stored == control.stored, "press '" .. name .. "': nothing is sent or stored for it",
      string.format("%s against %s; stored %d, %d", got.sent, control.sent, got.stored, control.stored))
  end
end

-- The dashboard is off screen from the first loss until the second one, a flight later; with another theme by then, or not.
for _, after in ipairs({ "shows", "plain" }) do
  local tag = "two flights off screen, then " .. after
  world({})
  writeTheme("plain")
  onCard = false
  takeOff()
  down()
  run(3)
  w.offScreen = true
  up()
  run(0.6)
  land()
  run(15)
  check(w.widget.connectionReady == true and w.widget.state.armed ~= true and w.widget.theme ~= nil, tag .. ": landed and ready", pages())
  check(standing() ~= "inflight", tag .. ": the old page is gone", standing())
  clean(tag .. ", landed")
  if after == "plain" then
    w.widget.preferences.dashboard = { theme_preflight = "user/plain", standby_intro_seen = true }
    w.widget._themeReloadPending = "preferences"
    local before, module, during = w.widget._showsLostLink, w.widget.theme, "never loaded"
    _G.pageFileRuns = function() during = w.widget._showsLostLink == true and w.widget.theme == module end
    run(2)
    _G.pageFileRuns = nil
    check(w.widget.themePath == "user/plain", tag .. ": it is the theme now", w.widget.themePath)
    check(before == true and during == true and w.widget._showsLostLink ~= true, tag .. ": while it loads, the one before stands with its promise, then neither",
      tostring(during))
  end
  takeOff()
  local fuel = w.widget.state.fuel
  check(w.widget.flightMode == "inflight", tag .. ": it flies again", pages())
  down()
  run(1)
  local clock = w.widget.state.flightSeconds
  run(2)
  local lost = w.widget.state.linkLostSeconds
  check((w.widget.state.flightSeconds > clock) == (after == "shows"), tag .. ": the clock runs on for the theme that asks for it, and stands for any other",
    string.format("%.1f, %.1f", clock, w.widget.state.flightSeconds))
  if after == "shows" then
    check((lost == 2 or lost == 3) and w.widget.state.fuelBeforeLoss == fuel, tag .. ": the second loss is noted", tostring(lost))
  end
  w.offScreen = nil
  fresh()
  run(2)
  if after == "shows" then
    check(only("inflight") and string.match(tostring(lostText()), "^LINK LOST [45]$") ~= nil, tag .. ": its page is there, and says so", lostText())
  else
    check(only("splash"), tag .. ": the waiting screen", pages())
    clean(tag)
  end
  done()
end

do
  local tag = "the end off screen"
  world({})
  takeOff()
  down()
  run(3)
  w.offScreen = true
  up()
  run(0.6)
  land()
  for _ = 1, 100 do
    pass()
    if w.widget.state.armed ~= true then break end
  end
  check(w.widget.state.armed ~= true and w.widget.connectionReady ~= true and standing() ~= "inflight"
    or string.match(tostring(lostText()), "^LINK LOST") ~= nil, tag .. ": the page is gone, or says so", lostText())
  pass()
  check(standing() ~= "inflight", tag .. ": it is gone in the next call", pages())
  clean(tag)
  w.offScreen = nil
  run(12)
  check(w.page == "postflight", tag .. ": the summary", pages())
  done()
end

-- ---------------------------------------------------------------------------
-- views, new page, off screen, not asked
-- ---------------------------------------------------------------------------

-- A view with readings has no sign of the loss: it closes with it and does not open during it. `detail_battery` is the
-- widget's own page, `alarm` a view that opens by its condition, the quick menu one without readings of a flight.
for _, case in ipairs({ "glance", "detail_battery" }) do
  local tag = "the view " .. case
  world({})
  takeOff()
  local Views = _G.rfsuite.require("widgets/dashboard/views.lua")
  Views.navigate(w.widget, "openView:" .. case)
  run(2)
  check(Views.top(w.widget) == case and w.page == case, tag .. ": it opens in flight", pages())
  fresh()
  down()
  run(2)
  check(Views.top(w.widget) == nil and w.page == "inflight" and string.match(tostring(lostText()), "^LINK LOST") ~= nil,
    tag .. ": it closes with the loss, and the page is there and says so", pages())
  Views.navigate(w.widget, "openView:" .. case)
  run(1)
  check(Views.top(w.widget) == nil and w.page == "inflight", tag .. ": it does not open during the loss", pages())
  Views.navigate(w.widget, "openView:menu")
  run(1)
  check(Views.top(w.widget) == "menu", tag .. ": the quick menu does", pages())
  Views.navigate(w.widget, "openView:" .. case)
  run(1)
  check(Views.top(w.widget) == "menu", tag .. ": nor over the menu", pages())
  Views.navigate(w.widget, "closeView")
  run(1)
  check(w.page == "inflight", tag .. ": the menu closed, the page is there again", pages())
  up()
  run(0.5)
  Views.navigate(w.widget, "openView:" .. case)
  check(w.widget.connectionReady ~= true and Views.top(w.widget) == nil, tag .. ": nor before the dashboard is ready", pages())
  untilReady()
  run(1)
  Views.navigate(w.widget, "openView:" .. case)
  run(2)
  check(Views.top(w.widget) == case and w.page == case, tag .. ": it opens again behind that", pages())
  done()
end

for _, surface in ipairs({ "full screen", "zone" }) do
  local tag = "a view that opens itself, " .. surface
  world({ surface = surface })
  takeOff()
  _G.alarm = true
  run(2)
  check(w.page == "alarm", tag .. ": it is there while its condition holds", pages())
  fresh()
  down()
  run(2)
  check(w.page == "inflight" and string.match(tostring(lostText()), "^LINK LOST") ~= nil, tag .. ": the page takes its place with the loss", pages())
  _G.alarm = nil
  run(1)
  _G.alarm = true
  run(1)
  check(w.page == "inflight", tag .. ": a condition that rises during the loss opens nothing", pages())
  up()
  untilReady()
  run(2)
  check(w.page == "alarm", tag .. ": it is back once the dashboard is ready", pages())
  _G.alarm = nil
  run(2)
  check(w.page == "inflight" and lostText() == "LINK", tag .. ": and goes with its condition", pages())
  done()
end

do
  -- A theme that says it, and leaves full screen to the quick menu.
  local tag = "a theme without a full screen of its own"
  world({ theme = "small" })
  takeOff()
  w.drawn = {}
  down()
  run(2)
  check(w.page == "splash" and w.widget.state.linkLostSeconds ~= nil, tag .. ": the waiting screen at full screen", pages())
  w.event = nil
  run(2)
  check(w.page == "inflight" and string.match(tostring(lostText()), "^LINK LOST") ~= nil, tag .. ": its page in the zone", pages())
  up()
  untilReady()
  run(1)
  check(w.page == "inflight" and lostText() == "LINK", tag .. ": and behind the return", pages())
  done()
end

for _, theme in ipairs({ "shows", "plain" }) do
  local tag = theme .. ", from one surface to the other during the loss"
  world({ theme = theme })
  takeOff()
  down()
  run(2)
  w.drawn = {}
  w.event = nil
  run(2)
  w.event = 0
  run(2)
  check(only(theme == "shows" and "inflight" or "splash"), tag .. ": the same page on both", pages())
  done()
end

do
  local tag = "the theme loaded anew during the loss"
  world({})
  takeOff()
  down()
  run(2)
  fresh()
  put(USER .. "shows/inflight.lua", (string.gsub(string.format(PAGE, "inflight"), "LINK LOST ", "LINK LOST again ")))
  onCard = false
  -- As a changed setting has it loaded.
  w.widget._themeReloadPending = "preferences"
  run(2)
  check(only("inflight") and _G.pagesBuilt == 1 and string.match(tostring(lostText()), "^LINK LOST again"), tag .. ": its page is built once", pages())
  done()
end

for _, theme in ipairs({ "shows", "plain" }) do
  local tag = theme .. ", the loss off screen"
  world({ theme = theme })
  takeOff()
  w.offScreen = true
  down()
  run(3)
  w.offScreen = nil
  fresh()
  run(2)
  check(only(theme == "shows" and "inflight" or "splash"), tag .. ": the right page once it is back on screen", pages())
  local lost = w.widget.state.linkLostSeconds
  check(theme == "shows" and (lost == 4 or lost == 5) or theme == "plain" and lost == nil, tag .. ": the seconds of the whole loss", tostring(lost))
  done()
end

for _, theme in ipairs({ "boxes", "broken" }) do
  local tag = theme == "boxes" and "a theme made of boxes" or "a theme that does not load"
  world({ theme = theme })
  takeOff()
  check(w.widget.flightMode == "inflight" and w.widget.built == true and w.page ~= "splash", tag .. ": it flies", pages())
  run(1)
  fresh()
  down()
  run(3)
  check(w.page == "splash", tag .. ": the waiting screen", pages())
  clean(tag)
  done()
end

-- ---------------------------------------------------------------------------
-- stopped
-- ---------------------------------------------------------------------------

-- One pass, stopped once behind `at` instructions as the radio stops it; answers how many it took. The widget's entry
-- point then rests for 1.2 s (src/widgets/rfsuite/main.lua).
local function stopped(at)
  local n, hit = 0, false
  collectgarbage("stop")
  debug.sethook(function()
    -- Only the suite's own: what stands in for the firmware here is no Lua on a radio.
    if not string.find(debug.getinfo(2, "S").source, "/src/rfsuite/", 1, true) then return end
    n = n + 1
    if n == at then
      hit = true
      error("CPU limit", 0)
    end
  end, "", 1)
  local ok, err = pcall(pass)
  debug.sethook()
  collectgarbage("restart")
  if not ok then
    if not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
    -- As the entry point leaves the widget behind a stop.
    w.widget._job, w.widget.built = nil, false
    watch()
  end
  if hit then for _ = 1, 12 do Stubs.tick() end end
  return n
end

-- In flight with the link gone, or back behind 2 s, and the calls until the dashboard's gate turns: as many as `calls`, or
-- all of them and how many there were.
local function toTheEdge(moment, calls)
  world({ sweep = true })
  takeOff()
  fresh()
  local fuel = w.widget.state.fuel
  down()
  if moment == "return" then
    run(2)
    up()
  end
  local ready, n = w.widget.connectionReady, 0
  while calls == nil or n < calls do
    pass()
    n = n + 1
    if w.widget.connectionReady ~= ready then break end
    if n > 400 then error("the gate never turned") end
  end
  return n, fuel
end

for _, moment in ipairs({ "loss", "return" }) do
  local edge = toTheEdge(moment)
  done()
  -- The call in which the gate turns, and the one behind it.
  for call = edge, edge + 1 do
    toTheEdge(moment, call - 1)
    local long = stopped(math.huge)
    done()
    local places, splashes, bad, ends = 0, 0, 0, 0
    for at = 60, long, math.max(11, long // 12) do
      local _, fuel = toTheEdge(moment, call - 1)
      stopped(at)
      run(2)
      if moment == "loss" then
        if w.widget.state.linkLostSeconds == nil or w.widget.state.fuelBeforeLoss ~= fuel then bad = bad + 1 end
        up()
      end
      untilReady()
      run(3)
      if w.drawn.splash or w.drawn.standby then splashes = splashes + 1 end
      if w.widget.state.linkLostSeconds ~= nil or w.page ~= "inflight" then ends = ends + 1 end
      places = places + 1
      done()
    end
    local tag = string.format("stopped in the %s, call %d of %d instructions", moment, call - edge + 1, long)
    check(places > 10, tag .. ": at many places", places)
    check(splashes == 0, tag .. ": the waiting screen is never drawn", splashes .. " of " .. places)
    if moment == "loss" then check(bad == 0, tag .. ": the values are there behind it", bad .. " of " .. places) end
    check(ends == 0, tag .. ": it ends as ever", ends .. " of " .. places)
  end
end

-- The end behind a disarm with the dashboard not ready: a stop in the call that reads it or in one of the next three.
do
  local function toTheDisarm(calls)
    world({ sweep = true })
    takeOff()
    down()
    run(3)
    up()
    run(0.6)
    land()
    local n = 0
    while calls == nil and w.widget.state.armed == true or calls and n < calls do
      pass()
      n = n + 1
      if n > 100 then error("the disarm is never read") end
    end
    return n
  end
  local read = toTheDisarm()
  done()
  for call = read, read + 3 do
    toTheDisarm(call - 1)
    local long = stopped(math.huge)
    done()
    local places, left, wrong = 0, 0, 0
    for at = 1, long, math.max(11, long // 12) do
      toTheDisarm(call - 1)
      stopped(at)
      for _ = 1, 6 do pass() end
      if standing() == "inflight" then left = left + 1 end
      run(15)
      if w.page ~= "postflight" or w.widget.state.linkLostSeconds ~= nil or w.widget.state.fuelBeforeLoss ~= nil
        or w.widget._lostLinkOver ~= nil then wrong = wrong + 1 end
      places = places + 1
      done()
    end
    local tag = string.format("stopped behind the landing, call %d of %d instructions", call - read, long)
    check(places > 10 and left == 0, tag .. ": the page goes", left .. " of " .. places)
    check(wrong == 0, tag .. ": the summary comes, and nothing is left over", wrong .. " of " .. places)
  end
end

do
  -- The end off screen, stopped at many places; whoever comes back to that screen finds the page with its sign, or none.
  local function toTheEnd(calls)
    world({ sweep = true })
    takeOff()
    down()
    run(3)
    up()
    run(0.6)
    w.offScreen = true
    land()
    local n = 0
    while calls == nil and w.widget.state.armed == true or calls and n < calls do
      pass()
      n = n + 1
      if n > 100 then error("the disarm is never read") end
    end
    return n
  end
  local calls = toTheEnd()
  done()
  toTheEnd(calls - 1)
  local long = stopped(math.huge)
  done()
  local places, silent, left = 0, 0, 0
  -- What a theme's `sources` would meet is what its module meets while it runs.
  _G.pageFileRuns = function() if w.widget.state.linkLostSeconds ~= nil or w.widget.state.fuelBeforeLoss ~= nil then left = left + 1 end end
  for at = 1, long, math.max(11, long // 14) do
    toTheEnd(calls - 1)
    stopped(at)
    if standing() == "inflight" and not string.match(tostring(lostText()), "^LINK LOST") then silent = silent + 1 end
    for _ = 1, 3 do pass() end
    w.offScreen = nil
    pass()
    if standing() == "inflight" or w.widget._lostLinkOver ~= nil or w.widget.state.linkLostSeconds ~= nil then left = left + 1 end
    places = places + 1
    done()
  end
  _G.pageFileRuns = nil
  check(places > 10 and silent == 0, "off screen, stopped at the end: the page says so until it is gone", silent .. " of " .. places)
  check(left == 0, "off screen, stopped at the end: it is gone in the first call on screen", left .. " of " .. places)
end

do
  -- Stopped in the loss, and the link is back behind the rest.
  local edge = toTheEdge("loss")
  done()
  toTheEdge("loss", edge - 1)
  local long = stopped(math.huge)
  done()
  local places, wrong = 0, 0
  for at = 1, long, math.max(11, long // 14) do
    toTheEdge("loss", edge - 1)
    stopped(at)
    up()
    -- The runtime works the loss off only now where it was stopped ahead of that, and the gate shuts for it then.
    run(1)
    local ready = untilReady()
    run(3)
    if not ready or shown() ~= "inflight" or w.widget.state.linkLostSeconds ~= nil or w.widget.state.fuelBeforeLoss ~= nil then wrong = wrong + 1 end
    places = places + 1
    done()
  end
  check(places > 10 and wrong == 0, "stopped in the loss, and the link back at once: nothing is left over", wrong .. " of " .. places)
end

do
  -- Stopped in the return, and the link goes again in the rest behind it: a loss of its own once the dashboard was ready.
  local edge = toTheEdge("return")
  done()
  toTheEdge("return", edge - 1)
  local long = stopped(math.huge)
  done()
  local places, ready, wrong = 0, 0, 0
  for at = 60, long, math.max(11, long // 12) do
    toTheEdge("return", edge - 1)
    stopped(at)
    local open, before = w.widget.connectionReady == true, w.widget.state.linkLostSeconds
    down()
    local first = nil
    run(1, function() first = first or w.widget.state.linkLostSeconds end)
    places, ready = places + 1, ready + (open and 1 or 0)
    if first ~= (open and 0 or before) then wrong = wrong + 1 end
    done()
  end
  check(places > 10 and ready > 0 and ready < places, "stopped, and lost again: at places on both sides of the opening", ready .. " of " .. places)
  check(wrong == 0, "stopped, and lost again: it counts from 0 behind the opening, and on before it", wrong .. " of " .. places)
end

-- ---------------------------------------------------------------------------
-- stopped, every instruction
-- ---------------------------------------------------------------------------

-- The sweeps above take one place in many, and the order of two assignments is a few instructions wide. So the functions
-- that note, end and forget a loss, and take its page away, are stopped at every one of theirs.
do
  local OURS, starts = { followLostLink = true, endLostLink = true, forgetLostLink = true, dropLostPage = true }, {}
  local n, found = 0, 0
  for line in io.lines(ROOT .. "/src/rfsuite/widgets/dashboard/runtime.lua") do
    n = n + 1
    if OURS[string.match(line, "^function utils%.(%w+)%(") or ""] then starts[n], found = true, found + 1 end
  end
  check(found == 4, "every instruction: the functions are there", found)

  -- One pass, stopped at the `at`-th of their instructions; answers how many there were.
  local function stoppedInside(at)
    local count = 0
    debug.sethook(function()
      local info = debug.getinfo(2, "S")
      if not starts[info.linedefined] or not string.find(info.source, "/dashboard/runtime.lua", 1, true) then return end
      count = count + 1
      if count == at then error("CPU limit", 0) end
    end, "", 1)
    local ok, err = pcall(pass)
    debug.sethook()
    if not ok then
      if not string.find(tostring(err), "CPU limit", 1, true) then error(err, 0) end
      w.widget._job, w.widget.built = nil, false
      watch()
      for _ = 1, 12 do Stubs.tick() end
    end
    return count
  end

  -- `prepare` flies to the call in question, or without `calls` finds out which one it is; `judge` flies on.
  local function every(tag, prepare, judge)
    local calls = prepare()
    done()
    prepare(calls - 1)
    local long = stoppedInside(math.huge)
    done()
    local wrong, where = 0, nil
    for at = 1, long do
      prepare(calls - 1)
      stoppedInside(at)
      if judge() ~= true or w.widget.state.linkLostSeconds ~= nil or w.widget.state.fuelBeforeLoss ~= nil or w.unsaid > 0 then
        wrong, where = wrong + 1, where or at
      end
      done()
    end
    check(long > 10 and wrong == 0, "every instruction, " .. tag, string.format("%d of %d, first %s", wrong, long, tostring(where)))
  end

  local function flyAndLose()
    world({ sweep = true })
    takeOff()
    fresh()
    down()
  end
  local function calls(count, over)
    local n = 0
    while count and n < count or not count and not over() do
      pass()
      n = n + 1
      if n > 400 then error("it never comes") end
    end
    return n
  end

  every("the loss is noted, and the link is back at once", function(count)
    flyAndLose()
    return calls(count, function() return w.widget.connectionReady ~= true end)
  end, function()
    up()
    run(1)
    local ready = untilReady()
    run(3)
    return ready and shown() == "inflight"
  end)
  every("the dashboard is ready again", function(count)
    flyAndLose()
    run(2)
    up()
    return calls(count, function() return w.widget.connectionReady == true end)
  end, function()
    run(3)
    return shown() == "inflight"
  end)
  for _, off in ipairs({ false, true }) do
    every("the page goes behind a landing" .. (off and ", off screen" or ""), function(count)
      flyAndLose()
      run(3)
      up()
      run(0.6)
      land()
      w.offScreen = off or nil
      -- The call behind the one that reads the disarm.
      local ended = false
      return calls(count, function()
        local before = ended
        ended = w.widget.state.armed ~= true
        return before
      end)
    end, function()
      w.offScreen = nil
      watch()
      run(2)
      return standing() ~= "inflight" and w.widget._lostLinkOver == nil
    end)
  end
end

-- ---------------------------------------------------------------------------
-- checker
-- ---------------------------------------------------------------------------

-- The theme checker (bin/themes/validate.lua) on themes that say they show a lost link.
do
  Stubs.clearCard()
  Stubs.install(ROOT)
  local STATIC = 'return { build = function(zone, state) return { { type = "label", x = 0, y = 0, text = function() return (state.fuel or 0) .. "" end } } end }'
  local GETTER = 'return { build = function(zone, state) return { { type = "label", x = 0, y = 0, '
    .. 'text = function() return state.linkLostSeconds and "LOST" or "" end } } end }'
  local BUILT = 'return { %s build = function(zone, state) return { { type = "label", x = 0, y = 0, '
    .. 'text = state.linkLostSeconds and "LOST" or "HERE" } } end }'
  local HIDDEN = 'return { build = function(zone, state) return { { type = "rectangle", x = 0, y = 0, w = 9, h = 9, visible = function() return false end, '
    .. 'children = { { type = "label", x = 0, y = 0, text = function() return state.linkLostSeconds and "LOST" or "" end } } } } end }'
  local SURFACES = 'return { build = function(zone, state, ctx) if ctx then return { { type = "label", x = 0, y = 0, text = "full" } } end '
    .. 'return { { type = "label", x = 0, y = 0, color = function() return state.linkLostSeconds and 1 or 2 end } } end }'
  local RAISES = 'return { build = function(zone, state) return { { type = "label", x = 0, y = 0, '
    .. 'text = function() return state.linkLostSeconds and nil + 1 or "" end } } end }'
  local cases = {
    { "by a function", GETTER, "linkLost = true", nil },
    { "by a function, full screen as well", GETTER, 'linkLost = true, fullscreen = "theme"', nil },
    { "by a function, beside a figure that follows the connection", string.gsub(GETTER, 'and "LOST" or ""', 'and "LINK LOST" or state.rfConnected and "LIVE" or "AWAY"'),
      "linkLost = true", nil },
    { "at 0 by the connection alone", string.gsub(GETTER, "state%.linkLostSeconds and", "((state.linkLostSeconds or 0) > 0 or not state.rfConnected) and"),
      "linkLost = true", "would pass for current ones" },
    { "whenever the link is down as well", string.gsub(GETTER, "state%.linkLostSeconds and", "(state.linkLostSeconds or not state.rfConnected) and"),
      "linkLost = true", nil },
    { "not in the first second behind the return", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and state.linkSeconds ~= 0 and"),
      "linkLost = true", "would pass for current ones" },
    { "not while the link's time from before stands", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and (state.linkSeconds or 0) < 90 and"),
      "linkLost = true", "would pass for current ones" },
    { "not at all", STATIC, "linkLost = true", "would pass for current ones" },
    { "not at all, and does not say so", STATIC, "", nil },
    { "only when it is built", string.format(BUILT, ""), "linkLost = true", "only when it is built" },
    { "only when it is built, with a key that changes",
      string.format(BUILT, "renderKey = function(zone, state) return state.linkLostSeconds and 1 or 0 end,"), "linkLost = true", "only when it is built" },
    { "but not when it is built during the loss", string.gsub(GETTER, "return { { type", "if state.linkLostSeconds then return { } end return { { type"),
      "linkLost = true", nil },
    { "not once the link is back", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and not state.rfConnected and"), "linkLost = true",
      "would pass for current ones" },
    { "but only once the dashboard says that it is not ready", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and not state.connectionReady and"),
      "linkLost = true", "would pass for current ones" },
    { "but not in the call that notes it", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and not (state.connectionReady and state.fuelTelemetrySeen) and"),
      "linkLost = true", "would pass for current ones" },
    { "but not in the call that notes it, with no fuel read yet", string.gsub(GETTER, "state%.linkLostSeconds and",
      "state.linkLostSeconds and not (state.connectionReady and not state.fuelTelemetrySeen and state.fuel == 0) and"), "linkLost = true", "would pass for current ones" },
    { "until the fuel is read again", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and not state.fuelTelemetrySeen and"),
      "linkLost = true", "would pass for current ones" },
    { "only with a fuel level", string.gsub(GETTER, "state%.linkLostSeconds and", "state.linkLostSeconds and state.fuelBeforeLoss and"), "linkLost = true",
      "would pass for current ones" },
    { "by a function, and forgets it when it is built during the loss", string.gsub(string.gsub(GETTER, "return { { type",
      "local before = state.linkLostSeconds == nil return { { type"), "state%.linkLostSeconds and", "before and state.linkLostSeconds and"),
      "linkLost = true", "a page built while the link is lost does not show it" },
    { "by a key that raises", string.gsub(GETTER, "return { build", "return { renderKey = function(zone, state) return state.linkLostSeconds and nil + 1 end, build"),
      "linkLost = true", "raised while the link is lost" },
    { "in a node that is hidden", HIDDEN, "linkLost = true", "would pass for current ones" },
    { "in the zone, not at full screen", SURFACES, 'linkLost = true, fullscreen = "theme"', "fullscreen: the page is the same" },
    { "in the zone alone, where it takes no full screen", SURFACES, "linkLost = true", nil },
    { "and raises", RAISES, "linkLost = true", "raised while the link is lost" },
    { "with boxes", BOXES, "linkLost = true", "has no build()" },
    { "from the first second on, not at 0", string.gsub(GETTER, "state%.linkLostSeconds and", "(state.linkLostSeconds or 0) > 0 and"), "linkLost = true",
      "would pass for current ones" },
    { "by a function, and does not build then", string.gsub(GETTER, "return { { type", "local _ = state.linkLostSeconds and nil + 1 return { { type"),
      "linkLost = true", "raised while the link is lost" },
    { "by another word", GETTER, 'linkLost = "yes"', "is not true" },
  }
  for i, case in ipairs(cases) do
    put(USER .. "case" .. i .. "/inflight.lua", case[2])
    put(USER .. "case" .. i .. "/init.lua", 'return { name = "Case", preflight = "inflight.lua", inflight = "inflight.lua", '
      .. 'postflight = "inflight.lua", ' .. case[3] .. " }")
    local folder = Stubs.cardRoot .. string.sub(USER, #"/SCRIPTS" + 1) .. "case" .. i
    local pipe = assert(io.popen(string.format('"%s" "%s/bin/themes/validate.lua" "%s" 2>&1', arg[-1] or "lua5.3", ROOT, folder)))
    local text = pipe:read("a")
    pipe:close()
    local green = string.find(text, "\nGREEN", 1, true) ~= nil
    local _, reds = string.gsub(text, "RED: ", "")
    check(case[4] == nil and green or case[4] ~= nil and not green and reds == 1 and string.find(text, case[4], 1, true) ~= nil,
      "checker: a theme that shows it " .. case[1] .. (case[4] and " is refused" or " is taken"), text)
  end
end

check(cases > 100 and unsaid == 0, "in no call of any case did the in-flight page stand with figures from before the loss and not say so",
  unsaid .. " calls in " .. cases .. " cases")

Stubs.releaseCard()
print(string.format("%d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
