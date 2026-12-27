-- The save pipeline leaves memory with the tool, or with the save that is still running when the tool closes.
-- On the real dashboard, tool, pipeline and queue. Offline, from the repository root:
--   lua5.3 bin/msp/verify_save_pipeline_memory.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/board_world.lua"))("save pipeline memory")

local function held() return _G.rfsuite.modules[_G.rfsuite.paths.core .. "/tasks/msp/save_pipeline.lua"] ~= nil end
local function closeTool()
  w.full = false
  assert(run(60, function() return not pageOpen() end), "the tool did not close")
end

newWorld()
check(not held(), "the dashboard alone holds no save pipeline (control)")
reopenPage("flight_tuning_pids_page")
check(held(), "the tool holds the save pipeline (control)")
closeTool()
run(20)
check(not held(), "closed without a save: the save pipeline leaves memory")

reopenPage("flight_tuning_pids_page")
editPids()
w.mute[EEPROM] = true
local from = w.cycle
save()
assert(run(300, function() return got("A", from, { [202] = true }) ~= "" end), "the save did not start")
closeTool()
run(20)
check(held() and _G.rfsuite.tasks.savePipeline.run ~= nil, "closed during a save: the save pipeline stays")
w.mute[EEPROM] = nil
run(600)
check(string.find(got("A", from, { [EEPROM] = true }), "250", 1, true) ~= nil and _G.rfsuite.tasks.savePipeline.run == nil, "the dashboard ends the save")
check(not held(), "the ended save: the save pipeline leaves memory")

reopenPage("flight_tuning_pids_page")
editPids()
from = w.cycle
save()
run(400)
check(got("A", from, { [202] = true, [EEPROM] = true }) == "202 250", "the tool opened again saves as before", got("A", from, { [202] = true, [EEPROM] = true }))

finish()
