-- After a write the record is read back before it is stored. A flight controller that answers fields behind the ones written, as a
-- later firmware can, has stored them; a shorter answer or another byte has not. The Rescue page and the real save. Offline, from
-- the repository root:
--   lua5.3 bin/msp/verify_read_back_length.lua
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("read back length")
local READ, WRITE = 146, 147 -- MSP_RESCUE_PROFILE, MSP_SET_RESCUE_PROFILE

local cases = {
  { "as long as the write", function(r) return r end, true },
  { "two bytes more", function(r) r[#r + 1], r[#r + 2] = 5, 0 return r end, true },
  { "one byte less", function(r) r[#r] = nil return r end, false },
  { "two bytes more, one written byte differs", function(r) r[4] = r[4] ~ 1 r[#r + 1], r[#r + 2] = 5, 0 return r end, false },
  { "no byte at all", function() return {} end, false },
}
for _, case in ipairs(cases) do
  openPage("flight_tuning_advanced_rescue_page", false)
  local ui = assert(find(w.page.onSave, "ui"), "page UI missing")
  ui.config.rescue_level_gain = ui.config.rescue_level_gain + 1
  ui.dirty = true
  assert(run(400, function() return w.queue:isProcessed() end), "the page's reads did not settle")
  local reply, written, readBack = FC.dynamicReply, false, 0
  FC.dynamicReply = function(cmd, data)
    local answer = reply(cmd, data)
    if cmd == WRITE then written = true end
    if cmd == READ and written and readBack == 0 then
      readBack = readBack + 1
      return case[2]({ table.unpack(answer) })
    end
    return answer
  end
  local from = w.cycle
  save()
  outcome()
  FC.dynamicReply = reply
  check(written and readBack == 1, case[1] .. ": written and read back (control)")
  check((got("A", from, { [EEPROM] = true }) ~= "") == case[3], case[1] .. ": " .. (case[3] and "stored" or "not stored"))
end
finish()
