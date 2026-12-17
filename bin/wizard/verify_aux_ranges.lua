-- Offline channel-boundary checks against the real wizard steps and MSP transport.
-- --source selects a wizard directory for a pre-fix negative control.
local source = "src/rfsuite/app/pages/helicopter_setup/"
if arg[1] == "--source" and arg[2] then source = arg[2] .. "/"
elseif #arg > 0 then error("usage: lua5.3 bin/wizard/verify_aux_ranges.lua [--source directory]") end
local ROOT = "src/rfsuite/"
local PATHS = dofile(ROOT .. "lib/paths.lua")
_G.rfsuite = { paths = PATHS, session = { fblConnected = true, mcu_id = "test-board", apiVersion = "12.10" } }
local ticks, assertions, failures = 100, 0, 0
function getTime() return ticks end
function loadScript(path) return loadfile(ROOT .. path:sub(#PATHS.core + 2)) end
local function load(path) return assert(loadfile(ROOT .. path))() end
local H = assert(loadfile(source .. "math.lua"))()
local L = load("app/pages/helicopter_setup/labels.lua")
local Controller = load("app/pages/helicopter_setup/controller.lua")
local Transport = load("app/pages/helicopter_setup/transport.lua")
local function check(ok, name)
  assertions = assertions + 1
  if not ok then failures = failures + 1; print("FAIL " .. name) end
end
local function eq(a, b, name) check(a == b, name .. " (" .. tostring(a) .. "/" .. tostring(b) .. ")") end
local function same(a, b)
  if type(a) ~= "table" or type(b) ~= "table" then return a == b end
  for k, v in pairs(a) do if not same(v, b[k]) then return false end end
  for k in pairs(b) do if a[k] == nil then return false end end
  return true
end
local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}; for k, v in pairs(t) do out[k] = copy(v) end; return out
end
local function mode(id, channel)
  return { id = id, auxChannelIndex = channel, range = { start = 1800, ["end"] = 2100 } }
end
local function world()
  local sent = {}
  local q = { add = function(_, m) sent[#sent + 1] = m; m.processReply(m, {}) end }
  local runtime = { getState = function() return { queue = q } end, armedReading = function() return false, true end }
  local w = Controller.new(runtime, Transport, H, L)
  load("app/pages/helicopter_setup/forms.lua").attach(w)
  w.ready, w.locked, w.statusAt = true, true, ticks
  w.data = { mode_ranges = { mode_ranges = {} }, mode_ranges_extra = { mode_ranges_extra = {} },
    adjustment_ranges = { adjustment_ranges = {} }, rx_map = { aux1 = 5, aux2 = 6, aux3 = 7 },
    boxids = { box_ids = { 0, 53, 47 } }, rc = { channels = {} },
    status = { current_control_rate_profile_index = 2, control_rate_profile_count = 3, pid_profile_count = 3 },
    feature_config = { enabledFeatures = 1 << 26 }, motor_config = { use_dshot_telemetry = 0 },
    governor_config = { gov_mode = 3, gov_throttle_type = 0 } }
  for i = 1, 18 do w.data.rc.channels[i] = i <= 5 and 1500 or 1000 end
  for i = 1, 20 do w.data.mode_ranges.mode_ranges[i] = { id = 0, auxChannelIndex = 0, range = { start = 1500, ["end"] = 1500 } } end
  for i = 1, 42 do w.data.adjustment_ranges.adjustment_ranges[i] = H.mapped(0, 0, 1500, 1500, 0, 0) end
  w.saved, w.sent = copy(w.data), copy(w.data)
  w.rcAt = ticks
  w.requestRebuild = function() end
  w.rebuild = function() end
  w.governorMode = function() return 3 end
  w.modeActive = function() return true end
  return w, sent
end
local function step(w, name)
  w.commit, w.validate, w.onLive = nil, nil, nil
  w.cards = assert(loadfile(source .. "steps/" .. name .. ".lua"))()(w)
  return w.cards
end
local function row(cards, label)
  for _, card in ipairs(cards) do for _, r in ipairs(card.rows) do if r.label == label then return r end end end
  error("missing row: " .. label)
end
local function drain(w)
  for _ = 1, 300 do if w.bus:idle() then break end; w.bus:tick() end
  check(w.bus:idle() and not w.error, "range transport completes")
end
local function move(w, channel)
  local channels = copy(w.data.rc.channels); channels[channel + 6] = 1900
  w.onLive("rc", { channels = channels }); ticks = ticks + 50
  w.onLive("rc", { channels = channels })
end

for _, index in ipairs({ 2, 12, 13, 255 }) do
  local valid, tag = index < 13, "index " .. index .. ": "
  for _, id in ipairs({ 0, 53 }) do
    local w, sent = world()
    local ranges = w.data.mode_ranges.mode_ranges
    ranges[1], ranges[2], ranges[3] = mode(id, index), mode(id, index), mode(47, 2)
    if id ~= 0 then ranges[3] = mode(0, 2) end
    -- No empty slot: replacement must reclaim its own unusable range.
    for i = 4, 20 do ranges[i] = mode(47, 2) end
    local before = copy(w.data)
    local cards = step(w, "modes")
    local card = cards[id == 0 and 1 or 2]
    eq(card.rows[2].get(), valid and string.format("CH%d  1800-2100", index + 6) or L.no, tag .. "mode " .. id .. " assignment")
    local state
    if valid then state = id ~= 0 end
    eq(card.switchState(), state, tag .. "mode " .. id .. " live state")
    eq(w.validate(), id ~= 0 or valid, tag .. "ARM gate")
    check(same(before, w.data) and next(w.dirty) == nil and #sent == 0, tag .. "mode entry changes nothing")
    card.rows[3].press()
    move(w, id == 0 and 0 or 12)
    drain(w)
    eq(#sent, 2, tag .. "replacement and duplicate clear are sent")
    local expected = {
      { 0, id, id == 0 and 0 or 12, H.step(1450), H.step(2100), 0, 0 },
      { 1, id, index, 0, 0, 0, 0 }
    }
    for i, m in ipairs(sent) do
      check(m.command == 35 and same(m.payload, expected[i]), tag .. "exact mode payload " .. i)
    end
    eq(ranges[1].auxChannelIndex, id == 0 and 0 or 12, tag .. "new switch channel")
    eq(ranges[2].range.start, ranges[2].range["end"], tag .. "old duplicate is disabled")
    for i = 3, 20 do check(same(ranges[i], before.mode_ranges.mode_ranges[i]), tag .. "unrelated mode preserved " .. i) end
  end

  local w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  ranges[1], ranges[2] = H.mapped(2, index, 1000, 2000, 1, 3), H.mapped(1, index, 1000, 2000, 1, 3)
  ranges[3], ranges[4] = H.gain(83, index), H.gain(84, index)
  w.data.mode_ranges.mode_ranges[1] = mode(53, index)
  w.rescue = { loaded = true, value = { 1, 1 } }
  local before = copy(w.data)
  local cards = step(w, "profiles")
  eq(H.rangeOf(ranges, 2), valid and ranges[1] or nil, tag .. "PID range lookup")
  eq(H.rangeOf(ranges, 83), valid and ranges[3] or nil, tag .. "gain range lookup")
  eq(w.profile.mode, valid and 1 or 3, tag .. "profile assignment")
  eq(w.profile.gain, valid and 2 or 1, tag .. "gain assignment")
  eq(w.profile.channel, valid and index or 0, tag .. "profile detection channel")
  eq(w.profile.gainChannel, valid and index or 0, tag .. "gain detection channel")
  eq(row(cards, L.channel).get(), valid and "CH" .. (index + 6) or L.none, tag .. "gain label")
  eq(row(cards, L.rescueEnable).enabled(), valid, tag .. "rescue assignment required")
  eq(row(cards, L.rescue).get(), valid and "CH" .. (index + 6) or L.rescueNoSwitch, tag .. "rescue label")
  local plan = row(cards, "CH8").get()
  eq(plan, index == 2 and (L.rescue .. " " .. L.stateOff .. " / " .. L.profiles .. " / " .. L.masterGain) or L.none, tag .. "channel plan")
  for _, card in ipairs(cards) do
    if card.title == L.channelPlan then
      eq(card.summary == L.beyondEight, valid and index == 12, tag .. "channel-plan warning")
      for _, r in ipairs(card.rows) do check(r.label ~= "CH19", tag .. "invalid channel absent from plan") end
    end
  end
  check(same(before, w.data) and next(w.dirty) == nil and #sent == 0, tag .. "profile entry changes nothing")
  row(cards, L.profileSwitch).set(1)
  drain(w)
  eq(#sent, valid and 1 or 0, tag .. "copy only usable PID range")
  if valid then check(same(sent[1].payload, H.adjustPayload(1, ranges[2])), tag .. "exact cloned rate range") end
  -- The pilot records and explicitly uses a new profile switch.
  local from = #sent
  cards[1].rows[2].press(); move(w, 2)
  ticks = ticks + 2001; w.onLive("rc", w.data.rc)
  cards[1].rows[4].press(); drain(w)
  eq(#sent - from, 2, tag .. "both requested profile ranges sent")
  local wanted = { H.mapped(2, 2, 1000, 1900, 1, 2), H.mapped(1, 2, 1000, 1900, 1, 2) }
  for i = 1, 2 do
    local m = sent[from + i]
    check(m and m.command == 53 and same(m.payload, H.adjustPayload(i - 1, wanted[i])), tag .. "exact profile payload " .. i)
  end
  cards[2].rows[1].set(2)
  drain(w)
  from = #sent
  w.rcAt = ticks
  cards[2].rows[2].press(); move(w, 12); drain(w)
  eq(#sent - from, 2, tag .. "both requested gain ranges sent")
  for i, fn in ipairs({ 83, 84 }) do
    local m = sent[from + i]
    check(m and m.command == 53 and same(m.payload, H.adjustPayload(i + 1, H.gain(fn, 12))), tag .. "exact gain payload " .. i)
  end
  for _, m in ipairs(sent) do eq(m.payload[3], 255, tag .. "Always enable retained") end
  for i = 5, 42 do check(same(ranges[i], before.adjustment_ranges.adjustment_ranges[i]), tag .. "unrelated adjustment preserved " .. i) end

  -- Rates and governor must not expand an unusable PID selection into other profiles.
  w, sent = world(); ranges = w.data.adjustment_ranges.adjustment_ranges
  ranges[1], ranges[2] = H.mapped(2, index, 1000, 2000, 1, 3), H.mapped(1, index, 1000, 2000, 1, 3)
  local rateCards = step(w, "rates")
  check(same(w.rateProfiles, valid and { 0, 1, 2 } or { 2 }), tag .. "rate profile scope")
  eq(#rateCards, valid and 4 or 2, tag .. "rate cards")
  local governorCards = step(w, "governor")
  eq(#governorCards[#governorCards].rows, valid and 3 or 1, tag .. "governor profile scope")
  eq(#sent, 0, tag .. "rates and governor build send nothing")
end

-- Enable-channel AUTO is unusable too; 255 remains the distinct Always sentinel.
for _, ena in ipairs({ 2, 12, 13, 255 }) do
  local r = H.mapped(2, 2, 1000, 2000, 1, 3); r.enaChannel = ena
  eq(H.rangeOf({ r }, 2), ena ~= 13 and r or nil, "enable channel " .. ena)
end
print(string.format("Wizard AUX ranges: %d assertions, %d failures", assertions, failures))
os.exit(failures == 0 and 0 or 1)
