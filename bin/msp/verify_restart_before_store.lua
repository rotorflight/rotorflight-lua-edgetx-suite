-- The flight controller restarts while a save is on its way, and its receiver stays connected. What was written so far was in
-- its memory only and is gone. A save that goes on then stores the old values and calls them saved, or stores half of the new ones.
-- On the real dashboard with the real tool, its pages, the save pipeline and the MSP queue. Offline, from the repository root:
--   lua5.3 bin/msp/verify_restart_before_store.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("restart before the store")

local PORT, CLOCK, CLOCK_SET, MIXER_READ, UID = 55, 187, 246, 42, 160
local fc -- the flight controller's memory (`ram`), what it has stored (`kept`), its clock, and when it restarts

local function key(cmd, bytes) return cmd == PORT and cmd .. ":" .. tostring(bytes[1]) or tostring(cmd) end

-- It restarts behind the `behind`-th answer to `cmd`, and says nothing for `silent` passes. What it answers from its memory
-- is what it has stored from then on: the record that is read back, the block against arming, the clock.
local function controller(cmd, behind, silent)
  fc = { ram = {}, kept = {}, clock = false, answers = 0, stores = 0, restarts = 0 }
  local reply = FC.dynamicReply
  FC.dynamicReply = function(got, data)
    if fc.due then
      fc.due, fc.clock, fc.ram, fc.restarts = nil, false, {}, fc.restarts + 1
      for k, v in pairs(fc.kept) do fc.ram[k] = v end
      w.blocked = false
    end
    local answer = reply(got, data)
    if got == MIXER_READ then answer = fc.ram[key(MIXER)] or FC.replies[MIXER_READ] end
    if got == CLOCK_SET then fc.clock = true end
    if got == CLOCK then return { 0, fc.clock and 1 or 0 } end
    if got == REBOOT then fc.clock = false end
    if got == MIXER or got == PORT then
      fc.ram[key(got, data)] = { table.unpack(data) }
    elseif got == EEPROM then
      fc.stores, fc.kept = fc.stores + 1, {}
      for k, v in pairs(fc.ram) do fc.kept[k] = v end
    end
    if got == cmd then
      fc.answers = fc.answers + 1
      if fc.answers == behind then fc.due, fc.quietFrom, fc.quiet = true, w.cycle, silent end
    end
    return answer
  end
end

-- Until the save has ended; the flight controller is silent while it starts.
local function ended(each)
  for _ = 1, 900 do
    if each then each() end
    w.silent = fc.quietFrom ~= nil and w.cycle > fc.quietFrom and w.cycle <= fc.quietFrom + fc.quiet
    pass()
    if Pipeline().hasOutcome() then break end
  end
  w.silent = nil
  local progress = Pipeline().getProgress()
  return progress and progress.result
end

local function trims()
  readyTrims()
end

local function portsUnchanged()
  newWorld()
  reopenPage("setup_ports_page", true)
  run(60)
end

local function ports()
  portsUnchanged()
  local ui = find(w.page.onSave, "ui")
  for i = 1, 2 do ui.portsWorking[i].msp_baud_index = ui.portsWorking[i].msp_baud_index + 1 end
  ui.dirty = true
end

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- The mixer record is read back behind its write, a port is not.
for _, case in ipairs({
  { "trims, no restart (control)", trims, MIXER, 0, 0, 1 },
  { "ports, no restart (control)", ports, PORT, 0, 0, 2 },
  { "trims, restarted in front of the read-back (control: that one finds it)", trims, MIXER, 1, 0, 1 },
  { "trims, restarted behind the read-back", trims, MIXER_READ, 1, 0, 1 },
  { "trims, restarted behind the read-back, silent for 1.5 s", trims, MIXER_READ, 1, 15, 1 },
  { "ports, restarted between two writes", ports, PORT, 1, 0, 2 },
  { "ports, restarted between two writes, silent for 1.5 s", ports, PORT, 1, 15, 2 },
  { "ports, restarted behind the last write", ports, PORT, 2, 0, 2 },
}) do
  local label, open, cmd, behind, silent, records = table.unpack(case)
  open()
  controller(cmd, behind, silent)
  fc.clock = true
  save()
  local result = ended()
  local kept = count(fc.kept)
  local said = string.format("%s saved=%s reason=%s, stored %d of %d, stores=%d restarts=%d", tostring(result and result.status),
    tostring(result and result.saved), tostring(result and (result.reason or result.step)), kept, records, fc.stores, fc.restarts)
  check(result ~= nil, label .. ": the save ends", said)
  if behind == 0 then
    check(result and result.saved == true and kept == records and fc.restarts == 0, label .. ": all of it is stored", said)
  else
    check(fc.restarts == 1, label .. ": it restarted once (control)", said)
    check(result and result.saved ~= true, label .. ": it is not called saved", said)
    check(kept == 0, label .. ": nothing of it is stored", said)
  end
end

