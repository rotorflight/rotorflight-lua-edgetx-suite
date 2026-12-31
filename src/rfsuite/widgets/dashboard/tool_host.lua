-- The suite's tool, opened from the dashboard widget and run inside it.
--
-- EdgeTX gives a widget no way to start a tool script, so the dashboard does not start one: it
-- loads `ui/home.lua` into its own Lua state and drives it from `widget.refresh` for as long as
-- it is open. `ui/home.lua` returns `{ init, run }`, the same contract the radio drives a tool
-- script with, and paints itself with lvgl.clear() and lvgl.build(), so a fullscreen widget can
-- carry it unchanged. Opened with `init({ hosted = true })`, it leaves alone what the dashboard
-- in this state already owns -- the module cache, the event runner, the card sink, the audio
-- engine and the global table -- and it shares the dashboard's MSP runtime rather than bringing
-- a second one, so there is one client on the link and the connect chain is not run again.
--
-- Two things differ from the tool script, and both are the radio's rather than this file's:
--
--   * A widget call is stopped at the instruction limit; the tool script, which a colour radio
--     runs in a Lua state of its own, is not. EdgeTX raises that stop once per call and lets the
--     rest of the call run, so it is caught by the innermost pcall around the code it lands in.
--     For a page that builds a lot that is the build guard in ui/home.lua, which builds the page
--     again on the next pass, a few passes in a row at most, before it shows the page as one that
--     cannot be drawn: a build that fits in what a pass leaves it completes there, and a build
--     that is above the limit on its own does not open here at all. A page's wakeup is stopped the same way
--     and called again on the next pass, so a page that spreads its work over its wakeups has to
--     keep each of them within what a pass leaves. A stop that escapes ui/home.lua reaches the
--     step below, which runs the tool again on the next pass and gives up after CPU_GIVE_UP in a
--     row; a raise that escapes that catch reaches the widget's entry point, which backs off as
--     it does for any other pass (src/widgets/rfsuite/main.lua).
--   * The tool's modules stay in this state's module cache after the tool is closed. The
--     dashboard's own modules are in the same cache, so the cache cannot be emptied; only the
--     entries the dashboard never uses -- the pages and the tool's interface -- are dropped.
--
-- What the tool loads is loaded as the tool script loads it, because the tool script's loader is
-- not the radio's: src/main.lua puts a wrapper over loadScript that reads the bytecode beside a
-- file when it is current and keeps a shared module's chunk for as long as the tool runs. The
-- pages load themselves and most of what they use with loadScript(path, "t") and rely on that
-- wrapper; without it every page here, and every file it loads that way, would be compiled from
-- source on every visit, and the bytecode the radio writes beside each file never read back. The
-- same loader is therefore put in place while the tool is open and taken away when it closes
-- (see installLoader below).
--
-- The tool is closed by its own closing sequence wherever that can still run: the back key at
-- the top of its menu, the model arming, and fullscreen being left. Arming closes it because
-- while it is open it runs in place of the dashboard's pass, and the dashboard's pass is what
-- makes the callouts. A widget sent to the background cannot paint and is dropped at once; its
-- pages are still released on the way out (see finish). A save the tool started is not ended by
-- the close: one that restarts the flight controller is dismissed as Back dismisses it (see
-- leaveSave), and the dashboard drives it on to its end (driveLeftSave in
-- widgets/dashboard/runtime.lua).
--
-- Loaded on the first press that opens the tool, never on a pass that does not.

local M = {}

local BASE_PATH = _G.rfsuite.paths.core .. "/"
local HOME_PATH = BASE_PATH .. "ui/home.lua"

-- The module cache entries the tool brings and the dashboard does not use. Dropped on close.
local TOOL_PREFIXES = { BASE_PATH .. "app/", BASE_PATH .. "ui/" }

-- How many instruction-limit stops in a row a phase may take before the tool is given up on. Only
-- a stop that escapes ui/home.lua counts here (its page build and page wakeup catch their own); a
-- phase that is stopped every time is not going to finish, and retrying it for ever would leave
-- the widget showing nothing.
local CPU_GIVE_UP = 12

-- Free radio memory in kB below which an open collects before it loads, and a close before the
-- dashboard is built again: the helicopter setup's warning level
-- (app/pages/helicopter_setup/controller.lua, MEMORY_WARN_KB).
local LOW_FREE_KB = 350

-- Free radio memory in kB from which a tool is opened on top of the last one's garbage: what counts as low, and the
-- 680 kB the dearest visit took on a TX15 (load included). With less, or with no figure, that garbage is collected first.
local ENOUGH_FREE_KB = 1050

