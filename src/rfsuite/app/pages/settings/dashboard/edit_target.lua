-- The model a theme's settings are edited for: the connected one, or another model whose store
-- the card holds. A theme's configure module reads and saves the model's values through here
-- instead of through the session, so that the same module edits whichever model was picked.
--
--   M.set(mcuId)        pick a model; its store is read now, by a store of its own
--   M.clear()           back to the connected model
--   M.picked()          the picked model's id, or nil
--   M.current()         the model edited now: its id, the table its values live in, connected?
--   M.tableFor(readFor) that table, but only while it is still the model the values were read for
--   M.save(readFor, standard) write that model's table to its file
--
-- Nothing here is loaded by the dashboard widget. The pick lives on the session, beside the edit
-- scope (dashboard/lib.lua setEditScope), because each theme's module loads its own copy of the
-- modules it uses; it is never the session's `mcu_id` or `modelPreferences`, which the connect
-- tasks and the widget read as the connected board.

local M = {}

local MP = nil
local ConfigStore = nil
local Log = nil

local function loadModule(path)
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require(path)
  end
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if ok and type(mod) == "table" then return mod end
  return nil
end

local function log(level, fmt, ...)
  if Log == nil then Log = loadModule("lib/log.lua") or false end
  if Log and type(Log.emitf) == "function" then
    Log.emitf("dashboard.edit_target", level, fmt, ...)
  end
end

-- The two stores are loaded only where they are needed: the connected model's save needs the model
-- store alone, a picked model's read and save the config store as well.
local function modelStore()
  if not MP then MP = loadModule("lib/model_preferences.lua") end
  return MP
end

local function configStore()
  if not ConfigStore then ConfigStore = loadModule("lib/config_store.lua") end
  return ConfigStore
end

local function session()
  local s = type(_G) == "table" and _G.rfsuite and _G.rfsuite.session or nil
  if type(s) == "table" then return s end
  return nil
end

-- The board the session has connected AND whose store it holds; nil while either is missing. A store
-- that is on the card and could not be read (lib/model_preferences.lua loadByMcuId) is not held: the
-- session then has the declared defaults, which must not replace a copy read before nor be saved over
-- the file. The model is edited in a copy of its own until a later read gives the session its store.
local function connectedId(s)
  local prefs = s and s.modelPreferences
  if s and s.mcu_id ~= nil and type(prefs) == "table" and prefs.loadError == nil then return s.mcu_id end
  return nil
end

-- A picked model's store, read whole by a store of its own: the shared store moves its generation
-- counter on every file it reads (lib/config_store.lua), so reading another board's file with it
-- would leave the connected board's next save numbered from the wrong file. The read writes
-- nothing -- no migration, no settling of a file an older release wrote -- because a model that is
-- only looked at must not be written. A file that is not there or does not parse answers nil:
-- defaults in its place would be saved over it.
--
-- Only a store under its own name is edited here. One still in the former format, and one whose last save
-- stopped before its rename, are the connect's to bring under it (lib/config_store.lua whichFile): until
-- then the model has no table, and nothing here writes beside or over the only file it has.
-- `text`: the file's text where the caller has just read it.
local function readPicked(target, text)
  local CS = configStore()
  local P = modelStore()
  if not (CS and P) then return nil, "unavailable" end
  -- A model picked while it was connected has no path yet; its file is where a connect finds it.
  if type(target.path) ~= "string" and type(P.buildPath) == "function" then target.path = P.buildPath(target.mcuId) end
  if type(target.path) ~= "string" then
    target.unreadable = true
    return nil, "missing_mcu_id"
  end
  local store = CS.new({ name = "model preferences", schema = P.MODEL_SCHEMA })
  local opts = { recover = false, legacy = false, messages = {} }
  opts.text = text
  local prefs, info = store:load(target.path, opts)
  -- A read cut off at the instruction limit (the tool runs inside the dashboard there) is no
  -- verdict on the file: the stop is raised on, as the settings page does with its own loads, and
  -- the next build reads again.
  local err = type(info) == "table" and info.error or nil
  if err ~= nil then
    local isStop = _G.rfsuite and _G.rfsuite.isCpuLimitError
    if (type(isStop) == "function" and isStop(err)) or string.find(tostring(err), "CPU limit", 1, true) then
      error(err, 0)
    end
  end
  if type(info) ~= "table" or not info.found or info.error or type(prefs) ~= "table" then
    log("warn", "edit target %s: store not read (%s)", tostring(target.mcuId),
      tostring(info and (info.error or (not info.found and "not found")) or "no answer"))
    target.store, target.prefs, target.unreadable = nil, nil, true
    return nil, "unreadable"
  end
  target.store, target.prefs, target.unreadable = store, prefs, nil
  return prefs