-- Nothing is changed on the page, and Save stores what the flight controller runs all the same: Ports sends no record then, only
-- the store and its restart. What it runs and has not stored is gone behind a restart.
for _, restarted in ipairs({ false, true }) do
  portsUnchanged()
  controller(restarted and UID or PORT, restarted and 1 or 0, 0)
  fc.clock, fc.ram.live = true, { 1 }
  save()
  local result = ended()
  local said = string.format("%s saved=%s stores=%d restarts=%d", tostring(result and result.status), tostring(result and result.saved),
    fc.stores, fc.restarts)
  local label = "ports, nothing changed, " .. (restarted and "restarted in front of the store" or "no restart (control)")
  check(fc.restarts == (restarted and 1 or 0), label .. ": as set up (control)", said)
  check(result and (result.saved == true) == not restarted, label .. ": what is said", said)
  check((fc.kept.live ~= nil) == not restarted and fc.stores == (restarted and 0 or 1), label .. ": what is stored", said)
end

-- The store's first request is lost on the way: it is asked for once more, and stored.
trims()
controller(MIXER, 0, 0)
fc.clock = true
w.mute[EEPROM] = 1
save()
local result = ended()
check(result and result.saved == true and count(fc.kept) == 1, "trims, the first request of the store lost: stored all the same",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- The store's first request is lost, and the flight controller restarts at some pass around the second one. The queue keeps the
-- store's command quiet for a while behind a lost request: a question asked in front of that wait says nothing about its end.
-- Whatever the pass, what is called saved is stored, and no store reaches the flight controller behind its restart.
local wrong, before, behind = {}, 0, 0
for after = 48, 78, 3 do
  trims()
  controller(MIXER, 0, 0)
  fc.clock = true
  w.mute[EEPROM] = 1
  save()
  local lostAt
  local result = ended(function()
    if not lostAt and w.mute[EEPROM] == 0 then lostAt = w.cycle end
    if lostAt and w.cycle == lostAt + after then fc.due = true end
  end)
  local stored = count(fc.kept) == 1
  if stored then behind = behind + 1 else before = before + 1 end
  if not result or (result.saved == true) ~= stored or fc.stores ~= (stored and 1 or 0) then wrong[#wrong + 1] = after end
end
check(before > 0 and behind > 0, "trims, a store lost, restarted: in front of the second store and behind it (control)",
  before .. " in front, " .. behind .. " behind")
check(#wrong == 0, "trims, a store lost, restarted around the second one: called saved where it is stored",
  "wrong at pass " .. table.concat(wrong, " "))

-- Its clock was not set when the save began: that says nothing, and the save stores.
trims()
controller(MIXER, 0, 0)
save()
result = ended()
check(result and result.saved == true and count(fc.kept) == 1, "trims, a flight controller without a clock: stored",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- It answers nothing any more in front of the store: nothing is stored, and the save does not say so.
trims()
controller(MIXER, 0, 0)
fc.clock = true
local reply = FC.dynamicReply
FC.dynamicReply = function(got, data)
  local answer = reply(got, data)
  if got == MIXER then w.mute[CLOCK] = true end
  return answer
end
save()
result = ended()
check(result and result.saved ~= true and result.sentAny == true and fc.stores == 0, "trims, no answer in front of the store: not stored, and not called so",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- The first question is lost on the way: it is asked once more, and the restart behind the read-back is still found.
trims()
controller(MIXER_READ, 1, 0)
fc.clock = true
w.mute[CLOCK] = 1
save()
result = ended()
check(result and result.saved ~= true and fc.restarts == 1 and fc.stores == 0, "trims, the first question lost, restarted: not stored",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- It is never answered: the save goes on without it, as with a flight controller that has no clock.
trims()
controller(MIXER, 0, 0)
w.mute[CLOCK] = true
save()
result = ended()
check(result and result.saved == true and count(fc.kept) == 1, "trims, no answer to the first question: stored all the same",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- In front of the store three questions are lost, and then the store's own request: lost questions do not count as stores.
trims()
controller(MIXER, 0, 0)
fc.clock = true
reply = FC.dynamicReply
FC.dynamicReply = function(got, data)
  local answer = reply(got, data)
  if got == MIXER then w.mute[CLOCK], w.mute[EEPROM] = 3, 1 end
  return answer
end
save()
result = ended()
check(result and result.saved == true and count(fc.kept) == 1, "trims, three questions and a store lost: stored",
  tostring(result and result.status) .. " stores=" .. fc.stores)

-- A save's own restart is not taken for another one: Ports restarts the flight controller behind the store, which clears
-- its clock, and the same page is saved again as soon as it takes a save.
ports()
controller(PORT, 0, 0)
fc.clock = true
save()
result = ended()
check(result and result.saved == true and result.rebootProven == true, "ports, its own restart: stored and seen (control)",
  tostring(result and result.status) .. " proven=" .. tostring(result and result.rebootProven))
Pipeline().dismiss()
w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
check(run(400, function() return w.page.canSave() == true end), "ports, its own restart: the page takes a save again (control)")
local again = find(w.page.onSave, "ui")
again.portsWorking[1].msp_baud_index = again.portsWorking[1].msp_baud_index + 1
again.dirty = true
local stores = fc.stores
save()
result = ended()
check(result and result.saved == true and result.rebootProven == true and fc.stores == stores + 1,
  "ports, saved again behind its own restart: stored", tostring(result and result.status) .. " stores=" .. fc.stores - stores)
finish()
