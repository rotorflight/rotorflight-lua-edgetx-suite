local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Common = nil
local MspRuntime = nil
local SavePipeline = nil
local Controls = nil
local Sensors = nil
local Profile = nil
local t = nil

local DEFAULT_PROFILE_COUNT = 6

local state = {
  loaded = false,
  statusRead = false,
  isEditing = false, -- or a table: which of the two lists, `pid` and `rate`, the pilot has changed
  requestRebuild = nil,
  lastRefreshAt = 0,
  refreshIntervalSec = 1.0,
  i18n = nil,
  pidProfileIndex = -1,
  rateProfileIndex = -1,
  -- Internal copies for UI (modified by user)
  uiPidProfileIndex = 0,
  uiRateProfileIndex = 0,
  cooldownUntil = 0,
  pendingRequest = false
}

local function logMsg(msg, level)
  local rf = _G.rfsuite
  if rf and rf.Log and type(rf.Log.emit) == "function" then
    rf.Log.emit("rfsuite.profile", msg, level or "debug")
  end
end

local function nowSeconds()
  if type(getTime) == "function" then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not MspRuntime then MspRuntime = loadModule("tasks/msp/runtime.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Sensors then Sensors = loadModule("lib/sensors.lua") end
  if not Profile then Profile = loadModule("lib/profile.lua") end
  if not t then t = Common and Common.pageT("diagnostics_profile_select") or nil end
end

local function pageText(i18n, key, fallback)
  local obj = i18n or state.i18n
  if t then return t(obj, key, fallback) end
  return fallback
end

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function sharedSave()
  local tasks = _G.rfsuite and _G.rfsuite.tasks
  return tasks and tasks.savePipeline
end

local function isSaving()
  local shared = sharedSave()
  return type(shared) == "table" and shared.run ~= nil
end

local function holdsBoard(msp, wanted)
  local current = msp and msp.getState()
  local link = current and current.link
  return link and link.up and link.cleaned and current.lastConnected
    and (link == wanted or (wanted and wanted.id and link.id == wanted.id))
end

local function publishSelection(profile, pid, rate)
  if profile and type(profile.setSessionPidProfile) == "function" then
    profile.setSessionPidProfile(pid)
    profile.setSessionRateProfile(rate)
  else
    local session = getSession()
    if session then
      session.activeProfile = pid
      session.activeRateProfile = rate
    end
  end
end

-- How many PID and rate profiles the board has depends on its flash size: 6 and 6, 3 and 6, or
-- 2 and 3. MSP_STATUS reports both, and this page and tasks/events/common/status.lua put them in
-- the session. Before that reply there is no field; a zero can only come from a short reply.
-- Neither is a profile the pilot can pick, so both fall back to six.
local function reportedCount(field)
  local session = getSession()
  local count = session and tonumber(session[field]) or nil
  if count and count >= 1 then return count end
  return nil
end

local function profileCount(field)
  return reportedCount(field) or DEFAULT_PROFILE_COUNT
end

-- MSP_SELECT_SETTING does not refuse an index the board does not have: it switches to the first
-- profile and answers as a success. So an index is never handed to a list or a write beyond the
-- profiles the board reports.
local function clampIndex(index, count)
  local value = tonumber(index) or 0
  if value < 0 then return 0 end
  if value > count - 1 then return count - 1 end
  return value
end

local function clampSelection()
  state.uiPidProfileIndex = clampIndex(state.uiPidProfileIndex, profileCount("pid_profile_count"))
  state.uiRateProfileIndex = clampIndex(state.uiRateProfileIndex, profileCount("control_rate_profile_count"))
end

local function edited(list)
  local lists = state.isEditing or {}
  state.isEditing = { pid = lists.pid or list == "pid", rate = lists.rate or list == "rate" }
end

local function reportRefusal(ctx, message)
  local report = ctx and ctx.reportSave
  if type(report) ~= "function" then return end
  local i18n = ctx.i18n
  report({
    ok = false,
    title = pageText(i18n, "help_title", "Select Profile"),
    message = message
  })
end

local function syncFromSensors()
  ensureDeps()
  if not Sensors then return false end

  local p = Sensors.getValue("pid_profile") -- returns 1-6
  local r = Sensors.getValue("rate_profile") -- returns 1-6

  local changed = false
  
  if p and p >= 1 and p <= 6 then
    local pIdx = p - 1
    if pIdx ~= state.pidProfileIndex then
      state.pidProfileIndex = pIdx
      if Profile and type(Profile.setSessionPidProfile) == "function" then
        Profile.setSessionPidProfile(pIdx)
      else
        local session = getSession()
        if session then session.activeProfile = pIdx end
      end
      if not state.isEditing and not isSaving() and state.cooldownUntil == 0 then
        state.uiPidProfileIndex = pIdx
        changed = true
      end
    end
  end

  if r and r >= 1 and r <= 6 then
    local rIdx = r - 1
    if rIdx ~= state.rateProfileIndex then
      state.rateProfileIndex = rIdx
      if Profile and type(Profile.setSessionRateProfile) == "function" then
        Profile.setSessionRateProfile(rIdx)
      else
        local session = getSession()
        if session then session.activeRateProfile = rIdx end
      end
      if not state.isEditing and not isSaving() and state.cooldownUntil == 0 then
        state.uiRateProfileIndex = rIdx
        changed = true
      end
    end
  end

  if not state.loaded and (p or r) then
    state.loaded = true
    changed = true
  end

  return changed
end

-- Perform a one-time MSP 101 to ensure accurate startup state
local function requestInitialData()
  if state.pendingRequest then return end
  
  local msp = MspRuntime
  local mspState = msp and type(msp.getState) == "function" and msp.getState()
  if not mspState or not mspState.queue then return end

  local statusApi = loadModule("tasks/msp/api/status.lua")
  if not statusApi then return end

  logMsg("Performing one-time MSP 101 for initial state")
  local visit = state.visit
  state.statusRead = false
  mspState.queue:add({
    command = statusApi.command,
    simulatorResponse = statusApi.simulatorResponse,
    processReply = function(message, buf)
      if state.visit ~= visit then return end
      state.pendingRequest = false
      local parsed = statusApi.parse(buf)
      if parsed then
        state.pidProfileIndex = parsed.current_pid_profile_index
        state.rateProfileIndex = parsed.current_control_rate_profile_index
        -- A choice the pilot has made, or a save that is being sent, is not replaced by what the
        -- board reports.
        -- The list that was not touched shows what is active: a save writes both. So does a choice of a profile that
        -- this flight controller does not have.
        if not isSaving() then
          local lists = state.isEditing or {}
          if not lists.pid or state.uiPidProfileIndex >= parsed.pid_profile_count then state.uiPidProfileIndex = state.pidProfileIndex end
          if not lists.rate or state.uiRateProfileIndex >= parsed.control_rate_profile_count then state.uiRateProfileIndex = state.rateProfileIndex end
        end
        state.loaded = true
        publishSelection(Profile, state.pidProfileIndex, state.rateProfileIndex)
        local session = getSession()
        if session then
          session.pid_profile_count = parsed.pid_profile_count
          session.control_rate_profile_count = parsed.control_rate_profile_count
          session.status = parsed
        end
        state.statusRead = parsed.pid_profile_count > 0 and parsed.control_rate_profile_count > 0
          and state.pidProfileIndex < parsed.pid_profile_count
          and state.rateProfileIndex < parsed.control_rate_profile_count
        if state.statusRead and not state.isEditing and not isSaving()
            and type(msp.completePageRead) == "function" then
          msp.completePageRead(message)
        end
        logMsg("Initial state loaded: PID=" .. tostring(state.pidProfileIndex+1) .. " Rate=" .. tostring(state.rateProfileIndex+1))
        if type(state.requestRebuild) == "function" then state.requestRebuild() end
      end
    end,
    errorHandler = function()
      if state.visit ~= visit then return end
      state.pendingRequest = false
    end
  })
  -- Queue.add can be stopped. Mark the read pending after it has been queued, so
  -- a stopped apply refresh cannot hold the page in an unread state indefinitely.
  state.pendingRequest = true
end

function M.getHeaderActions()
  local saving = isSaving()
  return { reload = not saving, save = not saving and state.applyRefresh == nil, help = true }
end

function M.isPageOpen()
  return true
end

-- Writing is held until the board has said how many profiles it has; the lists may show six
-- before that, but six is not something to send. The host reports a SAVE refused here and
-- RELOAD asks the board again.
function M.canSave()
  return not isSaving() and state.applyRefresh == nil and state.statusRead
    and reportedCount("pid_profile_count") ~= nil
    and reportedCount("control_rate_profile_count") ~= nil
end

function M.onReload()
  if isSaving() then return false end
  logMsg("Manual reload triggered")
  state.isEditing = false
  state.cooldownUntil = 0
  state.statusRead = false
  requestInitialData()
  return true
end

function M.onSave(ctx)
  ensureDeps()
  local i18n = ctx and ctx.i18n or state.i18n

  if isSaving() then
    reportRefusal(ctx, pageText(i18n, "save_in_progress",
      "The previous profile change is still being sent."))
    return false
  end

  local msp = MspRuntime
  local mspState = msp and type(msp.getState) == "function" and msp.getState()
  if not mspState or not mspState.queue then
    reportRefusal(ctx, pageText(i18n, "msp_unavailable",
      "No connection to the flight controller."))
    return false
  end
  if not SavePipeline then SavePipeline = (_G.rfsuite.require or loadModule)("tasks/msp/save_pipeline.lua") end
  if not SavePipeline or type(SavePipeline.startApply) ~= "function" then
    reportRefusal(ctx, pageText(i18n, "msp_unavailable", "No connection to the flight controller."))
    return false
  end
  if not M.canSave() then
    reportRefusal(ctx, pageText(i18n, "read_required", "Read the flight controller's profiles before saving."))
    return false
  end

  -- The counts can arrive after the lists were drawn with six. A choice beyond them is not
  -- written as some other profile: the lists are redrawn to the board's size and the pilot
  -- saves again.
  local pidBefore, rateBefore = state.uiPidProfileIndex, state.uiRateProfileIndex
  clampSelection()
  if state.uiPidProfileIndex ~= pidBefore or state.uiRateProfileIndex ~= rateBefore then
    if type(state.requestRebuild) == "function" then state.requestRebuild() end
    reportRefusal(ctx, pageText(i18n, "selection_out_of_range",
      "The flight controller has fewer profiles than were offered. Check the selection and save again."))
    return false
  end

  local pid, rate = state.uiPidProfileIndex, state.uiRateProfileIndex
  local visit, profile = state.visit, Profile
  local refresh = { visit = visit, link = msp.pageLink(), pid = pid, rate = rate }
  -- The refresh is owed before dispatch. Even if both onDone attempts are stopped,
  -- the page can read what actually changed once the shared transmit slot is free.
  state.applyRefresh = refresh
  local ok, reason = SavePipeline.startApply({
    pageId = "tools_select_profile",
    steps = {
      { command = 210, payload = { rate + 128 } },
      { command = 210, payload = { pid } },
    },
    onDone = function(result)
      refresh.result = result
      -- The pipeline survives the page. Publish acknowledged selections only while the
      -- runtime still holds this board; a different visit owns its own display and reads.
      if result.applied and holdsBoard(msp, result.link) then publishSelection(profile, pid, rate) end
    end,
  })
  if not ok then
    state.applyRefresh = nil
    local message = reason == "busy" and pageText(i18n, "save_in_progress", "A profile change is still being sent.")
      or reason == "armed" and "@i18n(app.model_armed_save_blocked)@"
      or reason == "read_required" and "@i18n(app.save.identity_read_required)@"
      or "@i18n(app.save.apply_failed_message)@"
    reportRefusal(ctx, message)
    return false
  end
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/tools/select_profile/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end

function M.build(ctx)
  ensureDeps()
  state.visit = state.visit or {}
  state.requestRebuild = ctx.requestRebuild
  state.i18n = ctx.i18n

  local i18n = ctx.i18n
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w

  if not state.loaded and not state.pendingRequest then
    requestInitialData()
  end

  local cursorY = y + 10
  
  -- Both lists offer the profiles the board reports, counted separately for the two kinds.
  local pidCount = profileCount("pid_profile_count")
  local rateCount = profileCount("control_rate_profile_count")
  clampSelection()

  -- PID Profile Selector
  local pidOptions = {}
  for i = 1, pidCount do pidOptions[i] = { value = i - 1, label = tostring(i) } end
  
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "pid_profile", "PID Profile"),
    pidOptions,
    state.uiPidProfileIndex,
    function(val)
      if val ~= state.uiPidProfileIndex then
        edited("pid")
        state.uiPidProfileIndex = val
      end
    end
  )
  
  -- Rate Profile Selector
  local rateOptions = {}
  for i = 1, rateCount do rateOptions[i] = { value = i - 1, label = tostring(i) } end
  
  cursorY = cursorY + Controls.appendComboSelect(
    children, x, cursorY, w,
    pageText(i18n, "rate_profile", "Rate Profile"),
    rateOptions,
    state.uiRateProfileIndex,
    function(val)
      if val ~= state.uiRateProfileIndex then
        edited("rate")
        state.uiRateProfileIndex = val
      end
    end
  )

  return cursorY