-- The last closed tool's own tables, held weakly. Kept here, not on the widget: the heap belongs to
-- this Lua state, which every dashboard widget shares and which outlives a recreated widget.
local toolLeft = nil

-- While the dashboard's passes return it: when that began, and what it has cost so far (returnShare).
local returning = nil

local requireModule = (_G.rfsuite and _G.rfsuite.require) or function(path)
  local fullPath = string.sub(path, 1, 1) == "/" and path or (BASE_PATH .. path)
  local chunk = loadScript(fullPath, "t")
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local Log = requireModule("lib/log.lua")

local function hostLog(msg, level)
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.widget", msg, level or "info")
  end
end

-- A transition, with what this state and the radio have left at that moment: the tool runs in
-- the dashboard's Lua state, so the line when it is up and the line after it has closed say what
-- the visit took and what it left behind; the dashboard's own state line is the reading before.
local function hostLogTransition(msg)
  if Log and type(Log.resources) == "function" then
    local ok, text = pcall(Log.resources)
    if ok and type(text) == "string" then msg = msg .. ", " .. text end
  end
  hostLog(msg)
end

-- A step of an open or a close. Called behind the dashboard's cached flag, so that with the log off
-- a press pays one table read and builds no text. The sample is taken as the transition's is: a
-- step of the close runs before the dashboard is handed back, and a failed sample must not stop it.
local function hostStep(msg)
  if Log and type(Log.emit) == "function" then
    if type(Log.resources) == "function" then
      local ok, text = pcall(Log.resources)
      if ok and type(text) == "string" then msg = msg .. ", " .. text end
    end
    pcall(Log.emit, "rfsuite.widget.tool", msg, "debug")
  end
end

-- Free radio memory in kB, or nil where the platform does not report it: the simulator answers
-- with a constant 1000 bytes, so a figure under 4 kB is no measurement (lib/log.lua,
-- MEM_FREE_FLOOR_KB; app/pages/helicopter_setup/controller.lua, MEMORY_FLOOR_KB).
local function freeMemoryKb()
  if type(getAvailableMemory) ~= "function" then return nil end
  local ok, bytes = pcall(getAvailableMemory)
  local kb = ok and type(bytes) == "number" and math.floor(bytes / 1024 + 0.5) or nil
  if kb and kb >= 4 then return kb end
  return nil
end

local function memoryLow()
  local free = freeMemoryKb()
  return free ~= nil and free < LOW_FREE_KB
end