end

--- Picks the model whose settings are edited, by the id and, where the caller listed it, the path
--- of its store (lib/model_preferences.lua listKnownModelIds); without a path the store is looked
--- for as a connect would. Answers true, or false and the reason; on false nothing is picked and
--- the connected model stays the target.
function M.set(mcuId, path)
  local s = session()
  if not s then return false, "unavailable" end
  M.clear()
  if mcuId == nil then return true end
  -- The connected board itself is edited in the session's table and needs no copy, nor a path.
  if connectedId(s) == mcuId then
    s.dashboardEditTarget = { mcuId = mcuId, path = path }
    log("info", "edit target %s picked (connected)", tostring(mcuId))
    return true
  end
  local P = modelStore()
  if not P then return false, "unavailable" end
  path = path or P.buildPath(mcuId)
  if type(path) ~= "string" then
    log("warn", "edit target %s: no path for this id", tostring(mcuId))
    return false, "missing_mcu_id"
  end
  local target = { mcuId = mcuId, path = path }
  do
    local prefs, err = readPicked(target)
    if not prefs then return false, err end
  end
  s.dashboardEditTarget = target
  log("info", "edit target %s picked (%s)", tostring(mcuId), path)
  return true
end

--- Back to the connected model. Called by the page that picked a model when it closes, and by
--- every open of a theme's standard values, so a pick left behind is not edited by mistake.
function M.clear()
  local s = session()
  if s and s.dashboardEditTarget ~= nil then
    log("debug", "edit target %s cleared", tostring(s.dashboardEditTarget.mcuId))
    s.dashboardEditTarget = nil
  end
end

--- The picked model's id, or nil where no model is picked.
--- Drops the picked model's copy, so the next current() reads its file again; a read that failed
--- before is tried again too. The pick itself stays.
function M.forget()
  local s = session()
  local target = s and s.dashboardEditTarget
  if not target then return end
  target.prefs, target.store, target.unreadable = nil, nil, nil
  log("debug", "edit target %s: copy dropped, read again on the next use", tostring(target.mcuId))
end

--- What the picked model's file holds now, read beside everything in memory; nil where it has none or it
--- cannot be read. A save that stopped before its rename left the whole new file under its temporary name:
--- that is the store then, as the next connect takes it, and it is read where it is.
function M.readStored()
  local s = session()
  local target = s and s.dashboardEditTarget
  if not target then return nil end
  local CS = configStore()
  local P = modelStore()
  local path = target.path or (P and P.buildPath(target.mcuId))
  if not CS or type(path) ~= "string" then return nil end
  local form, text = CS.whichFile(path)
  if form ~= "store" and form ~= "unfinished" then return nil end
  return (readPicked({ mcuId = target.mcuId, path = path }, text))
end

function M.picked()
  local s = session()
  local target = s and s.dashboardEditTarget or nil
  return target and target.mcuId or nil
end

--- The model edited now and the table its values live in, and whether it is the connected board.
--- A picked model that is the connected board is edited in the session's table, never in a copy
--- read from its file: the next save of the session's table (a craft name recorded, another page
--- saved) would write that table over the edit. While it is connected its copy is dropped, and it
--- is read from the file again once it is not: the file then holds whatever the connection saved.
--- Answers nil where there is no model to edit, and the id with no table where a picked model's
--- store can no longer be read.
function M.current()
  local s = session()
  if not s then return nil, nil end
  local target = s.dashboardEditTarget
  local live = connectedId(s)
  if target then
    if live ~= nil and live == target.mcuId then
      -- A read that failed before is no verdict any more: the board is here with its store.
      target.unreadable = nil
      if target.prefs ~= nil then
        target.prefs, target.store = nil, nil
        log("debug", "edit target %s connected: edited in the session's table from now", tostring(live))
      end
      log("trace", "edit target %s: connected, its session table", tostring(live))
      return target.mcuId, s.modelPreferences, true
    end
    -- Read again where the copy was dropped, but not on every call after a read that failed.
    if target.prefs == nil and not target.unreadable then readPicked(target) end
    -- A picked store that cannot be read has no table, and then no model either: a module that
    -- reads now records no model, and nothing it holds can be saved for this one later.
    if target.prefs == nil then return nil, nil end
    log("trace", "edit target %s: its own store (connected: %s)", tostring(target.mcuId), tostring(live))
    return target.mcuId, target.prefs, false
  end
  if live ~= nil then return live, s.modelPreferences, true end
  return nil, nil
