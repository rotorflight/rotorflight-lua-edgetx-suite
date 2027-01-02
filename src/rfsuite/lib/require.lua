-- lib/require.lua
-- Module and singleton memoizer for EdgeTX RFSuite.
--
-- Prevents repeated disk reads, bytecode compilation, and redundant
-- module execution of shared libraries and singletons across the suite.
--
-- Two entries, and a caller says with them how long a module lives: rfsuite.require keeps one instance for the whole Lua
-- state, rfsuite.loadForVisit hands out a new one on every call, which goes with whoever holds it.

_G.rfsuite = _G.rfsuite or {}
_G.rfsuite.modules = _G.rfsuite.modules or {}

-- Load mode for every script the suite loads.
--
-- "b" is what lets EdgeTX read back the .luac beside a source once that bytecode is the newer
-- of the two, which is the point of having compiled it at all; "t" is the fallback for a
-- source that has no bytecode yet, and compiling it writes the .luac for the next start.
-- lib/precompile.lua fills the tree in at start time so that first compile does not fall on
-- the first page that happens to need it.
--
-- The tool replaces _G.loadScript with a wrapper that substitutes this for whatever mode a
-- caller passed (src/main.lua). A widget state has no such wrapper -- _G there is shared with
-- every other widget on the radio, so the suite does not own that function -- and neither has
-- the special-function state. A call site those states reach therefore has to name this mode
-- itself, or the bytecode beside the source is never read.
_G.rfsuite.loadMode = "bt"

-- The loader lib/precompile.lua compiles through, which must not keep what it loads. The tool
-- has set it by now (src/main.lua, the function its caching wrapper replaced). A widget state
-- reaches this file first from a widget's create, before the tool can be opened from the
-- dashboard and put a caching wrapper over _G.loadScript, so what is there now is the radio's
-- own. Never replaced once set, so a later load of this file cannot pick up such a wrapper.
_G.rfsuite.utils = _G.rfsuite.utils or {}
if _G.rfsuite.utils.loadScriptUncached == nil then
  _G.rfsuite.utils.loadScriptUncached = loadScript
end

-- The card roots every module builds its paths from (lib/paths.lua). Every Lua state of the
-- suite -- the tool, both widgets and the special-function script -- loads this file before any
-- other module of the suite, so the table is there by the time one reads it. This load, and the
-- files that load this one, are the places that still name the code root themselves.
_G.rfsuite.paths = _G.rfsuite.paths
  or assert(loadScript("/SCRIPTS/RFSUITE/core/lib/paths.lua", _G.rfsuite.loadMode))()

-- A card updated by unpacking the archive still has the pilot's data in the old folder, and that
-- folder counts until the data has been copied and the marker written (lib/user_move.lua). Decided
-- once per Lua state, so a state keeps one folder for as long as it runs: its modules hold on to
-- the path they read when they loaded. A card with no old folder pays one fstat, and a card already
-- moved pays two.
do
  local paths = _G.rfsuite.paths
  if paths.legacyUser and paths.moveDecided == nil and type(fstat) == "function" then
    paths.moveDecided = true
    if fstat(paths.legacyUser) ~= nil and fstat(paths.user .. "/moved.txt") == nil then
      paths.moveTo = paths.user
      paths.user = paths.legacyUser
    end
  end
end

local BASE_PATH = _G.rfsuite.paths.core .. "/"

local modules = _G.rfsuite.modules

