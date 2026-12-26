-- No page writes the connected model's file without saying so, so that the host asks the board first. The pages of a
-- model's settings and the dashboard's have tests of their own, which also save them.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_model_file_save_asks.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/model_file_save_world.lua"))("model file save asks")

local found = scanPages(function(path) return not MODEL_PAGES(path) and not DASHBOARD_PAGES(path) end)
check(found == 1, "the ESC current limit is the only other writer", found)

finish()
