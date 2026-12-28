-- Setup > Telemetry: which sensors are offered depends on the API version of the flight controller the page was read from, also
-- while the link is away and the session does not know a version. With MSP API 12.09 and 12.10, on the real tool with a scripted
-- flight controller:
--   the star button loads the same defaults with the link up and while it is away, and Save writes them once it is back
--   the page keeps its rows while the link is away
--   a flight controller without any sensor is shown with the defaults of its own version, from the first read on
--   the group list counts, of each group, the sensors this flight controller has
-- Offline, from the repository root:
--   lua5.3 bin/telemetry/verify_sensor_defaults_after_link_loss.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("sensor defaults after a link loss")
local API_VERSION, GET, SET, RX = 1, 73, 74, 44
local CRSF, CUSTOM = 9, 1
local REPLY = { ["12.09"] = { 0, 12, 9 }, ["12.10"] = { 0, 12, 10 } }
-- The defaults, by the ids of the firmware (telemetry/sensors.h): 120 and 121, the two status channels, came with 12.10.
local DEFAULTS = { ["12.09"] = " 3 4 5 6 7 15 23 25 43 60 85 90 91 93 95 96 97 99 ",
  ["12.10"] = " 3 4 5 6 7 15 23 25 43 60 85 90 91 93 95 96 97 99 120 121 " }

local function open(version, sensors)
  newWorld(false, function(replies)
    replies[API_VERSION] = REPLY[version]
    for i = 13, 52 do replies[GET][i] = sensors[i - 12] or 0 end
    replies[GET][8], replies[RX][1] = CUSTOM, CRSF
  end)
  reopenPage("setup_telemetry_page", true)
  local build = w.page.build
  w.page.build = function(ctx) local result = build(ctx) w.built = ctx.children return result end
  run(10)
  return find(w.page.onSave, "ui")
end

local function selected(ui)
  local ids = {}
  for id, on in pairs(ui.config) do if on == true then ids[#ids + 1] = id end end
  table.sort(ids)
  return " " .. table.concat(ids, " ") .. " "
end

local function rows(ui)
  w.built = nil
  ui.runtime.requestRebuild()
  assert(run(20, function() return w.built ~= nil end), "not drawn again")
  local count = 0
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      if node.set or node.press then count = count + 1 end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  walk(w.built)
  return count
end

-- The totals of the group list ("2 / 9" is 9), and the switches a group shows once it is opened.
local function totals()
  local out = {}
  local function walk(nodes)
    for _, node in ipairs(nodes) do
      local total = type(node.text) == "string" and string.match(node.text, "^%d+ / (%d+)$")
      if total then out[#out + 1] = tonumber(total) end
      if type(node.children) == "table" then walk(node.children) end
    end
  end
  walk(w.built)
  return out
end
local function switches(ui, group)
  local calls, append = 0, find(w.page.build, "Controls")
  local real = append.appendRadioSwitch
  append.appendRadioSwitch = function(...) calls = calls + 1 return real(...) end
  find(w.page.build, "getGroupOpener")(group)()
  rows(ui)
  append.appendRadioSwitch = real
  return calls
end

local function star()
  w.confirm = nil
  w.page.onStar({})
  local question = assert(w.confirm, "no question in front of the defaults")
  question.confirm()
end

local function loseLink()
  w.linkDown = true
  w.forget()
  assert(run(60, function() return tostring(_G.rfsuite.session.apiVersion) == "0" end), "the version is still known")
end

local function written(from)
  for _, e in ipairs(w.log) do
    if e.at > from and e.cmd == SET then
      local ids = {}
      for i = 13, 52 do if (e.bytes[i] or 0) ~= 0 then ids[#ids + 1] = e.bytes[i] end end
      table.sort(ids)
      return " " .. table.concat(ids, " ") .. " "
    end
  end
end

for _, version in ipairs({ "12.09", "12.10" }) do
  local defaults = DEFAULTS[version]
  local ui = open(version, { 3, 4, 5 })
  star()
  check(selected(ui) == defaults, version .. ": the defaults with the link up", selected(ui) .. "instead of" .. defaults)

  ui = open(version, { 3, 4, 5 })
  find(w.page.build, "getBoolSetter")(6)(true)
  check(ui.dirty == true, version .. ": a sensor is changed (control)")
  run(3)
  local before = rows(ui)
  loseLink()
  check(samePage(), version .. ": the page stays up without a link (control)")
  local away = rows(ui)
  check(away == before, version .. ": the same rows while the link is away", before .. " -> " .. away)
  star()
  check(selected(ui) == defaults, version .. ": the same defaults while the link is away", selected(ui) .. "instead of" .. defaults)
  back("A")
  run(200)
  local from = w.cycle
  save()
  local result = outcome()
  check(result and result.saved == true, version .. ": saved", result and result.reason)
  check(written(from) == defaults, version .. ": and written once the link is back", tostring(written(from)) .. "instead of" .. defaults)

  ui = open(version, { 3, 4, 5 })
  rows(ui)
  local all, groups = totals(), find(w.page.build, "SENSOR_GROUPS")
  check(#all == #groups, version .. ": a total for each group (control)", #all .. " of " .. #groups)
  for g, group in ipairs(groups) do
    -- On 12.10 the two status channels are counted in their group and stand above the list as one switch.
    local apart = (group.key == "status" and version == "12.10") and 2 or 0
    rows(ui)
    local shown = switches(ui, group.key)
    check(all[g] == shown + apart, version .. ", group " .. group.key .. ": counts what it offers", tostring(all[g]) .. " counted, " .. shown .. " shown")
  end

  ui = open(version, {})
  check(selected(ui) == defaults, version .. ": without any sensor stored the defaults of its version", selected(ui) .. "instead of" .. defaults)
end
finish()
