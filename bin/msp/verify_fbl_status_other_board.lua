-- FBL Status stays open over a gap of a second in the link; a longer one closes it. It reads again behind it, also where another
-- flight controller answers then, on the real MSP queue, which keeps a page's requests for the one the page was opened with.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_fbl_status_other_board.lua [--verbose]
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("FBL Status on another flight controller")
local READS = { [247] = true, [101] = true, [70] = true }

local function shown(text)
  local found = false
  local function look(node)
    if type(node) ~= "table" or found then return end
    if node.text == text then found = true return end
    for _, child in pairs(node) do look(child) end
  end
  look(Stubs.lvgl.trees[#Stubs.lvgl.trees])
  return found
end
local function state() return assert(find(w.page.onReload, "state")) end
local function read() return state().values.arming_flags ~= nil and state().values.dataflash_free ~= nil end

for _, board in ipairs({ "A", "B" }) do
  local label = board == "A" and "the same one comes back" or "another one comes"
  openPage("diagnostics_fblstatus_page")
  check(run(200, read), label .. ": read at the opening (control)")
  lose(10)
  check(not read(), label .. ": the figures went with the link")
  local from = w.cycle
  back(board)
  local again = run(400, read)
  check(samePage(), label .. ": the page is still up (control)")
  check(again and got(board, from, READS) == "247 101 70", label .. ": read by itself, each once", got(board, from, READS))
  from = w.cycle
  w.page.onReload()
  check(run(200, read) and got(board, from, READS) == "247 101 70", label .. ": and with Reload", got(board, from, READS))
end
finish()
