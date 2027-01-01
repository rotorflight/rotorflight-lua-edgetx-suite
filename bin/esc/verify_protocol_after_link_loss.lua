-- ESC Throttle and ESC Telemetry write the position in their protocol list, so the list has to be the one of the flight
-- controller the values were read from, also while the link is away and its API version is not known. The real dashboard, tool,
-- pages, queue and save pipeline on the scripted flight controller of bin/msp/board_world.lua, with MSP API 12.09 and 12.10:
--   while the link is away, with a change on the page: the same entries, the same one shown, the same rows
--   an entry picked before, during and behind the loss, and in a list window that was open before it: its own number is saved
--   without a change on the page nothing is taken, and the row goes on showing what it showed
--   another flight controller comes back: its id closes the page; without one Save is refused. Nothing picked for the first
--   one reaches it
--   a read whose end was stopped, and is made good without a link: the list of the flight controller that answered
-- Offline, from the repository root:
--   lua5.3 bin/esc/verify_protocol_after_link_loss.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("ESC protocol after a link loss")

local API_VERSION = 1
local REPLY = { ["12.09"] = { 0, 12, 9 }, ["12.10"] = { 0, 12, 10 } }
local OTHER = { ["12.09"] = "12.10", ["12.10"] = "12.09" }

-- The protocols in the order of the firmware's enums: the number of an entry is its place, from 0.
local THROTTLE = { "PWM", "ONESHOT125", "ONESHOT42", "MULTISHOT", "BRUSHED", "DSHOT150", "DSHOT300", "DSHOT600", "PROSHOT", "CASTLE" }
local TELEMETRY = { "NONE", "BLHELI32", "HOBBYWING V4", "HOBBYWING V5", "SCORPION", "KONTRONIK", "OMP", "ZTW", "APD", "OPENYGE",
  "FLYROTOR", "GRAUPNER", "XDFLY", "FrSky F.BUS" }
