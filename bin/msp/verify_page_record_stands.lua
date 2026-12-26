-- When do the values on a page still belong to the record they were read from? The one question in the MSP runtime
-- (pageRecordStands), asked by every page that keeps an accepted record, on the real dashboard with the real tool:
--   a connect task publishes the same flight controller's record again: a changed value stays, an unchanged page reads again
--   the link is lost and nothing was changed: the page reads again
--   a save has stored, and the page's own callback never ran: the page reads again, changed value or not
-- Offline, from the repository root, all pages or one part of them:
--   lua5.3 bin/msp/verify_page_record_stands.lua [1/3 ... 3/3] [--verbose]

local part, parts = string.match(arg and arg[1] or "", "^(%d)/(%d)$")
if part then table.remove(arg, 1) end
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("page record stands")

-- The page, the session's name for its record, and a value on it.
local PAGES = {
  { "setup_ports_page", "setup_ports", "portsWorking", 1, "msp_baud_index" }, { "setup_gps_page", "setup_gps", "config", "auto_baud" },
  { "setup_configuration_page", "setup_configuration", "config", "pid_process_denom" },
  { "setup_alignment_page", "setup_alignment", "display", "roll_degrees" },
  { "setup_mixer_swash_page", "setup_mixer_swash", "config", "ail_direction" },
  { "setup_radio_config_page", "setup_radio_config", "config", "rc_arm_throttle" },
  { "setup_esc_motors_throttle_page", "setup_esc_motors_throttle", "config", "maxthrottle" },
  { "setup_esc_motors_rpm_page", "setup_esc_motors_rpm", "config", "motor_pole_count_0" },
  { "setup_telemetry_page", "telemetry_config", "config", 4 },
}

for index, page in ipairs(PAGES) do
  if not part or (index - 1) % tonumber(parts) + 1 == tonumber(part) then
    local id, key, path = page[1], page[2], { table.unpack(page, 3) }
    newWorld()
    reopenPage(id, true)
    run(60)
    local ui = find(w.page.onSave, "ui")
    local function value(set)
      local t = ui
      for i = 1, #path - 1 do t = type(t) == "table" and t[path[i]] or nil end
      if t and set ~= nil then t[path[#path]] = set end
      return t and t[path[#path]]
    end
    local function change()
      local was = value()
      local now
      if type(was) == "boolean" then now = not was else now = was + 1 end
      value(now)
      ui.dirty = true
      run(3)
      return now
    end
    local session = _G.rfsuite.session
    check(type(session[key]) == "table", id .. ": the session holds its record (control)", key)
    -- A page that reads again puts a table of its own there. The answer can come from the response cache, so the wire does not tell.
    local held
    local function readAgain() return type(session[key]) == "table" and session[key] ~= held end

    local function publishAgain()
      local copy = {}
      for k, v in pairs(session[key]) do copy[k] = v end
      session[key], held = copy, copy
    end

    publishAgain()
    run(60)
    check(readAgain(), id .. ": published again and nothing changed on the page: it reads again")
    check(w.page.canSave() == true, id .. ": and can be saved then")

    local now = change()
    publishAgain()
    run(60)
    check(value() == now and ui.dirty == true, id .. ": published again: the changed value stays", value())
    check(not readAgain(), id .. ": and nothing is read over it")
    check(w.page.canSave() == true, id .. ": and can still be saved")

    -- As the save pipeline does once the settings are stored (invalidateSessionKeys).
    held = session[key]
    Msp().retireRecord(key)
    run(60)
    check(readAgain(), id .. ": stored: the page reads again although it still counts as changed")

    -- Not on Telemetry: its record is one of the connect data, which a short loss leaves in the session.
    if key ~= "telemetry_config" then
      ui.dirty = false
      run(5)
      held = session[key]
      lose(10)
      back("A")
      run(100)
      check(samePage() and readAgain(), id .. ": a lost link and nothing changed: it reads again", samePage())
    end
  end
end
finish()
