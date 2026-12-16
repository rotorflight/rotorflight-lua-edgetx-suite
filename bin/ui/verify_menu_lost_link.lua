-- A lost link takes the tool back to its root from a menu (ui/home.lua returnToRootOnDisconnect), except
-- from a menu that says it stays (`handlesDisconnect` in its definition). This check walks every menu of
-- the tool, the ones made while it runs included, through the real home and menu registry: a theme's
-- settings opened for a model stay, the grid of their pages and each page, also one that has not been
-- built yet and has said nothing itself; every other menu goes back.
--
-- Run from the repository root: lua5.3 bin/ui/verify_menu_lost_link.lua
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

local function find(fn, wanted)
  for i = 1, 250 do
    local name, value = debug.getupvalue(fn, i)
    if not name then return nil end
    if name == wanted then return value end
  end
end

local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
Stubs.clearCard()
Stubs.install(".") FC.install(Stubs) Stubs.reset() FC.reset()
Stubs.installTool()

local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
Home.init({})
for _ = 1, 40 do Stubs.tick() Home.run(0) end
local state = assert(find(Home.run, "state"), "home state missing")
local condition = find(Home.run, "updateRuntimeMenuConditions")
local returnToRoot = assert(find(Home.run, "returnToRootOnDisconnect") or (condition and find(condition, "returnToRootOnDisconnect")),
  "disconnect handler missing")
state.initialLoad = false

-- The menus made while the tool runs, put where the registry puts them.
local menu = state.menu
local job = assert(loadfile("src/rfsuite/app/lib/dashboard_builder.lua"))().newThemeMenuBuild()
for _ = 1, 200 do if job.step() then break end end
assert(job.menus, "the theme menus were not made (instrument)")
for id, def in pairs(job.menus) do menu.menus[id] = def end

-- The page module is none on a menu; the pages answer for themselves (verify_home_owned_frame.lua).
for i = 1, 200 do
  local name = debug.getupvalue(returnToRoot, i)
  if not name then break end
  if name == "getActivePageModule" then debug.setupvalue(returnToRoot, i, function() return nil end) end
end

local ids = {}
for id in pairs(menu.menus) do ids[#ids + 1] = id end
table.sort(ids)
local stayed, left, standard = 0, 0, 0
for _, id in ipairs(ids) do
  menu.currentMenuId = id
  menu.breadcrumbStack = {}
  _G.rfsuite.session.dashboardEditTarget = { mcuId = "0123456789ABCDEF01234567" }
  returnToRoot()
  local grid = string.match(id, "^settings_dashboard_model_%x+_") ~= nil
  if string.match(id, "^settings_dashboard_settings_%x+_") then standard = standard + 1 end
  if grid then
    stayed = stayed + 1
    check(menu.currentMenuId == id, id .. ": a model's grid or page stays when the link is lost")
  else
    left = left + 1
    check(menu.isRoot(), id .. ": goes back to the root when the link is lost")
  end
end
check(stayed > 0 and standard == stayed, "each menu of a theme's settings is there for a model and for the standard values (" .. stayed .. ", " .. standard .. ")")
check(left > 50, "the tool's other menus were walked (" .. left .. ")")

Stubs.releaseCard()
print(string.format("%d checks, %d failures; %d menus stay, %d go back", checks, failures, stayed, left))
if failures > 0 then os.exit(1) end
