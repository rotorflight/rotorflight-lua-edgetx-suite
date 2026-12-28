local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then 
    if _G and _G.rfsuite and _G.rfsuite.Log then
      _G.rfsuite.Log.emit("rfsuite.elrs", "loadModule pcall error: " .. tostring(mod), "error")
    end
    return nil 
  end
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Common = nil
local ElrsTask = nil
local ConfirmDialog = nil
local Armed = nil
local t = nil

local state = {
  loaded = false,
  rows = {},
  rowSignature = "",
  requestRebuild = nil,
  lastRefreshAt = 0,
  refreshIntervalSec = 0.5,
  i18n = nil,
  taskRunning = false,
  fetchingConfig = false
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
  if not ElrsTask then 
    ElrsTask = loadModule("app/pages/tools/diagnostics/elrs_link/elrslink_task.lua") 
    local visit = state.visit
    if ElrsTask then
      ElrsTask.setOwner("diagnostics-elrs", function() return state.visit == visit and state.loaded end)
    end
    if not ElrsTask and _G and _G.rfsuite and _G.rfsuite.Log then
      _G.rfsuite.Log.emit("rfsuite.elrs", "Failed to load elrslink_task.lua", "error")
    end
  end
  if not t then t = Common and Common.pageT("diagnostics_elrs_link") or nil end
  if not ConfirmDialog then ConfirmDialog = (_G.rfsuite.require or loadModule)("ui/confirm_dialog.lua") end
  -- Through the suite's own module cache where there is one, rather than through this file's
  -- loadModule: lib/armed.lua is a shared library and this page is dropped and rebuilt on every
  -- close, so the local loader would read and compile it off the card again each time. The ELRS
  -- task keeps the local loader because the wizard drives its own visit state separately.
  if not Armed then
    if _G.rfsuite and _G.rfsuite.require then
      Armed = _G.rfsuite.require("lib/armed.lua")
    else
      Armed = loadModule("lib/armed.lua")
    end
    if type(Armed) ~= "table" and _G and _G.rfsuite and _G.rfsuite.Log then
      _G.rfsuite.Log.emit("rfsuite.elrs", "Failed to load lib/armed.lua", "error")
    end
  end
end

local function pageText(i18n, key, fallback)
  local obj = i18n or state.i18n
  if t then return t(obj, key, fallback) end
  return fallback
end

-- A string that is not this page's, by its whole key. The arming state a confirmation quotes is
-- the tool's fact rather than this page's, so it is said in the words the header's own Save
-- already uses instead of in a second wording that could drift away from it.
--
-- Named and shaped the way ui/home.lua names and shapes it, because the packager resolves
-- `tr("key", "fallback")` at build time and leaves anything it does not recognise as the
-- fallback -- which ships the English string in every locale with nothing going red.
local function tr(key, fallback)
  local obj = state.i18n
  if obj and type(obj.t) == "function" then
    local ok, value = pcall(obj.t, key)
    if ok and type(value) == "string" and value ~= "" and value ~= key then
      return value
    end
  end
  return fallback
end

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function log(msg, level)
  local rf = _G.rfsuite
  if rf and rf.Log and type(rf.Log.emit) == "function" then
    rf.Log.emit("rfsuite.elrs.page", msg, level or "debug")
  end
end

local function requestTelemetryConfig(force, ticket)
  if state.fetchingConfig and not force then return end
  local session = getSession()
  if not session or not session.isConnected then
    if ticket then ticket.done = true end
    return
  end
  
  local TelemetryApi = loadModule("tasks/msp/api/telemetry_config.lua")
  local msp = (_G.rfsuite.require or loadModule)("tasks/msp/runtime.lua")
  local mspState = msp and type(msp.getState) == "function" and msp.getState()
  if not TelemetryApi or not mspState or not mspState.queue then 
    log("requestTelemetryConfig: missing dependencies", "warn")
    if ticket then ticket.done = true end
    return 
  end
  
  log("requestTelemetryConfig: requesting MSP 73 (force=" .. tostring(force) .. ")")
  state.fetchingConfig = true
  local visit, read = state.visit, {}
  state.read = read
  mspState.queue:add({
    command = TelemetryApi.command,
    simulatorResponse = TelemetryApi.simulatorResponse,
    processReply = function(message, buf)
      if state.visit ~= visit or state.read ~= read then return end
      log("requestTelemetryConfig: received reply bytes=" .. tostring(buf and #buf or 0))
      local parsed = TelemetryApi.parse(buf)
      local record
      if parsed then
        record = TelemetryApi.publishRecord(session, parsed, TelemetryApi.captureReadIdentity(message, msp), msp)
        log("requestTelemetryConfig: successfully populated session config")
      end
      if ticket then ticket.record, ticket.done = record, true end
      state.fetchingConfig = false
      state.answered = true
      if type(state.requestRebuild) == "function" then state.requestRebuild() end
    end,
    errorHandler = function()
      if state.visit ~= visit or state.read ~= read then return end
      log("requestTelemetryConfig: MSP 73 failed", "warn")
      state.fetchingConfig = false
      if ticket then ticket.done = true end
    end
  })
end

-- Rate and ratio in the translated formats the setup wizard's ELRS card writes them with, so
-- both screens say the same in every language. Each part arrives already formatted, because a
-- part that was not read, or is not positive, is shown as "?" or as it was read instead.
local function rateText(rate)
    return string.format(tr("app.modules.helicopter_setup.linkHz", "%d Hz"), math.floor(rate))
end

local function ratioText(ratio)
    return string.format(tr("app.modules.helicopter_setup.linkRatioValue", "1:%d"), math.floor(ratio))
end

local function pairText(rate, ratio)
    return string.format(tr("app.modules.helicopter_setup.linkModulePair", "%s  %s"), tostring(rate), tostring(ratio))
end

local function isPositive(value)
    return type(value) == "number" and value > 0
end

local function formatRotorflightSummary(i18n)
    local session = getSession()
    local fcConfig = session and session.crsfTelemetryConfig
    if not session or session.isConnected ~= true then
        return pageText(i18n, "status_connect_first", "Please connect first")
    end
    if session.telemetryType ~= "crsf" then
        return pageText(i18n, "status_requires_crsf", "Requires CRSF")
    end
    if type(fcConfig) ~= "table" then
        requestTelemetryConfig()
        return pageText(i18n, "status_waiting_telemetry_config", "Waiting for config")
    end

    local modeLabel = fcConfig.mode == 0 and pageText(i18n, "mode_native", "Native") or pageText(i18n, "mode_custom", "Custom")
    local rateLabel = isPositive(fcConfig.linkRate) and rateText(fcConfig.linkRate) or tostring(fcConfig.linkRate or "?")
    local ratioLabel = isPositive(fcConfig.linkRatio) and ratioText(fcConfig.linkRatio) or tostring(fcConfig.linkRatio or "?")
    return modeLabel .. ", " .. pairText(rateLabel, ratioLabel)
end

local function formatElrsSummary(i18n)
    local session = getSession()
    local linkConfig = session and session.elrsLinkConfig
    if type(linkConfig) ~= "table" then
        return pageText(i18n, "status_not_probed", "Not probed yet")
    end

    -- The module's own labels win; they are what its ExpressLRS menu shows.
    local rateLabel = linkConfig.packetRateLabel
    if not rateLabel or rateLabel == "" then
        rateLabel = isPositive(linkConfig.packetRate) and rateText(linkConfig.packetRate) or "?"
    end

    local ratioLabel = linkConfig.telemetryRatioLabel
    if not ratioLabel or ratioLabel == "" then
        ratioLabel = isPositive(linkConfig.telemetryRatio) and ratioText(linkConfig.telemetryRatio) or "?"
    end

    return pairText(rateLabel, ratioLabel)
end

-- The module's Max Power and whether dynamic power is on, as the probe read them. Read only: the
-- TX power alert under Settings > Audio > Events > Link measures against them. A part the module
-- did not give -- a Max Power label that is not a plain number, a module without the fields -- is "?".
local function formatTxPower(i18n)
    local session = getSession()
    local linkConfig = session and session.elrsLinkConfig
    if type(linkConfig) ~= "table" then
        return pageText(i18n, "status_not_probed", "Not probed yet")
    end
    local maxText = linkConfig.maxPowerMilliwatts and (tostring(linkConfig.maxPowerMilliwatts) .. " mW") or "?"
    local dynamicText = "?"
    if linkConfig.dynamicPower == true then
        dynamicText = pageText(i18n, "power_dynamic", "dynamic")
    elseif linkConfig.dynamicPower == false then
        dynamicText = pageText(i18n, "power_fixed", "fixed")
    end
    return maxText .. ", " .. dynamicText
end

local function actionModeLabel(i18n, mode)
    if mode == ElrsTask.MODE_ROTORFLIGHT_TO_ELRS then
        return pageText(i18n, "action_rf_to_elrs", "RF -> ELRS")
    end
    if mode == ElrsTask.MODE_ELRS_TO_ROTORFLIGHT then
        return pageText(i18n, "action_elrs_to_rf", "ELRS -> RF")
    end
    return pageText(i18n, "action_probe_only", "Probe only")
end

-- Whether a sync may be started at all, and it answers YES only on a clear no.
--
-- A guard in front of a write fails CLOSED, which is the rule lib/armed.lua states in its own
-- words: "cannot tell" is not "safe to proceed". `Armed and Armed.isArmed()` reads the same and
-- does the opposite -- a lib/armed.lua that is not on the card, or a loader that returned
-- something that is not a module, would leave both write buttons exactly as they were before this
-- page had a guard at all, and say nothing about it anywhere.
local function armedRefusesTheWrite()
  if type(Armed) ~= "table" or type(Armed.isArmed) ~= "function" then
    return true
  end
  return Armed.isArmed() == true
end

-- The question a sync button asks, with both sides as the page already shows them.
--
-- The probe that makes the buttons live has read the module and the flight controller by the
-- time either one can be pressed, so the question can quote them instead of asking in the
-- abstract. It quotes the last read rather than the write: the sync re-walks the module before
-- it decides what to send. Where a side was not read, its summary says so itself.
local function syncQuestion(i18n, mode)
  local lines = {}
  if mode == ElrsTask.MODE_ROTORFLIGHT_TO_ELRS then
    lines[#lines + 1] = pageText(i18n, "confirm_rf_to_elrs",
      "Set the ELRS module's packet rate and telemetry ratio to match Rotorflight?")
  else
    lines[#lines + 1] = pageText(i18n, "confirm_elrs_to_rf",
      "Set Rotorflight's telemetry configuration to match the ELRS module, and save it? The flight controller restarts then.")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = pageText(i18n, "rotorflight", "Rotorflight")
    .. ": " .. formatRotorflightSummary(i18n)
  lines[#lines + 1] = pageText(i18n, "elrs_module", "ELRS Module")
    .. ": " .. formatElrsSummary(i18n)
  -- Where the arming state could not be read at all, the question says so rather than being
  -- asked as if it had been checked. The header's Save does the same thing for the same reason:
  -- "cannot tell" is not "disarmed", and the pilot is the only one who can settle it.
  if type(Armed) == "table" and type(Armed.isUncertain) == "function" and Armed.isUncertain() then
    lines[#lines + 1] = ""
    lines[#lines + 1] = tr("app.dialogs.confirm_save_arm_unknown",
      "Cannot read the arming state. Is the model disarmed?")
  end
  return table.concat(lines, "\n")
end

-- A sync writes: anything started or read anew would end it between its write and its store. A probe only reads.
local function syncing()
  return ElrsTask ~= nil and ElrsTask.isRunning() and ElrsTask.getMode() ~= ElrsTask.MODE_PROBE
end

-- Ask before either sync writes, and write nothing at all if the answer does not arrive.
--
-- Both directions reach a live device: one changes the transmitter module's packet rate and
-- telemetry ratio, on a radio that may be bound to a helicopter at the time; the other writes the
-- flight controller's telemetry configuration and commits it to EEPROM. Neither is a reading, so
-- neither is started from a bare press.
local function startSync(i18n, mode)
  if not ElrsTask then return end
  local visit, task = state.visit, ElrsTask

  local function rebuild()
    if type(state.requestRebuild) == "function" then state.requestRebuild() end
  end

  -- Not while the craft is armed. The entry is locked against being ENTERED while armed, but a
  -- page opened before the arming edge stays open across it and its buttons stay live, so the
  -- press has to ask the question the menu asked earlier. The header's Save refuses on the same
  -- predicate; this is the same refusal, one button over. The Status row says why for as long as
  -- the craft is armed (rebuildRows), so nothing is left standing once it is disarmed.
  -- Nor while a sync runs: the buttons are greyed out with the next build only.
  if armedRefusesTheWrite() or syncing() then
    rebuild()
    return
  end

  local shown = false
  if ConfirmDialog and type(ConfirmDialog.show) == "function" then
    shown = ConfirmDialog.show({
      title = pageText(i18n, "confirm_title", "Confirm"),
      message = syncQuestion(i18n, mode),
      onConfirm = function()
        -- The answer can arrive after the page has gone, and the task handle goes with it.
        if state.visit ~= visit or ElrsTask ~= task then return end
        -- The question stands over an arbitrary number of ticks and the craft can be armed
        -- under it, so the state is read again here rather than inherited from the press. The
        -- same for a sync that was begun by a question asked before this one.
        if armedRefusesTheWrite() or syncing() then
          rebuild()
          return
        end
        state.notice = nil
        if mode == task.MODE_ELRS_TO_ROTORFLIGHT then
          local ticket = {}
          task.start(mode, ticket)
          requestTelemetryConfig(true, ticket)
        else
          requestTelemetryConfig(true)
          task.start(mode)
        end
        rebuild()
      end,
      onCancel = function()
        -- A declined sync changes nothing, and saying so is what keeps that apart from a button
        -- that did not react. Not while a sync runs, which does write.
        if syncing() then return end
        state.notice = pageText(i18n, "confirm_cancelled", "Nothing was written")
        rebuild()
      end
    })
  end

  if not shown then
    -- No question could be put up, so there is no answer to act on. Neither write is something to
    -- do on the assumption that the pilot would have said yes.
    state.notice = pageText(i18n, "confirm_no_dialog", "This radio cannot show the confirmation.")
    rebuild()
  end
end

local function rebuildRows(i18n)
  if not ElrsTask then return false end

  local refusesProbe = armedRefusesTheWrite()
  -- The host rebuilds on both arming edges even while it skips this page's wakeup. Stop only
  -- probes here; syncs keep their task-level write guards and completion handling.
  if refusesProbe and ElrsTask.getMode() == ElrsTask.MODE_PROBE and ElrsTask.isRunning() then
    ElrsTask.cancel()
  end

  local status = ElrsTask.getStatusText(i18n or state.i18n)
  local isRunning = ElrsTask.isRunning()
  state.taskRunning = isRunning
  -- A declined or unanswerable confirmation leaves the task untouched, so its own status still
  -- reads as the probe that ran before it. The notice is what tells the pilot nothing was
  -- written. It stands only while nothing is running, so a task that starts for any reason
  -- takes the row back rather than reporting underneath a stale line.
  if state.notice and not isRunning then status = state.notice end
  -- While the craft is armed the tool runs none of this page's work -- the host does not wake a
  -- page then -- so the row says that instead of whatever the task last reported. It is read
  -- from the predicate on every build rather than kept, because a kept refusal outlives the
  -- arming it was about: the host rebuilds the page on both edges.
  -- Where the predicate itself is missing, every button refuses as well, and the row names that
  -- rather than an arming nobody saw.
  if type(Armed) ~= "table" or type(Armed.isArmed) ~= "function" then
    status = pageText(i18n, "status_arming_unknown", "Arming state unknown")
  elseif refusesProbe then
    status = pageText(i18n, "status_unavailable_armed", "Unavailable while armed")
  end

  local rows = {
    { label = pageText(i18n, "status", "Status"), value = status },
    { label = pageText(i18n, "rotorflight", "Rotorflight"), value = formatRotorflightSummary(i18n) },
    { label = pageText(i18n, "elrs_module", "ELRS Module"), value = formatElrsSummary(i18n) },
    { label = pageText(i18n, "tx_power", "TX Power"), value = formatTxPower(i18n) },
    { label = pageText(i18n, "action", "Action"), value = actionModeLabel(i18n, ElrsTask.getMode()) },
  }

  local signatureParts = {}
  for i = 1, #rows do
    signatureParts[#signatureParts + 1] = tostring(rows[i].label) .. "|" .. tostring(rows[i].value)
  end
  signatureParts[#signatureParts + 1] = tostring(isRunning)
  local signature = table.concat(signatureParts, "|")
  if signature == state.rowSignature then
    return false
  end

  state.rows = rows
  state.rowSignature = signature
  return true
end

function M.getHeaderActions()
  return { reload = not syncing(), save = false, help = true }
end

function M.isPageOpen()
  return true
end

function M.onReload()
  -- The tool refuses Reload while armed before it asks the page, but a Reload confirmation
  -- answered after the arming still lands here. Nothing is read then and the row keeps what it
  -- has; the rebuild shows the armed text.
  if armedRefusesTheWrite() then return true end
  if syncing() then return false end
  state.notice = nil
  requestTelemetryConfig(true)
  if ElrsTask then
    ElrsTask.start(ElrsTask.MODE_PROBE)
  end
  return true
end

-- Until the first reply lands there is nothing to draw but zeroes. Only the first read is covered: the page
-- re-reads on demand, and a loading view on every re-read would flash.
function M.getViewState(requestRebuild, i18n)
  if not state.visit then state.visit = {} end
  ensureDeps()
  state.requestRebuild = requestRebuild
  state.i18n = i18n
  if not state.loaded then
    state.loaded = true
    requestTelemetryConfig(true)
  end
  if not state.answered and state.fetchingConfig then
    return "loading", 0.3, pageText(i18n, "loading_message", "Reading link configuration...")
  end
end

function M.build(ctx)
  local i18n = ctx.i18n
  rebuildRows(i18n)

  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w

  local rowY = y + 6
  -- The rows share the body with the buttons below them (15 above, 40 tall), and a row takes 44
  -- where there is room for it. Five rows of 44 would push the buttons past the bottom of a
  -- 480x320 screen's body, where four fitted, so a row gives up height before the buttons leave
  -- the screen; 30 is still a row of small text with its rule below it.
  local rowH = 44
  if type(ctx.h) == "number" and #state.rows > 0 then
    rowH = math.max(30, math.min(44, math.floor((ctx.h - 6 - 15 - 40 - 4) / #state.rows)))
  end
  local labelW = math.floor(w * 0.35)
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

  -- Bottom Buttons
  if ElrsTask then
    local btnY = rowY + (#state.rows * rowH) + 15
    local gap = 10
    local btnW = math.floor((w - gap * 2) / 3)
    local btnH = 40
    local textOffY = -4

    local buttonsEnabled = function()
      return not state.taskRunning
    end

    -- Probe
    children[#children + 1] = {
      type = "button",
      x = x, y = btnY, w = btnW, h = btnH,
      color = Palette.accent,
      text = pageText(i18n, "action_probe", "Probe"),
      textColor = Palette.accentText,
      active = buttonsEnabled,
      press = function()
        -- A probe only reads, but started while armed it would stand still until the disarm
        -- (the host does not wake the page) and grey out all three buttons meanwhile.
        if armedRefusesTheWrite() or syncing() then
          if type(state.requestRebuild) == "function" then state.requestRebuild() end
          return
        end
        state.notice = nil
        requestTelemetryConfig(true)
        ElrsTask.start(ElrsTask.MODE_PROBE)
      end
    }

    -- RF -> ELRS
    children[#children + 1] = {
      type = "button",
      x = x + btnW + gap, y = btnY, w = btnW, h = btnH,
      color = Palette.accent,
      text = pageText(i18n, "action_rf_to_elrs", "RF -> ELRS"),
      textColor = Palette.accentText,
      active = buttonsEnabled,
      press = function()
        startSync(i18n, ElrsTask.MODE_ROTORFLIGHT_TO_ELRS)
      end
    }

    -- ELRS -> RF
    children[#children + 1] = {
      type = "button",
      x = x + (btnW + gap) * 2, y = btnY, w = btnW, h = btnH,
      color = Palette.accent,
      text = pageText(i18n, "action_elrs_to_rf", "ELRS -> RF"),
      textColor = Palette.accentText,
      active = buttonsEnabled,
      press = function()
        startSync(i18n, ElrsTask.MODE_ELRS_TO_ROTORFLIGHT)
      end
    }
  end
end

-- The flight controller takes what the sync has stored only as it starts, so it is restarted behind it. The header's notice says
-- what comes of it. Where it may not be sent the row says that it is owed: armed since, or the link gone.
-- `leaving`: the task has been reset, which counts as not run yet.
local function restartStored(leaving)
  local owed = ElrsTask and (leaving or not ElrsTask.isRunning()) and ElrsTask.restartOwed()
  if not owed then return end
  local Pipeline = _G.rfsuite.require and _G.rfsuite.require("tasks/msp/save_pipeline.lua")
  local ok, why = false, "no_pipeline"
  if armedRefusesTheWrite() then why = "armed"
  elseif type(Pipeline) == "table" then ok, why = Pipeline.restartAfterStored(owed) end
  if why == "busy" then return end
  if not ok then
    state.notice = pageText(state.i18n, "status_restart_owed", "Stored, restart needed")
  end
  ElrsTask.restartTaken()
  if type(state.requestRebuild) == "function" then state.requestRebuild() end
end

function M.wakeup()
  if ElrsTask and ElrsTask.isRunning() then
    ElrsTask.wakeup()
  end
  restartStored()

  local now = nowSeconds()
  if (now - (state.lastRefreshAt or 0)) < state.refreshIntervalSec then
    return
  end
  state.lastRefreshAt = now
  
  if rebuildRows(state.i18n) and type(state.requestRebuild) == "function" then
    state.requestRebuild()
  end
end

function M.paint()
end

function M.handleEvent(eventData)
  return eventData
end

function M.closePage()
  state.visit, state.read = nil, nil
  if ElrsTask then
    ElrsTask.reset()
    -- Left right behind the store: the restart goes out all the same, where it can.
    state.requestRebuild = nil
    restartStored(true)
    if ElrsTask.restartOwed() and _G.rfsuite.Log then
      _G.rfsuite.Log.emit("rfsuite.elrs", "page left with a restart of the flight controller owed", "warn")
    end
  end
  state.loaded = false
  state.rows = {}
  state.rowSignature = ""
  state.requestRebuild = nil
  state.lastRefreshAt = 0
  state.i18n = nil
  state.fetchingConfig = false
  state.answered = false
  state.notice = nil
  state.taskRunning = false
  Common = nil
  ElrsTask = nil
  ConfirmDialog = nil
  Armed = nil
  t = nil
end

return M
