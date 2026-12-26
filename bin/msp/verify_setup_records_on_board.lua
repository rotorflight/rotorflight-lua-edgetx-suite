-- The set-up pages send their complete records in their order, and only what the pilot changed differs.
-- Offline, from the repository root:  lua5.3 bin/msp/verify_setup_records_on_board.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_link_world.lua"))("setup records")

-- Alignment sends the complete accepted board and sensor records in their original order.
do
  openPage("setup_alignment_page")
  local ui = find(w.page.onSave, "ui")
  ui.display.roll_degrees = -20
  local from = w.cycle
  save()
  run(400, function() return Pipeline().hasOutcome() end)
  local commands = { [39] = true, [220] = true, [EEPROM] = true, [REBOOT] = true }
  check(got("A", from, commands) == "39 220 250 68", "alignment: exact record, commit and reboot order", got("A", from, commands))
  check(bytes("A", from, 39) == "236,255,0,0,0,0", "alignment: signed roll and untouched board angles")
  check(bytes("A", from, 220) == table.concat(FC.replies[126], ","), "alignment: sensor alignment bytes preserved")
end

-- Static Swashplate edits use one mixer record and the three exact indexed input records.
do
  openPage("setup_mixer_swash_page")
  local ui = find(w.page.onSave, "ui")
  local before = FC.replies[42]
  local expected = {} for i, value in ipairs(before) do expected[i] = value end
  ui.config.swash_type = (expected[6] + 1) % 7
  expected[6] = ui.config.swash_type
  local from = w.cycle
  save()
  run(400, function() return Pipeline().hasOutcome() end)
  local commands = { [43] = true, [171] = true, [EEPROM] = true, [REBOOT] = true }
  check(got("A", from, commands) == "43 171 171 171 250 68", "swashplate: exact changed-type record and reboot order", got("A", from, commands))
  check(bytes("A", from, 43) == table.concat(expected, ","), "swashplate: hidden mixer fields preserved")
  local sent = payloads("A", from, 171)
  check(#sent == 3 and sent[1][1] == 2 and sent[2][1] == 1 and sent[3][1] == 4,
    "swashplate: pitch, roll, collective exact write indexes")
end

-- Configuration saved without a change.
do
  openPage("setup_configuration_page")
  local from = w.cycle
  save()
  run(400, function() return Pipeline().hasOutcome() end)
  local commands = { [11] = true, [91] = true, [37] = true, [EEPROM] = true, [REBOOT] = true }
  check(got("A", from, commands) == "11 91 37 250 68", "configuration: exact write, commit and reboot order", got("A", from, commands))
  check(bytes("A", from, 11) == table.concat(FC.replies[10], ","), "configuration: craft name bytes unchanged")
  check(bytes("A", from, 91) == table.concat({ FC.replies[90][1], FC.replies[90][2] }, ","),
    "configuration: two writable advanced bytes unchanged")
  check(bytes("A", from, 37) == table.concat(FC.replies[36], ","), "configuration: all feature bits unchanged")
end

-- Accepted positive control: a changed port writes exactly its nine-byte record,
-- while the other ports and the receiver record remain untouched.
do
  openPage("setup_ports_page")
  local rows = find(w.page.onSave, "ui").portsWorking
  local row = assert(rows[2], "serial control needs two ports")
  assert(not row.receiver_locked, "control port is a receiver")
  row.gps_baud_index = (row.gps_baud_index + 1) % 16
  local mask = row.function_mask
  local expected = table.concat({ row.identifier, mask & 255, (mask >> 8) & 255,
    (mask >> 16) & 255, (mask >> 24) & 255, row.msp_baud_index, row.gps_baud_index,
    row.telem_baud_index, row.blackbox_baud_index }, ",")
  local from = w.cycle
  save()
  run(400, function() return Pipeline().hasOutcome() end)
  local commands = { [55] = true, [EEPROM] = true, [REBOOT] = true }
  check(got("A", from, commands) == "55 250 68", "ports: one changed record, commit and reboot", got("A", from, commands))
  check(bytes("A", from, 55) == expected, "ports: exact nine bytes preserving untouched fields", bytes("A", from, 55))
end

finish()
