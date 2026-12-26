-- A page that names a state while it loads (`getViewState`, docs/reference/page-states.md) is built on a later pass. One
-- pass is one call with an instruction limit. The host lets the background work step aside for a build, but not for a
-- second one in a row, so a page that asks for its build from inside `getViewState` gets both into one call. In the tool
-- opened from the dashboard a new page is drawn a pass later anyway, so the tool started on its own is looked at here.
-- Audio Events > Link draws the most rows of all pages; its build has to stand alone. Offline, from the repository root:
--   lua5.3 bin/ui/verify_long_page_passes.lua

local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()

local LINK = "settings_audio_events_link_page"

-- ─── Link in the tool: the pass that builds it does no background work ──────────────────────────
-- `atOnce`: the page asks for its build while it names its state, which is the fault looked for.
local function openLink(atOnce)
  boot()
  local menu = state.menu
  assert(menu.openRootEntry("system", "settings") and menu.openEntry("audio") and menu.openEntry("audio_events"), "the menu refused Audio Events")
  local function passes(n, stop)
    for _ = 1, n do
      Stubs.tick()
      Home.run(0)
      if stop and stop() then return true end
    end
    return false
  end
  passes(20)
  local Events = assert(find(Home.run, "Events"), "the tool holds no event tasks")
  local wakeup, ticks = Events.wakeup, 0
  Events.wakeup = function(...) ticks = ticks + 1 return wakeup(...) end
  for _, entry in ipairs(menu.menus[menu.getCurrentMenuId()].pages) do
    if entry.menuId == LINK then state.pendingMenuOpen = entry.id end
  end
  assert(passes(10, function() return menu.getCurrentMenuId() == LINK end), "Link did not open")
  local page = assert(assert(find(Home.run, "getActivePageModule"), "no way to the page")(), "no page module")
  if atOnce then
    local view = page.getViewState
    page.getViewState = function(requestRebuild, ...)
      local answer = view(requestRebuild, ...)
      if answer then requestRebuild() end
      return answer
    end
  end
  local builds, shared, seen, build = 0, 0, 0, page.build
  page.build = function(...) builds = builds + 1 return build(...) end
  for _ = 1, 30 do
    local before, drawn = ticks, builds
    passes(1)
    if builds > drawn and ticks > before then shared = shared + 1 end
    seen = seen + ticks - before
  end
  Events.wakeup, page.build = wakeup, build
  return builds, shared, seen
end

local builds, shared, seen = openLink()
check(builds >= 1, "Link is drawn after its load", builds)
check(seen > 0, "the background work runs meanwhile (control)", seen)
check(shared == 0, "no pass builds Link and does the background work", shared)
builds, shared = openLink(true)
check(shared > 0, "a page that asks for its build at once is found (control)", builds .. " " .. shared)

-- ─── In the source: no page asks for a build while it names its state ───────────────────────────
-- A call inside a function of its own is a later answer and is fine.
local function asksAtOnce(source)
  source = string.gsub(source, "%-%-[^\n]*", "")
  for indent, name, body in string.gmatch("\n" .. source, "\n([ \t]*)function [%w_]+[.:]getViewState%(%s*([%w_]*)[^\n]*(.-\n)%f[%w]") do
    local _ = indent
    if name ~= "" and name ~= "_" then
      local depth = 0
      for line in string.gmatch(body, "[^\n]+") do
        local call = string.find(line, "%f[%w_]" .. name .. "%(") ~= nil
        if string.find(line, "function%s*%(") then depth = depth + 1 end
        if call and depth == 0 then return true end
        if depth > 0 and string.find(line, "^%s*end") then depth = depth - 1 end
      end
    end
  end
  return false
end
local at = "\nfunction M.getViewState(rebuild)\n  %s\n  return 'waiting'\nend\nlocal x = 1\n"
check(asksAtOnce(string.format(at, "rebuild()")), "a call while the state is named is found (control)")
check(not asksAtOnce(string.format(at, "ui.press = function()\n    rebuild()\n  end")), "one in a later answer is not (control)")
local files, list = 0, io.popen("find src/rfsuite/app -name '*.lua'")
for path in list:lines() do
  local file = assert(io.open(path, "rb"))
  local source = string.gsub(file:read("a"), "\r", "")
  file:close()
  if string.find(source, "getViewState", 1, true) then
    files = files + 1
    check(not asksAtOnce(source), path .. ": asks for its build while it names its state")
  end
end
list:close()
check(files > 50, "the pages that name a state were read", files)

finish()
