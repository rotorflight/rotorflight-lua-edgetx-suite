-- The models the card holds a store for, read for the Per-Model Settings list.
--
-- One store per step: the page takes a step per pass and shows a loading bar meanwhile, because
-- opened from the dashboard the tool runs inside the widget's per-call instruction limit, and a
-- card may hold many stores. Each store is read by a reader of its own that declares only the two
-- sections the list shows and never saves: a save writes the sections its schema declares and
-- drops the rest, and the shared model store moves its generation counter on every file it reads
-- (lib/model_preferences.lua readKnownModel says the same of its own reader). Nothing is written,
-- nothing is recovered or migrated, and only a summary of each store is kept. A store still in the
-- former format, and one whose last save stopped before its rename, are read where they are.
--
--   local job = ModelList.newJob()
--   job.step()      -> true once every store is read
--   job.progress()  -> 0 .. 1
--   job.records     -> one record per store, in the order listed (sorted by id):
--                      mcuId, path, name, error, connectFirst, ownOn, modelTheme, phaseThemes, deviations

local M = {}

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

-- How often the read of one store may be stopped before it is listed as unreadable: opened from the
-- dashboard, a file that costs more than a call may would be started over for ever.
local STOPS_AT_ONE_STORE = 5

local function isLimitStop(err)
  local fn = _G.rfsuite and _G.rfsuite.isCpuLimitError
  if type(fn) == "function" then return fn(err) == true end
  return type(err) == "string" and string.find(err, "CPU limit", 1, true) ~= nil
end

local function selection(value)
  if type(value) == "string" and value ~= "" and value ~= "nil" then return value end
  return nil
end

-- What the list shows of one store, and nothing more.
local function summarise(record, prefs, Lib)
  local craft = type(prefs.craft) == "table" and prefs.craft or nil
  local name = craft and craft.name or nil
  if type(name) == "string" and name ~= "" then record.name = name end
  local dashboard = type(prefs.dashboard) == "table" and prefs.dashboard or {}
  record.ownOn = Lib.modelOverridesOn(dashboard)
  record.modelTheme = selection(dashboard.model_theme_preflight)
  -- The inflight and postflight themes the model chose, as paths; empty where it chose none.
  local phaseThemes = {}
  phaseThemes[#phaseThemes + 1] = selection(dashboard.model_theme_inflight)
  phaseThemes[#phaseThemes + 1] = selection(dashboard.model_theme_postflight)
  record.phaseThemes = phaseThemes
  local deviations = 0
  for k in pairs(dashboard) do
    if type(k) == "string" and string.sub(k, 1, 4) == "cfg_" then deviations = deviations + 1 end
  end
  record.deviations = deviations
end

-- The connected board where the listing has no store for it: a new board's file is made by its first
-- save (with the tool opened from the dashboard alone, by no connect), and until then the session alone
-- knows it. Listed as a model to be connected first, so it can be edited while it is connected, and its
-- Save makes the file. Not where its store is there and could not be read.
local function addConnected(records, MP)
  local session = _G.rfsuite and _G.rfsuite.session
  local prefs = type(session) == "table" and session.modelPreferences or nil
  if type(prefs) ~= "table" or session.mcu_id == nil or prefs.loadError ~= nil then return end
  for i = 1, #records do
    if records[i].mcuId == session.mcu_id then return end
  end
  records[#records + 1] = { mcuId = session.mcu_id, path = MP.buildPath(session.mcu_id), unsettled = true }
end

function M.newJob()
  local MP = loadModule("lib/model_preferences.lua")
  local CS = loadModule("lib/config_store.lua")
  local Lib = loadModule("app/pages/settings/dashboard/lib.lua")
  local job = { records = nil, read = 0, total = 0, done = false }
  local reader = nil

  function job.progress()
    if job.done then return 1 end
    if job.total == 0 then return 0 end
    return job.read / job.total
  end

  local function readRecord(record)
    -- Counted before the read, since a stopped one does not come back here.
    record.reads = (record.reads or 0) + 1
    local prefs, info
    -- Which file is the store is asked now: a connect since the listing may have brought it under its name.
    local form = "store"
    if record.unsettled then form = CS.whichFile(record.path) end
    if record.reads <= STOPS_AT_ONE_STORE then
      prefs, info = reader:load(form == "unfinished" and record.path .. ".tmp" or record.path,
        { recover = false, legacy = form == "former", messages = {} })
    end
    local err = type(info) == "table" and info.error or nil
    if err ~= nil and isLimitStop(err) then error(err, 0) end
    local read = type(info) == "table" and info.found and not err and type(prefs) == "table"
    if read then summarise(record, prefs, Lib) end
    -- What the row says changes only here, with the answer: a stopped read leaves it as it was.
    if form ~= "store" then
      -- Read for its name alone, and listed without one where a large former file costs more than a call
      -- may, or where a first save was cut off while it was written: the connect brings the file under the
      -- store's name, or makes it (edit_target.lua).
      record.connectFirst, job.again = true, 1
      record.error = nil
    else
      -- The error before the other mark goes: without either the row is offered.
      record.error = not read and tostring(err or "not found") or nil
      record.connectFirst = nil
    end
  end

  function job.step()
    if job.done then return true end
    -- A step stopped between the last store and `done` finishes here rather than reading past it.
    if job.records ~= nil and job.read >= job.total then
      -- A model to be connected first may have been connected and gone again while the others were read:
      -- each is asked once more, one per step, before the list is given out.
      while job.again and job.again <= job.total do
        local record = job.records[job.again]
        local asked = record.asked or 0
        if record.connectFirst and asked <= STOPS_AT_ONE_STORE then
          -- Counted before and closed after: a stopped one is asked again, as often as a first read is.
          record.asked = asked + 1
          if asked == 0 then record.reads = nil end
          if CS.whichFile(record.path) == "store" then readRecord(record) end
          record.asked = STOPS_AT_ONE_STORE + 1
          return false
        end
        job.again = job.again + 1
      end
      job.done = true
      return true
    end
    if not (MP and CS and Lib) then
      job.records, job.done = {}, true
      return true
    end
    if job.records == nil then
      -- One directory listing per user root, no file read (listKnownModelIds). The count first and
      -- the list last: the list is what says the listing is done.
      local records = MP.listKnownModelIds(true)
      addConnected(records, MP)
      job.total = #records
      job.records = records
      if job.total == 0 then job.done = true end
      return job.done
    end
    local record = job.records[job.read + 1]
    if not reader then
      reader = CS.new({ name = "model preferences", schema = {
        craft = MP.MODEL_SCHEMA.craft, dashboard = MP.MODEL_SCHEMA.dashboard } })
    end
    readRecord(record)
    -- Moved past only once the record is complete: a step stopped part way repeats this store.
    job.read = job.read + 1
    if job.read >= job.total and not job.again then job.done = true end
    return job.done
  end

  return job
end

return M
