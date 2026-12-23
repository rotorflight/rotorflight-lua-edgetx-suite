-- A save whose EEPROM write is never answered: the flight controller runs values that are not stored. The pilot puts the
-- value back on the screen to what it was and saves again. What the page read before is no longer what the flight
-- controller runs, so this save sends all the first one sent, and restarts it where the first one asked for that.
-- On the real dashboard with the real tool, its pages, the save pipeline and the MSP queue. Offline, from the repository
-- root, all pages or one part of them:
--   lua5.3 bin/msp/verify_half_finished_save.lua [1/3 ... 3/3] [--verbose]

local part, parts = string.match(arg and arg[1] or "", "^(%d)/(%d)$")
if part then table.remove(arg, 1) end
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("half-finished save")

-- The pages that write or restart only for what differs from what they read, each with such a value, and three that do not.
local PAGES = {
  { "setup_ports_page", "portsWorking", 1, "msp_baud_index" }, { "setup_mixer_swash_page", "config", "swash_type" },
  { "setup_mixer_tail_page", "config", "tail_rotor_mode" }, { "flight_tuning_advanced_filters_page", "config", "dyn_notch_count" },
  { "setup_governor_general_page", "config", "gov_handover_throttle" }, { "setup_governor_time_page", "config", "gov_recovery_time" },
  { "setup_governor_filters_page", "config", "gov_d_filter" }, { "setup_configuration_page", "config", "pid_process_denom" },
  { "flight_tuning_pids_page", "config", "pid_0_P" },
}
local STORE = { [EEPROM] = true, [REBOOT] = true }
local CLOCK = { [10] = true, [99] = true, [246] = true }

local function sent(from)
  local out = {}
  for _, e in ipairs(w.requests) do
    if e.at > from and e.client and string.sub(e.client, 1, 5) == "save:" and out[#out] ~= e.cmd and not CLOCK[e.cmd] then out[#out + 1] = e.cmd end
  end
  local writes = {}
  for _, cmd in ipairs(out) do
    local seen = STORE[cmd]
    for _, e in ipairs(w.log) do if e.at > from and e.cmd == cmd and #e.bytes > 0 then seen = true end end
    if seen then writes[#writes + 1] = cmd end
  end
  return table.concat(writes, " ")
end

local function saveOnce()
  local from = w.cycle
  save()
  local result = outcome()
  Pipeline().dismiss()
  w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
  run(10)
  return sent(from), result
end

for index, page in ipairs(PAGES) do
  if not part or (index - 1) % tonumber(parts) + 1 == tonumber(part) then
    local id, path = page[1], { table.unpack(page, 2) }
    local function open()
      newWorld()
      reopenPage(id, true)
      run(60)
      local ui = find(w.page.onSave, "ui")
      return function(set)
        local t = ui
        for i = 1, #path - 1 do t = t[path[i]] end
        if set ~= nil then t[path[#path]], ui.dirty = set, true end
        return t[path[#path]]
      end
    end
    local value = open()
    local was = value()
    check(type(was) == "number", id .. ": a value to change (control)", was)
    value(was + 1)
    local whole, result = saveOnce()
    check(result and result.saved == true, id .. ": a save that goes through (control)", result and result.status)

    value = open()
    value(was + 1)
    w.mute[EEPROM] = true
    local first
    first, result = saveOnce()
    check(result and result.saved ~= true and result.sentAny == true, id .. ": the first save is left half finished (control)",
      result and tostring(result.status) .. "/" .. tostring(result.saved))
    check(string.find(first, "250", 1, true) ~= nil, id .. ": it came as far as the EEPROM write (control)", first)
    w.mute[EEPROM] = nil
    check(value() == was + 1, id .. ": the change is still on the page", value())
    value(was)
    local again
    again, result = saveOnce()
    check(result and result.saved == true, id .. ": the value put back is stored", result and result.status)
    check(again == whole, id .. ": with all the first save would have sent", again .. " instead of " .. whole)

    -- Two ways on which the note must not be forgotten: another write is stored in between, which makes what the first save
    -- sent permanent; and the link was lost, and Save is pressed before the flight controller has said who it is.
    for _, way in ipairs({ "another write stored", "pressed before the id is known" }) do
      value = open()
      value(was + 1)
      w.mute[EEPROM] = true
      saveOnce()
      w.mute[EEPROM] = nil
      if way == "another write stored" then
        local link, ticket = Msp().linkNow(), {}
        assert(Pipeline().startBackground({ pageId = "another", ticket = ticket, steps = { { command = 176, payload = { 1 } } } }, { link = link, id = link.id }))
        run(200)
        check(ticket.result and ticket.result.saved == true, id .. ", " .. way .. ": it is stored (control)")
        value(was)
        again, result = saveOnce()
      else
        lose(10)
        back("A")
        w.mute[UID] = true
        run(12)
        check(samePage() and Msp().getState().link.id == nil and value() == was + 1, id .. ", " .. way .. ": the link is back, the id is not (control)")
        value(was)
        local from = w.cycle
        save()
        run(6)
        w.mute[UID] = nil
        result = outcome()
        again = sent(from)
        if result and not result.saved then -- refused, with nothing sent: the next press carries it out
          check(again == "", id .. ", " .. way .. ": what is refused has sent nothing", again)
          Pipeline().dismiss()
          w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
          run(60)
          again, result = saveOnce()
        end
      end
      check(result and result.saved == true and again == whole, id .. ", " .. way .. ": with all the first save would have sent",
        tostring(again) .. " instead of " .. whole)
    end

    -- Stored now, so the next one compares with what is read again: a control for the note being taken back.
    if id == "setup_ports_page" then
      run(100)
      again = saveOnce()
      check(again == "250 68", id .. ": after a stored save nothing is sent twice", again)
    end

    -- A radio at its limit that stops every pass where the note is taken: the save ends all the same, and the next one sends all.
    if id == "setup_ports_page" or id == "setup_mixer_swash_page" then
      value = open()
      value(was + 1)
      w.mute[EEPROM] = true
      local stops = 0
      debug.sethook(function()
        if debug.getinfo(2, "n").name == "noteUnstored" then
          stops = stops + 1
          error("CPU limit", 0)
        end
      end, "l")
      pcall(save)
      for _ = 1, 900 do
        if stops > 0 and Pipeline().hasOutcome() then break end
        pcall(run, 1)
      end
      debug.sethook()
      check(stops == 2 and Pipeline().hasOutcome(), id .. ", stopped at the note: twice, and the save has ended (control)", stops)
      run(10)
      Pipeline().dismiss()
      w.state.saveOutcome, w.state.saveOverlayVisible = nil, false
      run(10)
      w.mute[EEPROM] = nil
      value(was)
      again, result = saveOnce()
      check(result and result.saved == true and again == whole, id .. ", stopped at the note: with all the first save would have sent",
        tostring(again) .. " instead of " .. whole)
      run(100)
      again = saveOnce()
      check(again == (id == "setup_ports_page" and "250 68" or "43 171 250"), id .. ", stopped at the note: the save behind that one sends no more than it has to", again)
    end
  end
end
finish()