-- What a close leaves to the radio's collector. The close runs no full collection unless free memory is low (see finish), and
-- the radio's per-pass step returns the closed tool only when a collector cycle has found it dead --
-- one or two cycles, since a part the running cycle had already marked survives
-- that cycle. The tool's own tables, held in a weak table, say when: the collector clears an entry
-- exactly when it finds that table unreachable, and frees its memory over the sweep that follows.
-- An open inside that sweep does not wait for it unless free memory is low. No Lua runs inside the
-- collector for it: a finaliser would run in the radio's per-pass collector step, outside any
-- widget call, where an error it raises -- a failed allocation, say -- escapes the collector and
-- ends every widget for the session (luaDoGc). The heap figure cannot say it either: modules that
-- stay loaded grow it.
-- Only what the collector can take: a string or a number in a weak table stays for ever.
local function watched(left, value)
  local kind = type(value)
  if left ~= nil and (kind == "table" or kind == "function" or kind == "userdata") then
    left[#left + 1] = value
  end
end

--- Whether the last closed tool is still waiting for the radio's collector.
function M.garbagePending()
  return toolLeft ~= nil and next(toolLeft) ~= nil
end

local function modelArmed()
  local Armed = requireModule("lib/armed.lua")
  return type(Armed) == "table" and type(Armed.isArmed) == "function" and Armed.isArmed() == true
end

-- `took` and `from` are the ticks of the share that ended the marking and the heap before it. That share is told apart from
-- the dearest of the others, which mark or free: what is slow on a radio, and whether it can be divided, is read off the two.
local function endReturn(how, took, from)
  local r = returning
  returning, _G.rfsuite.returnTool = nil, nil
  if r == nil or not _G.rfsuite.logSteps then return end
  local line = string.format("closed tool %s %.0f ms after the close: %d steps in %d passes, %.0f ms, "
    .. "dearest %.0f ms (lua %.0f -> %.0f kB)", how, (getTime() - r.at) * 10, r.steps, r.passes, r.spent * 10, r.longest * 10, r.from, r.to)
  if took then
    line = line .. string.format("; the last one ended the marking, %.0f ms (lua %.0f -> %.0f kB)", took * 10, from,
      collectgarbage("count"))
  end
  hostStep(line)
end

-- One pass's share in returning the closed tool, so that a tool opened again soon finds it gone. Published as
-- rfsuite.returnTool while one is waiting; the dashboard asks for steps behind the state half of a pass, never on one that builds.
-- A pass that has read the telemetry takes none: it is the dearest of a connected dashboard, and what EdgeTX asks the scene
-- behind it runs on the same instruction limit. A share costs less than the read, so the dearest pass has only the first
-- questions here on top.
-- The radio's own step takes many passes for a cycle, and one step of it is priced by Lua's count of objects, not by what the
-- radio's free() needs for each. So the smallest step there is, and the clock behind every one: a share is 48 steps, or ends
-- with the one that reaches 20 ms (2 ticks). One step cannot be divided, the end of the marking, and it may take longer. Once
-- the tool is found dead the rest, the sweep, is the radio's as before. Stopped half way, a share leaves nothing to repair.
-- One needs a value of the arming sensor that says "disarmed" and was written to it behind the close, within the last 3.5 s:
-- by default Rotorflight sends it about every 3 s while it stands and within 0.2 s of a change. No sensor, no link, or one
-- that has fallen silent: no share, since most readers answer "not armed" there as well. Once anybody has seen the model
-- armed it is over for this closed tool.
-- With `lookOnly` it takes no step and only notes the touch and the arming: for a pass that has read the telemetry, and at
-- the start of one with a touch, which may end before the share. An arming that came and went between two calls, off screen
-- for one, shows in the MSP runtime's count of them (passNews).
local function returnShare(widget, touchState, lookOnly)
  local clock, collect = getTime, collectgarbage
  local r, now = returning, clock()
  if r == nil then _G.rfsuite.returnTool = nil return end
  if touchState ~= nil then r.touched = now end
  if not M.garbagePending() then return endReturn("gone") end
  -- 30 s behind the close something holds it, a save that runs on for one: the rest is left to the radio.
  if now - r.at > 3000 then return endReturn("still held") end
  local MspRuntime = requireModule("tasks/msp/runtime.lua")
  if type(MspRuntime) ~= "table" or type(MspRuntime.armedReading) ~= "function" then return end
  local _, _, armed, armings = MspRuntime.passNews()
  armed = armed or armings ~= r.armings or widget.state.armed == true
  local ready = not lookOnly and widget.built == true and widget._job == nil
  if ready and not armed then
    local current, fresh
    armed, current, fresh = MspRuntime.armedReading()
    -- A frame from before the close can wait in the queue and be written once the dashboard passes again: nothing counts in
    -- the first second it stands. "Fresh" holds 0.32 s behind the writing, which is added to the age.
    r.standsAt = r.standsAt or now
    if armed ~= false or not current then r.disarmedAt = nil
    elseif fresh and now - r.standsAt > 100 then r.disarmedAt = now - 32 end
  end
  if armed then return endReturn("left to the radio, the model armed,") end
  if not ready or r.disarmedAt == nil or now - r.disarmedAt > 350 then return end
  if widget.inflightFullscreen == true or (r.touched ~= nil and now - r.touched < 100) then return end
  local left, from, steps, took = toolLeft, collect("count"), 0
  repeat
    collect("step")
    steps, took = steps + 1, clock() - now
  until took >= 2 or steps >= 48 or next(left) == nil
  r.passes, r.steps, r.spent = r.passes + 1, r.steps + steps, r.spent + took
  if next(left) == nil then return endReturn("gone", took, from) end
  if took >= r.longest then r.longest, r.from, r.to = took, from, collect("count") end
end

-- Before a tool loads: one or two previous visits' garbage may still be there. It is collected first when free memory is
-- low, and where the new tool would not fit on top of it. That collect holds the screen, for seconds on a radio, so with
-- memory enough the tool opens at once and the radio returns the garbage meanwhile. It runs once per open, before anything
-- is loaded.
local function collectLeftGarbage()
  local pending, free = M.garbagePending(), freeMemoryKb()
  endReturn(pending and "not yet gone" or "gone")
  if (pending and (free == nil or free < ENOUGH_FREE_KB)) or (free ~= nil and free < LOW_FREE_KB) then
    local before = collectgarbage("count")
    collectgarbage("collect")
    -- A full collection returns every dead object; whatever of the last tool is still held after
    -- it is not garbage, and no later open waits for it.
    toolLeft = nil
    if _G.rfsuite.logSteps then
      hostStep(string.format("garbage collected before the load (%s): lua %d -> %d kB",
        pending and "the last close's, not yet returned" or "free memory low", math.floor(before + 0.5),
        math.floor(collectgarbage("count") + 0.5)))
    end
  elseif toolLeft ~= nil and _G.rfsuite.logSteps then
    hostStep(pending and "garbage of the last close not yet returned, memory enough to open on top of it"
      or "garbage of the last close already returned")
  end
  toolLeft = nil
end

local function isCpuLimit(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

-- The tool's work runs under the widget's event context: the MSP queue then bounds its loops by
-- count rather than by time, which is what a call that can be stopped needs, and the event runner
-- stays on the one task list this state has already worked through.
local function callInWidgetContext(fn, ...)
  local root = _G.rfsuite
  root.session = root.session or {}
  local previous = root.session.event_context
  root.session.event_context = "widget"
  local ok, result = pcall(fn, ...)
  root.session.event_context = previous
  return ok, result
end

-- A page's own module file. The page registry holds the module for as long as it wants it, so
-- its chunk is not kept: kept, the bytecode of every page opened would stay until the tool
-- closes. The same rule as the tool script's loader (src/main.lua); the other files under
-- app/pages/ are kept and listed for releaseChunksUnder, both answered by one search.

-- The tool script's loader, for as long as the tool is open: the suite's load mode in place of
-- the one a caller passed, and every chunk but a page's kept until the tool closes. The global
-- table of this state is shared with every other widget on the radio, so only the suite's own
-- files go through it; any other path reaches the radio's loader exactly as it was asked for.
-- A copy left behind once the tool has closed -- held by a caller, or under a wrapper another
-- widget put over it -- passes every call through.
local function installLoader(host)
  local original = _G.loadScript
  local chunks = {}
  -- The kept chunks of files under app/pages/: releaseChunksUnder walks only these.
  local pageChunkPaths = {}
  local function load(path, mode)
    if host.loader ~= load or type(path) ~= "string" or string.sub(path, 1, #BASE_PATH) ~= BASE_PATH then
      return original(path, mode)
    end
    local chunk = chunks[path]
    if chunk then return chunk end
    local root = _G.rfsuite
    local err
    chunk, err = original(path, (root and root.loadMode) or mode)
    if chunk then
      local inPages = string.find(path, "/app/pages/", 1, true) ~= nil
      if not (inPages and string.sub(path, -9) == "/page.lua") then
        if inPages then pageChunkPaths[path] = true end
        chunks[path] = chunk
      end
    end
    return chunk, err
  end
  host.loader = load
  host.chunks = chunks
  host.originalLoadScript = original
  _G.loadScript = load

  -- The page registry's hook for letting go of a page area's chunks (visitMenu in
  -- app/pages/init.lua), for this loader's cache; src/main.lua publishes the same function for
  -- the tool started from the Tools menu. Taken back in removeLoader.
  local utils = _G.rfsuite and _G.rfsuite.utils
  if type(utils) == "table" then
    local function releaseChunksUnder(prefix)
      local released = 0
      if type(prefix) ~= "string" or prefix == "" then return released end
      for path in pairs(pageChunkPaths) do
        if string.sub(path, 1, #prefix) == prefix then
          -- The chunk goes before its entry, and a load lists a path before it keeps the chunk:
          -- the CPU limit can stop this state between any two writes, and the worst it leaves
          -- is an entry with no chunk, never a kept chunk that no later release can find.
          if chunks[path] ~= nil then released = released + 1 end
          chunks[path] = nil
          pageChunkPaths[path] = nil
        end
      end
      return released
    end
    host.releaseChunksUnder = releaseChunksUnder
    utils.releaseChunksUnder = releaseChunksUnder
  end
end

-- Puts back the function installLoader replaced, unless something has been put over it since;
-- the copy then passes through. The kept chunks are let go either way.
local function removeLoader(host)
  local load = host.loader
  if load == nil then return end
  host.loader = nil
  if _G.loadScript == load then
    _G.loadScript = host.originalLoadScript
  end
  local chunks = host.chunks
  host.chunks = nil
  for path in pairs(chunks) do
    chunks[path] = nil
  end
  local utils = _G.rfsuite and _G.rfsuite.utils
  if type(utils) == "table" and host.releaseChunksUnder ~= nil and utils.releaseChunksUnder == host.releaseChunksUnder then
    utils.releaseChunksUnder = nil
  end
  host.releaseChunksUnder = nil
end

-- `left`, where given, collects what was dropped for the close's weak watch (toolLeft, see finish).
local function dropToolModules(left)
  local modules = _G.rfsuite and _G.rfsuite.modules
  if type(modules) ~= "table" then return 0 end
  local dropped = 0
  for path in pairs(modules) do
    for i = 1, #TOOL_PREFIXES do
      local prefix = TOOL_PREFIXES[i]
      if string.sub(path, 1, #prefix) == prefix then
        watched(left, modules[path])
        modules[path] = nil
        dropped = dropped + 1
        break
      end
    end
  end
  return dropped
end

-- A save that restarts the flight controller holds the page, and Back on it dismisses it once the
-- settings are stored: the save then finishes without a screen and reports when its page is entered
-- again. The close takes the screen away without that press, so it dismisses the save the same way
-- (tasks/msp/save_pipeline.lua, dismissWhenStored), and the dashboard drives it to its end
-- (driveLeftSave in widgets/dashboard/runtime.lua). A save that does not restart the flight
-- controller is left as Back leaves it, and so is an outcome already on screen. Asked when a close
-- this host starts begins (fullscreen left, the model armed), since a reply can end the save during
-- the closing sequence, and again in finish for every way out, the pilot's own close and those that
-- skip that sequence included.
local function toSavePipeline(name)
  local pipeline = _G.rfsuite and _G.rfsuite.tasks and _G.rfsuite.tasks.savePipeline
  if type(pipeline) ~= "table" or pipeline.run == nil then return end
  local SavePipeline = requireModule("tasks/msp/save_pipeline.lua")
  if type(SavePipeline) == "table" and type(SavePipeline[name]) == "function" then
    pcall(SavePipeline[name])
  end
end

local function leaveSave()
  toSavePipeline("dismissWhenStored")
end

-- The tool loaded the save pipeline for its pages. Without a save to finish it goes with the tool; with one it
-- goes when the dashboard has driven that to its end (driveLeftSave).
local function releaseSavePipeline()
  local modules = _G.rfsuite and _G.rfsuite.modules
  local SavePipeline = modules and modules[_G.rfsuite.paths.core .. "/tasks/msp/save_pipeline.lua"]
  if type(SavePipeline) == "table" and type(SavePipeline.release) == "function" then
    pcall(SavePipeline.release)
  end
end

-- The tool opened again while such a dismissal still waits for the EEPROM commit shows the run
-- once more, so the request is withdrawn (reclaim) before the tool's first build: the save then
-- reports in the notice on this screen, whatever page the tool opens on, instead of being held for
-- its page.
local function reclaimSave()
  toSavePipeline("reclaim")
end

-- The first part of `finish`: the tool's screen and its pages. Run again from its start where the instruction limit stops
-- it, so everything in here can be done twice.
local function letGo(widget, host)
  widget._toolHost = nil
  -- The tool's screen before its pages: EdgeTX asks the controls on the screen for their state right
  -- behind this call, and one that raises there -- its page has just let go of what it reads --
  -- disables the widget. The dashboard is owed first: a stop behind the clear must not leave an empty
  -- screen marked as built. After the closing sequence only its closing screen stands, which asks
  -- nothing and stays until the dashboard is drawn.
  widget._job = nil
  widget.built = false
  widget.renderKey = nil
  if host.home ~= nil and not host.closed and lvgl and type(lvgl.clear) == "function" then
    -- The pages are let go whatever comes of it.
    local ok, err = pcall(lvgl.clear)
    if not ok then ok, err = pcall(lvgl.clear) end
    if not ok then hostLog("the tool's screen could not be cleared: " .. tostring(err), "warn") end
    host.cleared = ok
  end

  -- The pages next, while everything their onClose may touch is still in place: a page switches
  -- its override off or rolls back a live change only there, and a tool dropped without the
  -- closing sequence -- abandoned, given up at the instruction limit, or stopped by an error --
  -- would otherwise leave that change on the flight controller with nothing in this state able to
  -- take it back. The writes it queues are sent by the dashboard's own MSP tick. A tool that went
  -- through its closing sequence has released them already, and this finds nothing to do.
  local home = host.home
  if type(home) == "table" and type(home.releasePages) == "function" then
    -- Stopped part way (the instruction limit), it is called again at once: nobody can let the pages go after this.
    if not callInWidgetContext(home.releasePages) then callInWidgetContext(home.releasePages) end
  end
end

-- Hand the screen and the globals back to the dashboard. Safe to run in any phase. `outcome` is what
-- the close means for a visit from the rolling menu (views.lua, `toolClosed`): "back" returns to its
-- place, "failed" does too and says the page could not be opened, anything else forgets the place.
local function finish(widget, reason, outcome)
  local host = widget._toolHost
  if host == nil then return end

  -- EdgeTX stops a call once and lets the rest of it run. Stopped before this line, nothing has been touched, and the next call
  -- drops the tool. Whatever ends the second try, the rest is still put back below.
  if not pcall(letGo, widget, host) then pcall(letGo, widget, host) end

  leaveSave()
  -- Dropped without its closing sequence, a save that still asked for the flight controller ends with its page.
  toSavePipeline("endUnsent")

  -- The radio's colours, which the tool wrote over with the colour scheme when it opened: the
  -- dashboard and the radio's own screens are drawn in them again from here (lib/theme_slots.lua).
  local ThemeSlots = requireModule("lib/theme_slots.lua")
  if type(ThemeSlots) == "table" and type(ThemeSlots.restore) == "function" then
    local ok, err = pcall(ThemeSlots.restore, "hosted tool closed (" .. tostring(reason) .. ")")
    -- A stopped restore keeps its rows -- and, stopped before the colours were all back, its finaliser and its
    -- marker (lib/theme_slots.lua); the widget's next refresh calls it again (src/widgets/rfsuite/main.lua).
    if not ok then
      widget._themeRestoreOwed = true
      hostLog("theme slots not restored on close, owed to the next pass: " .. tostring(err), "warn")
    end
  end

  removeLoader(host)

  local MspRuntime = requireModule("tasks/msp/runtime.lua")
  if MspRuntime and type(MspRuntime.detach) == "function" then
    pcall(MspRuntime.detach, "tool")
  end
  -- The tool names the queue's default client after each page it opens and after itself on its
  -- way out. Left so, a request the dashboard queues without naming a client would be filed under
  -- the tool's name, and the next close of the tool would clear it from the queue.
  if host.snapshot and MspRuntime and type(MspRuntime.setDefaultClient) == "function" then
    pcall(MspRuntime.setDefaultClient, host.defaultClient or "default")
  end

  -- Loading ui/home.lua replaces the save function and init() replaces the preferences table.
  -- The dashboard reads both through the global table, so the values it had are put back; a
  -- setting the tool saved reaches the dashboard through its own reload of the settings file.
  local root = _G.rfsuite
  if root and host.snapshot then
    root.preferences = host.preferences
    root.savePreferences = host.savePreferences
  end

  -- A dialog still on screen would otherwise keep its handlers, and through them
  -- the closed tool, in the widget's Lua state. Clear directly without loading a module.
  if root and root.confirmDialogSlot then
    root.confirmDialogSlot.pending = {}
  end

  -- What the close leaves to the collector is watched as a whole: the tool's own tables and every
  -- module it drops from the cache. While the tool was open the cache was a second way to those
  -- modules, so the running cycle may have marked them through it while it had not yet reached the
  -- tool's own tables; they then outlive those by a cycle. A load that failed has left a part of
  -- the tool as well; a close before the load began (no snapshot) leaves nothing to wait for.
  local left = host.snapshot and { host, host.home } or nil
  local dropped = dropToolModules(left)
  releaseSavePipeline()
  -- ui/palette.lua publishes itself as rfsuite.palette for the tool's pages; nothing of the
  -- dashboard reads it, so the closed tool's palette and its icon cache go with its modules.
  if root then
    watched(left, root.palette)
    root.palette = nil
  end
  if _G.rfsuite.logSteps then hostStep("tool modules dropped: " .. tostring(dropped)) end

  widget._cachedFullscreenKey = nil
  -- No full collection here, unless free memory is low. This runs inside the one widget call the
  -- pilot is waiting on, and a full collect of this state is not counted by the instruction hook:
  -- on a radio it took 0.4 to 4.5 s with the closing screen frozen. What the tool left is collected
  -- over the passes that follow, within one or two collector cycles: by the radio, which steps this
  -- state's collector on every GUI pass (luaDoGc), and by the dashboard's shares (returnShare). A tool
  -- opened again before that collects it first where memory is short (collectLeftGarbage). The figures
  -- on the closed line below are then taken before that collection, not after it. With little free memory the dashboard, built again on the next pass,
  -- must not come on top of the closed tool, so that close does collect. This call and the ones
  -- above it still hold the tool's own tables then, and with them a good part of its memory, so the
  -- watch stays for them, and an open right after this close collects once more where memory is short.
  if left ~= nil then
    -- Armed as it closes: no count is equal to nil, so the first look ends it.
    local _, armed, armings
    if MspRuntime and type(MspRuntime.passNews) == "function" then _, _, armed, armings = MspRuntime.passNews() end
    if armed then armings = nil end
    -- The watch last: a stop before it leaves no share without one, and the watch never without its shares.
    returning = { at = type(getTime) == "function" and getTime() or 0,
      armings = armings, passes = 0, steps = 0, spent = 0, longest = 0, from = 0, to = 0 }
    root.returnTool = returnShare
    toolLeft = setmetatable(left, { __mode = "v" })
    if memoryLow() then
      local before = collectgarbage("count")
      collectgarbage("collect")
      if _G.rfsuite.logSteps then
        hostStep(string.format("garbage collected at the close (free memory low): lua %d -> %d kB",
          math.floor(before + 0.5), math.floor(collectgarbage("count") + 0.5)))
      end
    elseif _G.rfsuite.logSteps then
      hostStep("tool garbage left to the passes that follow")
    end
  end
  hostLogTransition("tool closed (" .. tostring(reason) .. ")" .. (host.cleared and ", its screen cleared" or ""))

  if host.visit == true then
    local Views = requireModule("widgets/dashboard/views.lua")
    if type(Views) == "table" and type(Views.toolClosed) == "function" then
      Views.toolClosed(widget, outcome)
    end
  end
end

--- Ask for the tool to be opened. The work is done by the next pass of the widget, not by the
--- press: a press arrives in the middle of a pass whose budget is already partly spent. Refused
--- while the model is armed, or was when the dashboard last had a reading.
--
-- `landing`, where given, is the menuId of the page the tool opens on instead of its menu
-- (`init({ hosted = true, landing = ... })` in ui/home.lua); the back key there closes the tool.
-- `visit` marks the rolling menu's way in: that page stays the edge of the tool below which the back
-- key walks, and the close reports how it went (`finish`).
function M.request(widget, landing, visit)
  if widget._toolHost ~= nil then return false end
  if _G.rfsuite.logSteps then hostStep("tool asked for, landing " .. tostring(landing)) end
  -- Armed by the reading of this moment, or by what the dashboard shows: a reading that is missing -- the
  -- link gone, the arm sensors silent -- is no disarm, and the dashboard keeps its last one meanwhile.
  local state = widget.state
  if state and state.armed == true or modelArmed() then
    hostLog("tool not opened: the model is armed", "warn")
    return false
  end
  widget._toolHost = { phase = "load", cpuHits = 0, landing = landing, visit = visit == true or nil }
  widget.built = false
  widget.renderKey = nil
  return true
end

function M.isOpen(widget)
  return widget._toolHost ~= nil
end

--- Drop the tool without its closing sequence, for a widget that can no longer paint it. Its
--- pages are released all the same (see finish).
function M.abandon(widget, reason)
  finish(widget, reason or "abandoned")
end

local function stopped(widget, host, err, phase)
  -- A tool already closing (fullscreen left, the model armed) forgets the menu's place as a close
  -- that runs to its end does (runStep): the pilot left, so the menu is not put back.
  local outcome = host.closing and "forget" or "failed"
  if isCpuLimit(err) then
    host.cpuHits = host.cpuHits + 1
    hostLog("tool " .. phase .. " stopped at the instruction limit (" .. host.cpuHits .. "/" .. CPU_GIVE_UP .. ")",
      host.cpuHits >= CPU_GIVE_UP and "error" or "warn")
    if host.cpuHits >= CPU_GIVE_UP then
      finish(widget, phase .. " stopped at the instruction limit " .. host.cpuHits .. " times", outcome)
    end
    return
  end
  hostLog("tool " .. phase .. " failed: " .. tostring(err) .. (host.closing and " while closing" or ""), "error")
  finish(widget, phase .. " failed", outcome)
end

-- What stands while the tool loads: the page's colour and one line of text, in the pilot's scheme. No
-- property is a function, so nothing on it is called in the sweep after a pass.
local function openingNodes(widget)
  local general = widget.preferences and widget.preferences.general
  local colors = requireModule("lib/color_schemes.lua").colors(general and general.color_scheme)
  local t = (widget.i18n and type(widget.i18n.t) == "function") and widget.i18n.t or function(_, fallback) return fallback end
  local zone = widget.zone
  local w, h = zone and zone.w or LCD_W or 320, zone and zone.h or LCD_H or 240
  return {
    { type = "rectangle", x = 0, y = 0, w = w, h = h, color = colors.page, filled = true },
    { type = "label", x = 0, y = math.floor(h / 2) - 10, w = w, text = t("widgets.dashboard.roll_opening", "Opening..."),
      color = colors.text, align = CENTER, font = MIDSIZE },
  }
end

-- The dashboard's scene goes before the first part of the tool is loaded. After the pass EdgeTX calls the
-- functions that properties of the scene are bound to, on what the pass left of its instruction limit and
-- outside every pcall here, and a stop there disables the widget. The tool draws only after its load, its
-- init and its colours, so the scene the pilot pressed on would be swept on top of each of them.
-- Answers false where the pass was stopped, and is then called again on the next one.
local function coverScene(widget, host)
  if host.covered then return true end
  if not (lvgl and type(lvgl.clear) == "function" and type(lvgl.build) == "function") then return true end
  -- The runtime's record of the tree on screen goes first: a stop after the clear must not leave a
  -- cleared scene on record as standing.
  widget._treeKind, widget._treeKey = nil, nil
  local ok, err = pcall(function()
    local nodes = openingNodes(widget)
    lvgl.clear()
    lvgl.build(nodes)
  end)
  if not ok and isCpuLimit(err) then
    stopped(widget, host, err, "cover")
    return false
  end
  host.covered = true
  if not ok then
    -- The notice could not be made, a colour file that did not load for one. The scene goes all the same:
    -- an empty screen calls nothing back either.
    pcall(lvgl.clear)
    hostLog("no opening notice, the screen stays empty until the tool draws: " .. tostring(err), "warn")
  elseif _G.rfsuite.logSteps and Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.widget.tool", "scene taken down, the opening notice stands", "trace")
  end
  return true
end

local function loadStep(widget, host)
  if not coverScene(widget, host) then return end
  local root = _G.rfsuite
  if not host.snapshot then
    collectLeftGarbage()
    host.preferences = root.preferences
    host.savePreferences = root.savePreferences
    local MspRuntime = requireModule("tasks/msp/runtime.lua")
    local runtimeState = MspRuntime and type(MspRuntime.getState) == "function" and MspRuntime.getState() or nil
    local queue = type(runtimeState) == "table" and runtimeState.queue or nil
    host.defaultClient = type(queue) == "table" and queue.defaultClient or nil
    host.snapshot = true
  end
  if host.loader == nil then installLoader(host) end
  local chunk, err = loadScript(HOME_PATH, root.loadMode or "bt")
  if not chunk then
    hostLog("tool not opened: " .. tostring(err), "error")
    finish(widget, "load failed", "failed")
    return
  end
  local ok, home = pcall(chunk)
  if not ok then return stopped(widget, host, home, "load") end
  if type(home) ~= "table" or type(home.init) ~= "function" or type(home.run) ~= "function" then
    hostLog("tool not opened: ui/home.lua is not a tool", "error")
    finish(widget, "load failed", "failed")
    return
  end
  if _G.rfsuite.logSteps then hostStep("tool loaded") end
  host.home = home
  host.phase = "init"
  host.cpuHits = 0
end

local function initStep(widget, host)
  reclaimSave()
  local ok, err = callInWidgetContext(host.home.init, { hosted = true, landing = host.landing, visit = host.visit })
  if not ok then return stopped(widget, host, err, "init") end
  host.phase = "run"
  host.cpuHits = 0
  hostLogTransition("tool opened")
end

local function runStep(widget, host, event, touchState)
  local home = host.home
  -- Fullscreen has been left (a pass without an event), or the model has armed: the tool's own
  -- closing sequence takes it down over the passes that follow, writes included.
  if not host.closing and (event == nil or modelArmed()) then
    host.closing = true
    if _G.rfsuite.logSteps then hostStep(event == nil and "tool closing: fullscreen was left" or "tool closing: the model armed") end
    leaveSave()
    if type(home.requestClose) == "function" then pcall(home.requestClose) end
  end
  local ok, result = callInWidgetContext(home.run, event, touchState)
  if not ok then return stopped(widget, host, result, "run") end
  host.cpuHits = 0
  if result == 2 then
    host.closed = true
    if host.closing then
      finish(widget, "closed by the widget", "forget")
    elseif type(home.landingRefused) == "function" and home.landingRefused() then
      finish(widget, "the page was refused", "failed")
    else
      finish(widget, "closed by the pilot", "back")
    end
  end
end

--- One pass of the open tool, in place of the dashboard's own. Returns nothing; the tool is
--- closed, and the dashboard rebuilt, once `M.isOpen(widget)` is false again.
function M.step(widget, event, touchState)
  local host = widget._toolHost
  if host == nil then return end
  if host.phase ~= "run" and (event == nil or modelArmed()) then
    -- Not up yet, so there is no page to release and nothing queued: no closing sequence.
    finish(widget, "left before it was up")
    return
  end
  if host.phase == "load" then
    loadStep(widget, host)
  elseif host.phase == "init" then
    initStep(widget, host)
  else
    runStep(widget, host, event, touchState)
  end
end

return M
