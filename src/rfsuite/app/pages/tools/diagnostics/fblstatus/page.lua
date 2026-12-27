local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Common = nil
local MspRuntime = nil
local AsyncLoadUi = nil
local Controls = nil
local t = nil

local state = {
  loaded = false,
  loading = false,
  showLoadingOverlay = false,
  progress = 0,
  done = 0,
  total = 3,
  rows = {},
  rowSignature = "",
  requestRebuild = nil,
  lastRefreshAt = 0,
  refreshIntervalSec = 5.0,
  i18n = nil,
  -- The link the figures belong to (tasks/msp/runtime.lua): another one can be another flight controller.
  link = nil,
  -- What the read under way or the last one has brought, a table of its own for each read. What is missing was not read.
  values = {}
}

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
  if not AsyncLoadUi then AsyncLoadUi = loadModule("app/pages/lib/async_load_ui.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not t then t = Common and Common.pageT("diagnostics_fblstatus") or nil end
end

local function pageText(i18n, key, fallback)
  local obj = i18n or state.i18n
  if t then return t(obj, key, fallback) end
  return fallback
end

local function formatArmingFlags(flags)
  -- Not read is not "nothing blocks arming".
  if flags == nil then return "-" end
  if flags == 0 then return "OK" end
  -- For now just show the number, or we could add a list of active flags.
  -- Rotorflight has a lot of them.
  return "0x" .. string.format("%08X", flags)
end

local function formatDataflash(summary)
  if not summary then return "-" end
  local free = (summary.total or 0) - (summary.used or 0)
  if free < 0 then free = 0 end
  
  if free > 1024 * 1024 then
    return string.format("%.1f MB", free / (1024 * 1024))
  elseif free > 1024 then
    return string.format("%.1f KB", free / 1024)
  else
    return tostring(free) .. " B"
  end
end

local function rebuildRows(i18n)
  local v = state.values
  local rows = {
    { label = pageText(i18n, "date", "Date"), value = v.date or "-" },
    { label = pageText(i18n, "time", "Time"), value = v.time or "-" },
    { label = pageText(i18n, "arming_flags", "Arming Flags"), value = formatArmingFlags(v.arming_flags) },
    { label = pageText(i18n, "dataflash_free", "Dataflash Free"), value = v.dataflash_free or "-" },
    { label = pageText(i18n, "real_time_load", "Real-time Load"), value = v.real_time_load or "-" },
    { label = pageText(i18n, "cpu_load", "CPU Load"), value = v.cpu_load or "-" },
  }

  local signatureParts = {}
  for i = 1, #rows do
    signatureParts[#signatureParts + 1] = tostring(rows[i].label) .. "|" .. tostring(rows[i].value)
  end
  local signature = table.concat(signatureParts, "|")
  if signature == state.rowSignature then
    return false
  end

  state.rows = rows
  state.rowSignature = signature
  return true
end

local function abortLoading(i18n, message)
  if AsyncLoadUi and type(AsyncLoadUi.fail) == "function" then
    AsyncLoadUi.fail(state, i18n, pageText, message)
  else
    state.loading = false
    state.showLoadingOverlay = false
    state.errorMessage = message or "Loading failed"
  end
  -- Asked again on Reload, not by the build that shows the reason.
  state.loaded = true
  if type(state.requestRebuild) == "function" then
    state.requestRebuild()
  end
end

local function requestData(i18n)
  if state.loading then return end
  ensureDeps()

  AsyncLoadUi.begin(state, nowSeconds(), 3, true)
  state.startTime = state.loadingStartedAt
  local values = {}
  state.values = values

  local msp = MspRuntime
  local mspState = msp and type(msp.getState) == "function" and msp.getState()
  if not mspState or not mspState.queue then
    abortLoading(i18n, "MSP link unavailable")
    return
  end

  local function incrementProgress()
    -- An answer to an earlier read counts for nothing here, and has gone into that one's table.
    if state.values ~= values then return end
    if AsyncLoadUi and type(AsyncLoadUi.stepDone) == "function" then
      if AsyncLoadUi.stepDone(state) then
        state.loaded = true
      end
    else
      state.done = state.done + 1
      if state.total > 0 and state.done >= state.total then
        state.loading = false
        state.showLoadingOverlay = false
        state.loaded = true
      end
    end
    if type(state.requestRebuild) == "function" then
      state.requestRebuild()
    end
  end

  -- For the flight controller on the link now. Without it they would be for the one the page was opened with, and be kept
  -- back from another one (tasks/msp/runtime.lua, linkFor).
  local link = mspState.link

  -- 1. MSP_RTC (247)
  local rtcApi = loadModule("tasks/msp/api/rtc.lua")
  mspState.queue:add({
    command = rtcApi.command,
    forLink = link,
    simulatorResponse = rtcApi.simulatorResponse,
    retryDelay = 1.2,
    timeout = 3.5,
    processReply = function(_, buf)
      local parsed = rtcApi.parse(buf)
      if parsed then
        values.date = string.format("%04d-%02d-%02d", parsed.year, parsed.month, parsed.day)
        values.time = string.format("%02d:%02d:%02d", parsed.hours, parsed.minutes, parsed.seconds)
      end
      incrementProgress()
    end,
    errorHandler = function() incrementProgress() end
  })

  -- 2. MSP_STATUS (101)
  local statusApi = loadModule("tasks/msp/api/status.lua")
  mspState.queue:add({
    command = statusApi.command,
    forLink = link,
    simulatorResponse = statusApi.simulatorResponse,
    retryDelay = 1.2,
    timeout = 3.5,
    processReply = function(_, buf)
      local parsed = statusApi.parse(buf)
      -- The parser takes 0 for bytes that are not there, and does not know of further mode bytes in front of the arming flags.
      if parsed and #buf >= 21 and buf[16] == 0 then
        values.arming_flags = parsed.arming_disable_flags
        values.real_time_load = string.format("%.1f%%", parsed.max_real_time_load / 10)
        values.cpu_load = string.format("%.1f%%", parsed.average_cpu_load / 10)
      end
      incrementProgress()
    end,
    errorHandler = function() incrementProgress() end
  })

  -- 3. MSP_DATAFLASH_SUMMARY (70)
  local dfApi = loadModule("tasks/msp/api/dataflash_summary.lua")
  mspState.queue:add({
    command = dfApi.command,
    forLink = link,
    simulatorResponse = dfApi.simulatorResponse,
    retryDelay = 1.2,
    timeout = 3.5,
    processReply = function(_, buf)
      local parsed = dfApi.parse(buf)
      if parsed then
        values.dataflash_free = formatDataflash(parsed)
      end
      incrementProgress()
    end,
    errorHandler = function() incrementProgress() end
  })

  if type(state.requestRebuild) == "function" then
    state.requestRebuild()
  end
end

function M.getHeaderActions()
  return { reload = true, save = false, help = true }
end

function M.isPageOpen()
  return true
end

-- The session's word stands a moment longer than the link it was given for.
local function connected()
  local session, link = _G.rfsuite.session, MspRuntime.getState().link
  return type(session) == "table" and session.fblConnected == true and link ~= nil and link.up == true and link.cleaned == true
end

function M.onReload()
  -- Without a flight controller it is read once there is one.
  if connected() then requestData(state.i18n) else state.loaded = false end
  return true
end

-- With the link go the figures read on it. Answers whether it is another one now.
local function linkChanged()
  local link = MspRuntime.getState().link
  if link == state.link then return false end
  AsyncLoadUi.reset(state)
  state.link, state.values, state.loaded = link, {}, false
  return true
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  state.requestRebuild = requestRebuild
  state.i18n = i18n
  linkChanged()
  if not state.loaded and not state.loading and connected() then requestData(i18n) end
  if AsyncLoadUi.isTimedOut(state, nowSeconds()) then abortLoading(i18n, pageText(i18n, "loading_timeout", "Timeout")) end
  return AsyncLoadUi.viewState(state, i18n, pageText, pageText(i18n, "loading_message", "Reading FBL status..."), requestRebuild)
end

function M.build(ctx)
  local i18n = ctx.i18n
  rebuildRows(i18n)

  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local rowY = y + 6
  local rowH = 44
  local labelW = math.floor(w * 0.58)
  local valueX = x + labelW
  local valueW = w - labelW

  for i = 1, #state.rows do
    local row = state.rows[i]
    local thisY = rowY + (i - 1) * rowH

    children[#children + 1] = {
      type = "label",
      x = x,
      y = thisY + 8,
      w = labelW - 10,
      text = row.label,
      color = Palette.text,
      font = SMLSIZE
    }

    children[#children + 1] = {
      type = "label",
      x = valueX,
      y = thisY + 8,
      w = valueW - 6,
      text = tostring(row.value),
      color = Palette.text,
      align = RIGHT,
      font = SMLSIZE
    }

    children[#children + 1] = {
      type = "rectangle",
      x = x,
      y = thisY + rowH - 2,
      w = w,
      h = 1,
      color = Palette.accent,
      filled = true
    }
  end
end

function M.wakeup()
  -- Read again once the flight controller has answered on the new link.
  if MspRuntime and (linkChanged() or not state.loaded and not state.loading and connected()) then
    if type(state.requestRebuild) == "function" then state.requestRebuild() end
    return
  end
  local now = nowSeconds()
  if state.loading and AsyncLoadUi and type(AsyncLoadUi.isTimedOut) == "function" and AsyncLoadUi.isTimedOut(state, now) then
    abortLoading(state.i18n, pageText(state.i18n, "loading_timeout", "Timeout while reading from FBL"))
  end
end

function M.paint()
end

function M.handleEvent(eventData)
  return eventData
end

function M.closePage()
  state.loaded = false
  state.loading = false
  state.showLoadingOverlay = false
  state.rows = {}
  state.rowSignature = ""
  state.requestRebuild = nil
  state.lastRefreshAt = 0
  state.i18n = nil
  -- The module outlives the page, and the next visit can be to another flight controller.
  state.link, state.values = nil, {}
  if AsyncLoadUi and type(AsyncLoadUi.reset) == "function" then
    AsyncLoadUi.reset(state)
  end
  Common = nil
  MspRuntime = nil
  AsyncLoadUi = nil
  Controls = nil
  t = nil
end

return M
