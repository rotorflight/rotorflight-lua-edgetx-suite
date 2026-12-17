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
function loadScript(path) return loadfile(ROOT .. string.sub(path, #PATHS.core + 2)) end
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
    mixer_input = { inputs = { { max = 1000 }, { max = 1000 }, { max = 1000 }, { max = 1000 } } },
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
  w.analogThrottle = function() return false end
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
local disabled = H.mapped(0, 0, 1500, 1500, 0, 0)
local function adjustmentWrites(sent, expected, tag)
  eq(#sent, #expected, tag .. " write count")
  local bySlot = {}
  for _, message in ipairs(sent) do bySlot[message.payload[1] + 1] = message end
  for _, edit in ipairs(expected) do
    local slot, range = edit[1], edit[2]
    local message = bySlot[slot]
    check(message and message.command == 53 and same(message.payload, H.adjustPayload(slot - 1, range)),
      tag .. " payload for slot " .. slot)
  end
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
    if id == 0 then
      eq(row(step(w, "finish"), L.arm).get(), valid and L.assigned or L.armRequired, tag .. "Finish ARM")
      check(same(before, w.data) and next(w.dirty) == nil and #sent == 0, tag .. "Finish entry changes nothing")
    end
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
  local pitchProfiles
  w.profileLoop = function(_, kind, count, apply, ids)
    check(kind == "rates" and count == #ids and not apply, tag .. "Pitch reads rate profiles")
    pitchProfiles = ids
  end
  local pitchCards = step(w, "pitch")
  local full = pitchCards[#pitchCards - 1]
  eq(full.title, L.fullStick, tag .. "Pitch full-stick card")
  eq(#full.rows, valid and 4 or 2, tag .. "Pitch full-stick rows")
  eq(full.rows[1].label, string.format(L.rateProfileTitle, valid and 1 or 3), tag .. "Pitch first profile")
  full.enter()
  check(same(pitchProfiles, valid and { 0, 1, 2 } or { 2 }), tag .. "Pitch profile scope")
  drain(w)
  eq(#sent, 0, tag .. "rates, governor and Pitch build send nothing")
end

-- Enable-channel AUTO is unusable too; 255 remains the distinct Always sentinel.
for _, ena in ipairs({ 2, 12, 13, 255 }) do
  local r = H.mapped(2, 2, 1000, 2000, 1, 3); r.enaChannel = ena
  eq(H.rangeOf({ r }, 2), ena ~= 13 and r or nil, "enable channel " .. ena)
end

for _, assignedSlot in ipairs({ 1, 5 }) do
  local storedSlot = assignedSlot == 1 and 5 or 1
  local tag = "usable slot " .. assignedSlot .. ": "
  local w, sent = world()
  local modes = w.data.mode_ranges.mode_ranges
  modes[assignedSlot], modes[storedSlot], modes[6] = mode(0, 2), mode(0, 255), mode(53, 12)
  eq(row(step(w, "finish"), L.arm).get(), L.assigned, tag .. "Finish finds usable ARM")
  local arm = step(w, "modes")[1]
  eq(row({ arm }, L.assigned).get(), "CH8  1800-2100", tag .. "Switches finds usable ARM")
  row({ arm }, L.remove).press()
  drain(w)
  eq(#sent, 2, tag .. "Remove sends both ARM ranges")
  for i, slot in ipairs({ 1, 5 }) do
    local m = sent[i]
    check(m and m.command == 35 and same(m.payload, { slot - 1, 0, modes[slot].auxChannelIndex, 0, 0, 0, 0 }),
      tag .. "Remove payload for ARM slot " .. slot)
  end
  check(same(modes[6], mode(53, 12)), tag .. "Remove preserves Rescue")
  eq(row(step(w, "finish"), L.arm).get(), L.armRequired, tag .. "Finish after Remove")

  w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  -- The only room is in existing ranges for the requested functions.
  local other = H.gain(85, 255)
  for i = 1, 42 do ranges[i] = copy(other) end
  local additional = H.mapped(1, 12, 1000, 2000, 1, 3)
  ranges[assignedSlot], ranges[storedSlot] = H.mapped(1, 2, 1000, 2000, 1, 3), H.mapped(1, 255, 1000, 2000, 1, 3)
  ranges[6], ranges[7] = H.mapped(2, 2, 1000, 2000, 1, 2), additional
  ranges[8] = H.mapped(1, 13, 1000, 2000, 1, 3)
  ranges[10] = H.mapped(1, 2, 1000, 2000, 1, 3)
  ranges[10].enaChannel = 13
  local badEnable = copy(ranges[10])
  local cards = step(w, "profiles")
  eq(row(cards, L.profileSwitch).get(), 1, tag .. "profile selection finds usable matching range")
  eq(H.rangeOf(ranges, 1), ranges[assignedSlot], tag .. "lookup finds usable range")
  row(cards, L.profileSwitch).set(1)
  drain(w)
  local clone = H.mapped(1, 2, 1000, 2000, 1, 2)
  adjustmentWrites(sent, { { assignedSlot, clone }, { storedSlot, disabled }, { 8, disabled } }, tag .. "replace rate profile")
  local edited = w.data.adjustment_ranges.adjustment_ranges
  check(same(edited[assignedSlot], clone), tag .. "replaced displayed rate range")
  check(same(edited[storedSlot], disabled) and same(edited[8], disabled), tag .. "disabled unusable rate ranges")
  check(same(edited[7], additional), tag .. "preserved second usable rate range")
  check(same(edited[9], other), tag .. "preserved unusable range of another function")
  check(same(edited[10], badEnable), tag .. "preserved range with only an unusable enable channel")
end

do
  local w, sent = world()
  w.data.mode_ranges.mode_ranges[1] = mode(0, 255)
  row({ step(w, "modes")[1] }, L.remove).press()
  drain(w)
  local m = sent[1]
  check(#sent == 1 and m.command == 35 and same(m.payload, { 0, 0, 255, 0, 0, 0, 0 }), "Remove clears a lone unusable mode")
end

for _, selection in ipairs({ 2, 3 }) do
  local w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  local pid = H.mapped(2, 255, 1000, 2000, 1, 3)
  ranges[1], ranges[5] = H.mapped(1, 255, 1000, 2000, 1, 3), pid
  local choice = row(step(w, "profiles"), L.profileSwitch)
  local tag = selection == 2 and "PID only" or "profile None"
  eq(choice.get(), 3, tag .. ": unusable profile appears unassigned")
  choice.set(selection)
  drain(w)
  local expected = { { 1, disabled } }
  if selection == 3 then expected[2] = { 5, disabled } end
  adjustmentWrites(sent, expected, tag)
  check(same(w.data.adjustment_ranges.adjustment_ranges[5], selection == 2 and pid or disabled), tag .. " retains only the selected functions")
end

for _, functions in ipairs({ { 83 }, { 84 }, { 83, 84 } }) do
  local w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  local tag = "gain None for " .. table.concat(functions, "/")
  local expected = {}
  for i, fn in ipairs(functions) do
    ranges[i] = H.gain(fn, 255)
    expected[i] = { i, disabled }
  end
  local choice = row(step(w, "profiles"), L.method)
  local rebuilds = 0
  w.rebuild = function() rebuilds = rebuilds + 1 end
  eq(choice.get(), 1, tag .. " starts at None")
  choice.set(1)
  drain(w)
  adjustmentWrites(sent, expected, tag)
  for i in ipairs(functions) do
    check(same(w.data.adjustment_ranges.adjustment_ranges[i], disabled), tag .. " clears slot " .. i)
  end
  choice.set(1); drain(w)
  eq(#sent, #expected, tag .. " repeated None does not write")
  eq(rebuilds, 1, tag .. " only clearing stored ranges rebuilds")
end

do
  local w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  for i = 1, 42 do ranges[i] = H.gain(85, 2) end
  ranges[1] = H.mapped(2, 255, 1000, 2000, 1, 3)
  local before = copy(w.data)
  local cards = step(w, "profiles")
  row(cards, L.profileSwitch).set(1)
  cards[1].rows[2].press(); move(w, 2)
  ticks = ticks + 2001; w.onLive("rc", w.data.rc)
  cards[1].rows[4].press(); drain(w)
  eq(w.message, L.noSlots, "full adjustment table reports no room for both profile ranges")
  check(same(w.data, before) and not next(w.dirty) and #sent == 0, "full adjustment table refuses the entire pair")
end

do
  local w, sent = world()
  local ranges = w.data.adjustment_ranges.adjustment_ranges
  for i = 1, 42 do ranges[i] = H.gain(i % 2 == 1 and 83 or 84, i == 1 and 2 or 255) end
  row(step(w, "profiles"), L.method).set(1)
  drain(w)
  local expected = {}
  for i = 1, 42 do expected[i] = { i, disabled } end
  adjustmentWrites(sent, expected, "full gain table removal")
end
print(string.format("Wizard AUX ranges: %d assertions, %d failures", assertions, failures))
os.exit(failures == 0 and 0 or 1)
