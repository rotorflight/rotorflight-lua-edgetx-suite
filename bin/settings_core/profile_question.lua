-- For a test whose stand-in for the queue scripts the records of a page one by one: the reader of the pages
-- (lib/settings_core/record_reader.lua) also asks the flight controller which profile is active, before the records of a profile
-- and behind them. Those two questions are answered here at once, with the profile of the test's own lib/profile.lua, and do not
-- stand in the queue's `entries`; nor does a marker, which the reader asks for where a stop left it open whether one of the two
-- is out. A handler of a record that was stopped behind its own part goes on in the page's next pass. What the reader makes of the answers is held by bin/settings_core/verify_record_reader.lua and
-- bin/flight_tuning/verify_profile_of_the_values.lua.
--   local answersProfile = dofile("bin/settings_core/profile_question.lua")
--   in loadScript: return answersProfile(relative, assert(loadfile("src/rfsuite/" .. relative)))
local STATUS = 101
return function(relative, chunk)
  if relative ~= "lib/settings_core/record_reader.lua" then return chunk end
  return function(...)
    local reader = chunk(...)
    local admit = reader.admit
    reader.admit = function(ui)
      local result = admit(ui)
      local pending = ui.runtime and ui.runtime.readPending
      local message = pending and pending.step.message
      if not message or message.__told or not pending.reads[pending.step.index].once then return result end
      local entries = pending.msp.getState().queue.entries
      for i = #entries, 1, -1 do if entries[i] == message then table.remove(entries, i) end end
      local profile = loadScript(_G.rfsuite.paths.core .. "/lib/profile.lua")()
      profile.setSessionPidProfile = profile.setSessionPidProfile or function() end
      profile.setSessionRateProfile = profile.setSessionRateProfile or function() end
      local answer = { table.unpack(message.simulatorResponse) }
      local active = (profile.getLive() or 1) - 1
      if message.command == STATUS then answer[24], answer[26] = active, active end
      message.processReply(message, answer)
      message.__told = true -- stopped in it, the next pass answers once more
      return result
    end
    return reader
  end
end