end

--- The edited model's table, but only while the edited model is still `readFor`, the id current()
--- answered when the values were read; nil otherwise. A module writes its values into this table
--- before it saves, so a model that changed in between -- one board unplugged and another plugged
--- in with the page open -- never has another model's values put into its table.
---
--- A picked model that is not connected is read from its file again here, where the module is about
--- to write into it: its board may have been connected and unplugged since the copy was read, and
--- that connection may have saved other sections of its store, which writing the older copy back
--- would undo. The module's own values go into the fresh copy; nothing else of it changes.
function M.tableFor(readFor)
  -- Asked for by a save: a read of the picked model that failed before is tried again.
  local picked = session() and session().dashboardEditTarget or nil
  if picked and picked.mcuId == readFor then picked.unreadable = nil end
  local id, prefs, connected = M.current()
  if id == nil or id ~= readFor then return nil end
  if connected == false then
    local s = session()
    prefs = readPicked(s.dashboardEditTarget)
  end
  return prefs
end

--- Writes the edited model's table to its file. A save for another model than `readFor` is
--- refused, so values read for one model never land in another's file. The connected board's store
--- is saved as every other page saves it, which tells the dashboard to read it again; another
--- board's store is saved by its own store, without that signal, so the dashboard drawing the
--- connected model does not reload for it -- except where the board is the one the session is
--- identifying, whose file the dashboard is about to read. Answers nil where there is no model
--- store at all (nothing was asked of it), true, or false and the reason.
---
--- `standard` is true for a save of the standard values: those carry nothing of the model's, the
--- model's file is only written again as it stands, and that is done for whichever model is edited
--- now, as before this module existed.
function M.save(readFor, standard)
  local id, prefs, connected = M.current()
  if id == nil then
    -- Values read for a model that can no longer be edited (its store became unreadable, or the
    -- pick went) are not saved, and that is said: nothing was written.
    if readFor ~= nil and not standard then
      log("warn", "model values read for %s not saved: no model to edit now", tostring(readFor))
      return false, "unavailable"
    end
    return nil
  end
  if not standard and readFor ~= id then
    log("warn", "model values read for %s not saved to %s", tostring(readFor), tostring(id))
    return false, "missing_mcu_id"
  end
  if type(prefs) ~= "table" then return false, "unavailable" end
  local P = modelStore()
  if not P then return false, "unavailable" end
  if connected then
    return P.saveByMcuId(id, prefs)
  end
  local s = session()
  local target = s.dashboardEditTarget
  -- Before the write, so a stop after it cannot leave the runtime with the older settings.
  local Msp = _G.__rfsuite_msp_runtime_module
  if type(Msp) == "table" and type(Msp.modelFileChanging) == "function" then Msp.modelFileChanging(id) end
  local ok, err = target.store:save(target.path, prefs)
  if not ok then
    -- What the card holds now depends on the step that failed: the copy goes, and the next use reads it.
    target.prefs, target.store = nil, nil
    log("error", "edit target %s not saved: %s", tostring(id), tostring(err))
    return false, err or "io"
  end
  if s.mcu_id == id and type(P.bumpReloadCounter) == "function" then
    P.bumpReloadCounter(P.getUserRoot(id))
    log("debug", "edit target %s saved to %s while it identifies, reload signalled", tostring(id), target.path)
  else
    log("debug", "edit target %s saved to %s, no reload signalled", tostring(id), target.path)
  end
  return true
end

return M