end

function M.wakeup()
  if isSaving() then return end

  local refresh = state.applyRefresh
  if refresh and refresh.visit == state.visit then
    local result = refresh.result
    if holdsBoard(MspRuntime, refresh.link) and (not result or result.applied or result.sentAny) then
      if result and result.applied then
        state.isEditing = false
        state.cooldownUntil = nowSeconds() + 4.0
        state.pidProfileIndex, state.rateProfileIndex = refresh.pid, refresh.rate
        state.uiPidProfileIndex, state.uiRateProfileIndex = refresh.pid, refresh.rate
      end
      requestInitialData()
    end
    state.applyRefresh = nil
    if type(state.requestRebuild) == "function" then state.requestRebuild() end
    return
  end

  local now = nowSeconds()
  if (now - state.lastRefreshAt) >= state.refreshIntervalSec then
    state.lastRefreshAt = now
    
    if state.cooldownUntil > 0 then
        if now < state.cooldownUntil then return end
        state.cooldownUntil = 0
        logMsg("Cooldown finished, resumed monitoring")
    end

    if not state.isEditing and syncFromSensors() and type(state.requestRebuild) == "function" then
      state.requestRebuild()
    end
  end
end

function M.paint()
end

function M.handleEvent(eventData)
  state.lastRefreshAt = nowSeconds() + 1.5
  return eventData
end

function M.closePage()
  state.visit = nil
  state.applyRefresh = nil
  state.loaded = false
  state.statusRead = false
  state.isEditing = false
  state.pendingRequest = false
  state.pidProfileIndex = -1
  state.rateProfileIndex = -1
  state.cooldownUntil = 0
  state.requestRebuild = nil
  state.i18n = nil
  Common = nil
  MspRuntime = nil
  SavePipeline = nil
  Controls = nil
  Sensors = nil
  Profile = nil
  t = nil
end

return M