local function with(head, ...)
  local list = { table.unpack(head) }
  for _, label in ipairs({ ... }) do list[#list + 1] = label end
  return list
end

local PAGES = {
  { id = "setup_esc_motors_throttle_page", api = "motor_config", key = "motor_pwm_protocol", other = "maxthrottle", stored = 10,
    list = { ["12.09"] = with(THROTTLE, "DISABLED"), ["12.10"] = with(THROTTLE, "SRXL2", "DISABLED") },
    picks = { "DISABLED", "CASTLE" } },
  { id = "setup_esc_motors_telemetry_page", api = "esc_sensor_config", key = "protocol", other = "voltage_correction", stored = 1,
    list = { ["12.09"] = with(TELEMETRY, "RECORD"), ["12.10"] = with(TELEMETRY, "SRXL2", "RECORD", "GOOSKY") },
    picks = { "RECORD", "FrSky F.BUS" } },
}

local function numberOf(list, label)
  for i, name in ipairs(list) do if name == label then return i - 1 end end
end

local function walk(nodes, visit)
  for _, node in ipairs(nodes) do
    visit(node)
    if type(node.children) == "table" then walk(node.children, visit) end
  end
end

-- What the page has drawn last: the protocol control and how many controls there are.
local function drawn()
  local control, count
  count = 0
  walk(w.built, function(node)
    if node.type == "choice" then control = control or node end
    if node.set then count = count + 1 end
  end)
  return assert(control, "no protocol list"), count
end

local function redraw(ui)
  w.built = nil
  ui.runtime.requestRebuild()
  assert(run(20, function() return w.built ~= nil end), "not drawn again")
end

-- The page on a flight controller with this API version, which holds the protocol number `stored`.
local function open(page, version, stored)
  local Api
  newWorld(false, function(replies)
    replies[API_VERSION] = REPLY[version]
    Api = assert(loadfile(API_DIR .. "/" .. page.api .. ".lua"))()
    if stored then
      local reply = { table.unpack(replies[Api.command]) }
      reply[page.stored] = stored
      replies[Api.command] = reply
    end
  end)
  reopenPage(page.id, true)
  local build = w.page.build
  w.page.build = function(ctx) local result = build(ctx) w.built = ctx.children return result end
  local ui = find(w.page.onSave, "ui")
  redraw(ui)
  return ui, Api
end

local function change(page, ui)
  ui.config[page.other] = ui.config[page.other] + 1
  ui.dirty = true
  run(3)
end

local function unknownVersion() return tostring(_G.rfsuite.session.apiVersion) == "0" end

local function loseLink(ui)
  w.linkDown = true
  w.forget()
  assert(run(60, unknownVersion), "the version is still known")
  if pageOpen() then redraw(ui) end
end

local function pick(label, control)
  control = control or drawn()
  for i, name in ipairs(control.values) do
    if name == label then control.set(i) return true end
  end
  return false
end

local function written(board, from, Api) return bytes(board, from, Api.writeCommand) end

for _, version in ipairs({ "12.09", "12.10" }) do
  for _, page in ipairs(PAGES) do
    local list, label = page.list[version], version .. " " .. page.id
    local last = numberOf(list, page.picks[1])

    -- What is shown, for the two numbers that a shorter list gives another name or none.
    for _, stored in ipairs({ last, numberOf(list, page.picks[1] == "DISABLED" and "CASTLE" or "XDFLY") }) do
      local ui = open(page, version, stored)
      local control, rows = drawn()
      check(table.concat(control.values, ",") == table.concat(list, ","), label .. ": the list of its flight controller",
        table.concat(control.values, ","))
      check(control.values[control.get()] == list[stored + 1], label .. ": number " .. stored .. " is shown as " .. list[stored + 1],
        control.values[control.get()])
      change(page, ui)
      loseLink(ui)
      check(samePage(), label .. ": the page stays up without a link (control)")
      local away, rowsAway = drawn()
      check(table.concat(away.values, ",") == table.concat(list, ","), label .. ": the same list while the link is away",
        table.concat(away.values, ","))
      check(away.values[away.get()] == list[stored + 1], label .. ": number " .. stored .. " still shown as " .. list[stored + 1],
        away.values[away.get()])
      check(rowsAway == rows, label .. ": the same rows while the link is away", rows .. " -> " .. rowsAway)
    end

    for _, name in ipairs(page.picks) do
      for _, moment in ipairs({ "before", "during", "behind", "in a window open since before" }) do
        local ui, Api = open(page, version)
        local what = label .. ", " .. name .. " picked " .. moment .. " the loss"
        local record = Api.parse(FC.replies[Api.command])
        change(page, ui)
        record[page.other], record[page.key] = record[page.other] + 1, numberOf(list, name)
        local taken
        if moment == "before" then taken = pick(name) run(3) end
        local window = drawn() -- LVGL keeps the control of an open list window, whatever is drawn behind it
        loseLink(ui)
        if moment == "during" then taken = pick(name) end
        if moment == "in a window open since before" then taken = pick(name, window) end
        back("A")
        run(200)
        if moment == "behind" then redraw(ui) taken = pick(name) end
        check(taken == true, what .. ": the entry is offered")
        check(samePage(), what .. ": the page is still up (control)")
        local from = w.cycle
        save()
        local result = outcome()
        check(result and result.saved == true, what .. ": saved", result and result.reason)
        check(written("A", from, Api) == table.concat(Api.buildWritePayload(record), ","), what .. ": its own number is written",
          tostring(written("A", from, Api)) .. " instead of " .. table.concat(Api.buildWritePayload(record), ","))
      end
    end

    -- Nothing changed on the page: what stands there is given up with the link, and no pick is taken.
    do
      local ui = open(page, version)
      local control, before = drawn(), ui.config[page.key]
      local shown = control.values[control.get()]
      w.linkDown = true
      w.forget()
      assert(run(60, unknownVersion), "the version is still known")
      check(pick(page.picks[1], control) and shown ~= page.picks[1], label .. ": another entry is pressed on an unchanged page (control)")
      check(ui.config[page.key] == before and ui.dirty ~= true, label .. ": without a link it is not taken", ui.config[page.key])
      check(control.values[control.get()] == shown, label .. ": and the row does not show it", control.values[control.get()])
    end

    -- Another flight controller, with the other API version. Its id begins the connection anew, which closes the page.
    do
      local ui, Api = open(page, version)
      change(page, ui)
      loseLink(ui)
      pick(page.picks[1])
      local from = w.cycle
      FC.replies[API_VERSION] = REPLY[OTHER[version]]
      back("B")
      run(200)
      check(not samePage(), label .. ": on another one the page is closed")
      check(written("B", from, Api) == nil, label .. ": and nothing is written to it", written("B", from, Api))
    end

    -- The same, and it never gives its id: the page stays up.
    do
      local ui, Api = open(page, version)
      change(page, ui)
      loseLink(ui)
      pick(page.picks[1])
      local from = w.cycle
      FC.replies[API_VERSION] = REPLY[OTHER[version]]
      back("B")
      w.mute[UID] = true
      run(200)
      check(tostring(_G.rfsuite.session.apiVersion) == OTHER[version], label .. ": the other one is on the link (control)",
        _G.rfsuite.session.apiVersion)
      check(samePage(), label .. ": without an id the page is still up (control)")
      save()
      run(80)
      local text = find(hidden("checkPageSaveReady"), "SAVE_TEXT")
      check(w.state.saveOutcome and w.state.saveOutcome.message == text.page_changed, label .. ": Save is refused on another one",
        w.state.saveOutcome and w.state.saveOutcome.message)
      check(written("B", from, Api) == nil, label .. ": nothing picked for the first one is written to another", written("B", from, Api))
    end

    -- The end of the read is stopped, the link goes, and the next pass makes it good.
    do
      local ui = open(page, version)
      local spec, versionThen = find(w.page.onSave, "RECORD"), nil
      local show = spec.show
      spec.show = function(shown, record)
        if not unknownVersion() then
          w.linkDown = true
          w.forget()
          error("stopped")
        end
        versionThen = tostring(_G.rfsuite.session.apiVersion)
        if show then return show(shown, record) end
        for key, value in pairs(record) do shown.config[key] = value end
      end
      w.page.onReload()
      run(60, function() return versionThen ~= nil end)
      check(versionThen == "0", label .. ": the read ends in a pass without a version (control)", versionThen)
      check(samePage(), label .. ": and the page stays up (control)")
      redraw(ui)
      check(table.concat(drawn().values, ",") == table.concat(list, ","), label .. ": and the list is still that of who answered",
        table.concat(drawn().values, ","))
      spec.show = show
    end
  end
end

finish()