local function normalizePath(path)
  if type(path) ~= "string" or path == "" then
    return path
  end
  if string.sub(path, 1, #BASE_PATH) == BASE_PATH then
    return path
  end
  if string.sub(path, 1, 1) == "/" then
    return path
  end
  return BASE_PATH .. path
end

-- How many parts the screens asked for were not there or failed, in this Lua state. A dashboard that keeps its screen into the flight
-- compares it with what stood as its theme's load began: with one more, the theme is loaded then, and what is missing asked for again
-- (widgets/dashboard/runtime.lua). A part that does not come through this file notes itself.
local function notePartFailed()
  _G.rfsuite.partsFailed = (_G.rfsuite.partsFailed or 0) + 1
end

-- EdgeTX stopped the widget call at its instruction limit. That is no fault of the file that was running.
local function isLimitStop(err)
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

-- A file of the suite, and not one a pilot wrote, which may not end. A path with ".." is taken for one from outside, as it can leave the
-- suite's folder: a theme's box names the file it is drawn by (widgets/dashboard/engine.lua).
local function isOutside(fullPath)
  return string.sub(fullPath, 1, #BASE_PATH) ~= BASE_PATH or string.find(fullPath, "..", 1, true) ~= nil
end

-- The reason while `rfsuite.secondRun` is set: something is run a second time, which the radio does without a limit. Until that is over no
-- file from outside the suite's folder is started, whether it was the one that was stopped, had run before the stop or comes behind it:
-- nothing would end it. The mark stands in the table all share, as each widget runs this file for itself.
local NOT_NOW = "CPU limit: a file from outside the suite is not run in the rest of this call"

local function refuseOutside()
  notePartFailed()
  return NOT_NOW
end

-- Runs `fn` the second time; answers as pcall does, with up to two results.
local function runSecond(fn, ...)
  _G.rfsuite.secondRun = true
  local ok, result, second = pcall(fn, ...)
  _G.rfsuite.secondRun = nil
  return ok, result, second
end

-- Raw print on purpose: this is the module loader reporting that a load failed, and the logger may be the very module that
-- could not load. The log gets one line for a fault of each file, as a caller may ask again every pass and the ring holds sixty lines;
-- the console opted out there, as the print went to it. The file is marked behind the line: where the instruction limit stops
-- the log, the next load of the file says it again, at worst a second time. `printOnce`: not printed again either once it is marked.
-- A stop has one line of its own in front of that and marks the file for stops alone: a fault that it shows later is logged as well.
local function reportFailure(fullPath, what, err, printOnce)
  local root = _G.rfsuite
  local said = root and root.requireFailures and root.requireFailures[fullPath]
  local stop = isLimitStop(err)
  if said == "stop" and not stop then said = nil end
  if said and printOnce then return end
  print("[require] " .. what .. " " .. tostring(fullPath) .. ": " .. tostring(err))
  local Log = root and root.Log
  if said or type(Log) ~= "table" or type(Log.emit) ~= "function" then return end
  local ok, why = pcall(Log.emit, "rfsuite.require", string.lower(what) .. " " .. tostring(fullPath) .. ": " .. tostring(err),
    "error", false)
  if not ok and isLimitStop(why) then return end
  root.requireFailures = root.requireFailures or {}
  root.requireFailures[fullPath] = stop and "stop" or true
end

-- What becomes of a chunk whose run ended in `err`; answers as pcall does. The radio's instruction limit is no fault of the file. It
-- is raised once in a widget call, and the innermost pcall takes it, which is the loader's own; the rest of the call runs on
-- without a limit. So the file is run again at once, whole. Answered with nil, whoever asked would go on without it: a module kept
-- like that until the radio restarts, a save given up halfway, a flight not logged.
-- Only for files of the suite, and not inside a second run: there is no limit left that could have stopped the file.
local function runAgain(fullPath, chunk, err, ...)
  if _G.rfsuite.secondRun or not isLimitStop(err) or isOutside(fullPath) then return false, err end
  -- In which file a call was stopped. Behind the flag of the lines per load.
  local Logger = _G.rfsuite and _G.rfsuite.logModuleLoads and _G.rfsuite.Log
  if Logger then pcall(Logger.emitf, "rfsuite.require", "debug", "%s stopped at the instruction limit, run again", fullPath) end
  return runSecond(chunk, ...)
end

local function requireModule(path, forceReload)
  local fullPath = normalizePath(path)
  if not fullPath then return nil end

  if not forceReload and modules[fullPath] ~= nil then
    return modules[fullPath]
  end

  -- What each module costs, for a log read at debug. A module that loads others carries theirs in
  -- its figure. The dashboard raises this flag some seconds after it starts (traceInstructionUsage),
  -- and not in its create or first pass, which load some twenty modules each in one call close to the
  -- instruction limit: a line per load there stopped the widget, at debug and trace only.
  local root = _G.rfsuite
  local Logger = root.logModuleLoads and root.Log
  local luaBefore = Logger and math.floor(collectgarbage("count") + 0.5) or nil

  if root.secondRun and isOutside(fullPath) then return nil, refuseOutside() end
  local chunk, err = loadScript(fullPath, root.loadMode)
  if not chunk then
    notePartFailed()
    if type(err) == "string" then reportFailure(fullPath, "Failed to load", err) end
    return nil, err
  end

  local ok, result = pcall(chunk)
  if not ok then ok, result = runAgain(fullPath, chunk, result) end
  if not ok then
    notePartFailed()
    reportFailure(fullPath, "Error executing", result)
    return nil, result
  end

  -- A module that returns nothing hands out nothing and is not cached, the same as a load that
  -- failed. Callers take a falsy result as "not available" (`rfsuite.require(path) or false`,
  -- then `if not mod`), the answer every loadScript fallback beside them gives for such a chunk;
  -- a cached `true` would pass that test and be indexed as the module table. Such a module runs
  -- again on every load, so a module that has to run once returns its table. Storing the nil also
  -- drops what a forced reload of a module that used to return a table left in the cache.
  modules[fullPath] = result

  if luaBefore then
    pcall(Logger.emitf, "rfsuite.require", "debug", "loaded %s, lua %d -> %d kB", tostring(fullPath), luaBefore,
      math.floor(collectgarbage("count") + 0.5))
  end

  return result
end

--- A module that belongs to one page visit: its file is run on every call, with the arguments behind the path, and what it
--- returns is kept nowhere here. The page holds it, and it goes with the page.
--
-- A file that is missing or broken answers nil and the reason, and is reported once (reportFailure). A file the instruction limit
-- stops is run again at once (runAgain), so nobody has to know about the limit. A stop in a file from outside the suite's folder is
-- raised on: the caller has to come back in a later call. A file of the suite that loads such a one while it is itself being loaded
-- passes that on or goes on without it.
local function loadForVisit(path, ...)
  local fullPath = normalizePath(path)
  if not fullPath then return nil end

  local root = _G.rfsuite
  if root.secondRun and isOutside(fullPath) then error(refuseOutside(), 0) end
  local chunk, err = loadScript(fullPath, root.loadMode)
  if not chunk then
    notePartFailed()
    err = err or "no reason given"
    reportFailure(fullPath, "Failed to load", err, true)
    return nil, err
  end

  local ok, result = pcall(chunk, ...)
  if not ok then ok, result = runAgain(fullPath, chunk, result, ...) end
  if ok then return result end
  notePartFailed()
  if isLimitStop(result) then error(result, 0) end
  reportFailure(fullPath, "Error executing", result, true)
  return nil, result
end

local function clearModule(path)
  local fullPath = normalizePath(path)
  if fullPath then
    local Logger = _G.rfsuite and _G.rfsuite.logModuleLoads and _G.rfsuite.Log
    if Logger and modules[fullPath] ~= nil then
      pcall(Logger.emitf, "rfsuite.require", "debug", "released %s", tostring(fullPath))
    end
    modules[fullPath] = nil
  end
end

local function clearAllModules()
  for k in pairs(modules) do
    modules[k] = nil
  end
end

_G.rfsuite.notePartFailed = notePartFailed
-- rfsuite.require last: a state that finds it takes this file as loaded, also where a stop ended the first load.
_G.rfsuite.loadForVisit = loadForVisit
_G.rfsuite.clearModule = clearModule
_G.rfsuite.clearAllModules = clearAllModules
_G.rfsuite.require = requireModule

return requireModule
