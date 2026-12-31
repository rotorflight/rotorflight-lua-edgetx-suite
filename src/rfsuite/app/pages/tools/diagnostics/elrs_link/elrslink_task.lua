-- Ported ELRS link task for EdgeTX
local M = {}
local ownerClient, ownerAllowed
local ownerRestarts = false
local generation = 0
local rfRead, rfWrite, forceRfCommit
-- The stored write whose values the flight controller takes over only as it starts, until its owner has seen to the restart.
local owedRestart
local completion

-- Optional visit ownership for callers that must cancel in-flight FC writes on leave. `restarts`: the caller restarts the
-- flight controller itself behind a stored sync (`restartOwed`); without it the save pipeline does.
function M.setOwner(client, allowed, restarts)
    M.reset()
    ownerClient, ownerAllowed, ownerRestarts = client, allowed, restarts == true
end

local math_floor = math.floor
local string_find = string.find
local string_gmatch = string.gmatch
local string_lower = string.lower
local tonumber = tonumber
local tostring = tostring
local type = type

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

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local CRSF_FRAMETYPE_DEVICE_PING = 0x28
local CRSF_FRAMETYPE_DEVICE_INFO = 0x29
local CRSF_FRAMETYPE_PARAMETER_SETTINGS_ENTRY = 0x2B
local CRSF_FRAMETYPE_PARAMETER_READ = 0x2C
local CRSF_FRAMETYPE_PARAMETER_WRITE = 0x2D

local CRSF_ADDRESS_RADIO_TRANSMITTER = 0xEA
local CRSF_ADDRESS_CRSF_TRANSMITTER = 0xEE
local CRSF_ADDRESS_ELRS_LUA = 0xEF

local ELRS_SERIAL_ID = 0x454C5253
local TYPE_TEXT_SELECTION = 9

local DISCOVERY_TIMEOUT_SECONDS = 4.0
local READ_TIMEOUT_MAX_SECONDS = 8.0
local READ_TIMEOUT_SECONDS = 0.5
local PING_RETRY_SECONDS = 1.0
local WRITE_DELAY_SECONDS = 0.25

local SYNC_MODE_OFF = 0
local SYNC_MODE_ROTORFLIGHT_TO_ELRS = 1
local SYNC_MODE_ELRS_TO_ROTORFLIGHT = 2

local STD_TLM_RATIO_BY_PACKET_RATE = {
    [25] = 8,
    [50] = 16,
    [100] = 32,
    [150] = 32,
    [200] = 64,
    [250] = 64,
    [333] = 128,
    [500] = 128,
    [1000] = 128
}

local taskComplete = false
local configWaitStartedAt = 0
local probeStartedAt = 0
local nextActionAt = 0
local state = "idle"

local deviceId = CRSF_ADDRESS_CRSF_TRANSMITTER
local fieldCount = 0
local currentField = 1
local currentChunk = 0
local expectedChunksRemain = -1
local fieldData = {}
local rateField = nil
local ratioField = nil
local moduleRateLabel = nil
local moduleRatioLabel = nil
-- The module's Max Power (in mW, nil where its label is not a plain number) and whether dynamic
-- power is on, and whether the walk has reached each field at all. lib/elrs_power.lua names and
-- reads the two fields; the TX power alert reads them through it too.
local PowerRead = nil
local moduleMaxPower = nil
local moduleDynamicPower = nil
local moduleMaxPowerLabel = nil
local moduleDynamicPowerLabel = nil
local moduleMaxPowerField = nil
local moduleDynamicPowerField = nil
local moduleName = nil
local maxPowerSeen = false
local dynamicPowerSeen = false
local pendingWrites = {}
local pendingWriteCount = 0
local pendingWriteIndex = 1
local manualSyncMode = SYNC_MODE_OFF
-- lib/armed.lua's change count when the pilot said yes to a write; see the armed backstop below.
local yesArmCount = nil
-- The same count when this run of the task was first woken; nil until then.
local walkArmCount = nil
-- Defined with the armed backstop below; the MSP write's handlers further up call them.
local failWrite
local writeRefusal
local pollRfWrite
local statusI18nKey = "status_idle"
local statusDetail = nil

-- The ELRS provider is looked up in its registry on every use, never kept here: the dashboard
-- unloads it when its last consumer lets go, and a copy kept in this file would then be a second
-- instance beside the one the next consumer loads.
local function configProvider()
    local rf = _G.rfsuite
    return rf and rf.elrs_config or loadModule("lib/elrs_config.lua")
end

-- Every status this task reports, as a key and fallback pair in the form the packager
-- translates in place: an installed suite carries no translation bundle, so the fallback it
-- ships has to be the pilot's language already. The texts belong to the ELRS Link page.
local STATUS_TEXT = {
    status_writing_elrs = { labelKey = "status_writing_elrs", labelFallback = "Writing ELRS..." },
    status_elrs_probe_complete = { labelKey = "status_elrs_probe_complete", labelFallback = "Probe complete" },
    status_rotorflight_write_failed = { labelKey = "status_rotorflight_write_failed", labelFallback = "Write failed" },
    status_rf_matches_elrs = { labelKey = "status_rf_matches_elrs", labelFallback = "RF matches ELRS" },
    status_writing_rotorflight = { labelKey = "status_writing_rotorflight", labelFallback = "Writing RF..." },
    status_saving_rotorflight = { labelKey = "status_saving_rotorflight", labelFallback = "Saving RF..." },
    status_rotorflight_updated = { labelKey = "status_rotorflight_updated", labelFallback = "RF updated" },
    status_rotorflight_save_failed = { labelKey = "status_rotorflight_save_failed", labelFallback = "Save failed" },
    status_probe_complete = { labelKey = "status_probe_complete", labelFallback = "Probe complete" },
    status_idle = { labelKey = "status_idle", labelFallback = "Idle" },
    status_reading_module = { labelKey = "status_reading_module", labelFallback = "Reading module..." },
    status_unavailable_armed = { labelKey = "status_unavailable_armed", labelFallback = "Unavailable while armed" },
    status_stopped_armed = { labelKey = "status_stopped_armed", labelFallback = "Stopped: model was armed" },
    status_arming_unknown = { labelKey = "status_arming_unknown", labelFallback = "Arming state unknown" },
    status_requires_active_link = { labelKey = "status_requires_active_link", labelFallback = "Requires active link" },
    status_waiting_rotorflight_config = { labelKey = "status_waiting_rotorflight_config", labelFallback = "Waiting for RF config" },
    status_rotorflight_config_not_ready = { labelKey = "status_rotorflight_config_not_ready", labelFallback = "RF config not ready" },
    status_pinging_module = { labelKey = "status_pinging_module", labelFallback = "Pinging module..." },
    status_no_module = { labelKey = "status_no_module", labelFallback = "No module found" },
    status_read_timeout = { labelKey = "status_read_timeout", labelFallback = "Read timeout" },
    status_elrs_updated = { labelKey = "status_elrs_updated", labelFallback = "ELRS updated" },
    status_writing_prefix = { labelKey = "status_writing_prefix", labelFallback = "Writing " }
}

local Common = nil
local statusT = nil

local function getSession()
    return _G.rfsuite and _G.rfsuite.session
end

local function logMsg(msg, level)
    local t = "rfsuite.elrs.task"
    local lvl = level or "debug"
    
    local rf = _G.rfsuite
    local logModule = rf and rf.Log
    if not logModule then
        logModule = loadModule("lib/log.lua")
    end

    if logModule and type(logModule.emit) == "function" then
        logModule.emit(t, msg, lvl)
    end
end

-- `detail` is appended to the translated text as it is, for a status that names what it is
-- working on.
local function setStatus(key, detail)
    statusI18nKey = key
    statusDetail = detail
end

local function clearFieldData()
    for i = #fieldData, 1, -1 do
        fieldData[i] = nil
    end
end

local function clearPendingWrites()
    for i = pendingWriteCount, 1, -1 do
        pendingWrites[i] = nil
    end
    pendingWriteCount = 0
    pendingWriteIndex = 1
end

local function fieldGetStrOrOpts(data, offset, isOpts)
  local r = isOpts and {} or nil
  local opt = ""
  local vcnt = 0
  repeat
    local b = data[offset]
    if b == nil then break end
    offset = offset + 1

    if isOpts then
      if b == 59 or b == 0 then -- ';' or '\0'
        r[#r+1] = opt
        if opt ~= "" then
          vcnt = vcnt + 1
        end
        opt = ""
      else
        opt = opt .. string.char(b)
      end
    else
      if b ~= 0 then
        opt = opt .. string.char(b)
      end
    end
  until b == 0

  return (r or opt), offset, vcnt
end

local function optionLooksLikeRatio(text)
    if type(text) ~= "string" or text == "" then return false end
    local lowerText = string_lower(text)
    if string_find(lowerText, "std", 1, true) then return true end
    if string_find(lowerText, "race", 1, true) then return true end
    if string_find(lowerText, "1:", 1, true) or string_find(lowerText, "1/", 1, true) then return true end
    if string.match(lowerText, "^:%d+") then return true end
    return false
end

local function optionLooksLikeRate(text)
    if type(text) ~= "string" or text == "" then return false end
    local lowerText = string_lower(text)
    if string_find(lowerText, "ghz", 1, true) then return false end
    if string_find(lowerText, "mhz", 1, true) then return false end
    if string_find(lowerText, "hz", 1, true) then return true end
    if string.match(lowerText, "^%s*[dfk]%d+") then return true end
    return false
end

local function classifyChoiceField(lowerName, options)
    if string_find(lowerName, "packet rate", 1, true)
        or string_find(lowerName, "pkt rate", 1, true)
        or string_find(lowerName, "pkt. rate", 1, true)
        or string_find(lowerName, "pkt.rate", 1, true)
        or string_find(lowerName, "air rate", 1, true)
        or string_find(lowerName, "rf rate", 1, true)
        or lowerName == "packet rate"
        or lowerName == "pkt rate"
        or lowerName == "rate" then
        return "rate"
    end

    if string_find(lowerName, "telem ratio", 1, true)
        or string_find(lowerName, "telemetry ratio", 1, true)
        or string_find(lowerName, "tlm ratio", 1, true)
        or string_find(lowerName, "tlm. ratio", 1, true)
        or lowerName == "telem ratio"
        or lowerName == "tlm ratio"
        or lowerName == "ratio" then
        return "ratio"
    end

    if string_find(lowerName, "power", 1, true)
        or string_find(lowerName, "switch", 1, true)
        or string_find(lowerName, "model", 1, true)
        or string_find(lowerName, "vtx", 1, true)
        or string_find(lowerName, "wifi", 1, true)
        or string_find(lowerName, "ble", 1, true)
        or string_find(lowerName, "band", 1, true)
        or string_find(lowerName, "domain", 1, true)
        or string_find(lowerName, "bind", 1, true) then
        return nil
    end

    local hasRateOptions = false
    local hasRatioOptions = false
    for i = 1, #options do
        if optionLooksLikeRate(options[i]) then hasRateOptions = true end
        if optionLooksLikeRatio(options[i]) then hasRatioOptions = true end
    end

    if hasRateOptions and not hasRatioOptions then return "rate" end
    if hasRatioOptions and not hasRateOptions then return "ratio" end

    return nil
end

-- DVDA's handset rate is air rate / repeats; telemetry ratios and the flight controller count air packets.
local DVDA_AIR_RATE_BY_MODE = {
    d250 = 1000,
    d500 = 1000,
    dk250 = 1000,
    dk500 = 1000,
    d50hz = 200
}

local function parseRateFromLabel(label)
    if type(label) ~= "string" or label == "" then return nil end
    local lower = string_lower(label)
    local mode = string.match(lower, "^%s*(%w+)")
    local airRate = DVDA_AIR_RATE_BY_MODE[mode]
    if airRate then return airRate end
    -- Unknown D-modes keep the existing numeric parsing below.
    
    if string_find(lower, "2.4g", 1, true) and not string_find(lower, "hz", 1, true) then return nil end
    if string_find(lower, "ghz", 1, true) then return nil end
    if string_find(lower, "mhz", 1, true) and not string_find(lower, "hz", 1, true) then return nil end
    
    local rateStr = string.match(lower, "(%d+)%s*hz")
    if rateStr then
        local rateNum = tonumber(rateStr)
        if rateNum and rateNum >= 25 and rateNum <= 1000 then
            return rateNum
        end
    end
    
    local _, modeDigits = string.match(lower, "^%s*([dfk])(%d+)")
    if modeDigits then
        local modeNum = tonumber(modeDigits)
        if modeNum and modeNum >= 25 and modeNum <= 1000 then
            return modeNum
        end
    end
    
    local KNOWN_RATES = { 1000, 500, 333, 250, 200, 150, 100, 50, 25 }
    for _, rate in ipairs(KNOWN_RATES) do
        if string_find(lower, "%f[%d]" .. tostring(rate) .. "%f[%D]") then
            return rate
        end
    end
    
    return nil
end

local function parseRatioLabel(label)
    if type(label) ~= "string" or label == "" then return nil, "unknown" end
    local lowerLabel = string_lower(label)
    if string_find(lowerLabel, "std", 1, true) then return nil, "std" end
    if string_find(lowerLabel, "race", 1, true) then return nil, "race" end
    if string_find(lowerLabel, "off", 1, true) then return nil, "off" end
    
    local ratio = string.match(lowerLabel, "1%s*[:/]%s*(%d+)")
    if ratio then return tonumber(ratio), "explicit" end
    
    local colonRatio = string.match(lowerLabel, "[:/]%s*(%d+)")
    if colonRatio then return tonumber(colonRatio), "explicit" end
    
    local num = tonumber(string.match(lowerLabel, "(%d+)"))
    if num and (num == 2 or num == 4 or num == 8 or num == 16 or num == 32 or num == 64 or num == 128) then
        return num, "explicit"
    end
    
    return nil, "unknown"
end

local function parseTelemetryField()
    if #fieldData < 3 then return end

    local fieldTypeByte = fieldData[2] or 0
    local fieldType = fieldTypeByte % 128
    local hidden = fieldTypeByte >= 128
    if hidden or fieldType ~= TYPE_TEXT_SELECTION then return end

    local name, offset = fieldGetStrOrOpts(fieldData, 3, false)
    local options, valOffset = fieldGetStrOrOpts(fieldData, offset, true)
    local selectedIndex = fieldData[valOffset] or 0
    local selectedLabel = options and options[selectedIndex + 1] or nil

    if not selectedLabel and options and #options > 0 then
        selectedLabel = options[1]
    end

    -- The two power fields, by name, before the rate and ratio test below turns every name with
    -- "power" in it away.
    PowerRead = PowerRead or loadModule("lib/elrs_power.lua")
    local powerKind = PowerRead and PowerRead.classify(name) or nil
    if powerKind then
        local field = PowerRead.parseSelection(fieldData)
        if powerKind == "max" then
            maxPowerSeen = true
            moduleMaxPower = PowerRead.maxPowerMilliwatts(field)
            moduleMaxPowerLabel = field and field.options[field.value + 1] or nil
            moduleMaxPowerField = field and {
                id = currentField, name = field.name, options = field.options,
                selectedIndex = field.value, selectedLabel = moduleMaxPowerLabel,
                unit = field.unit, milliwatts = moduleMaxPower,
            } or nil
        else
            dynamicPowerSeen = true
            moduleDynamicPower = PowerRead.dynamicOn(field)
            moduleDynamicPowerLabel = field and field.options[field.value + 1] or nil
            moduleDynamicPowerField = field and {
                id = currentField, name = field.name, options = field.options,
                selectedIndex = field.value, selectedLabel = moduleDynamicPowerLabel,
                unit = field.unit, enabled = moduleDynamicPower,
            } or nil
        end
        logMsg("parseTelemetryField: power field " .. powerKind .. " maxPower=" .. tostring(moduleMaxPower)
            .. " dynamic=" .. tostring(moduleDynamicPower))
        return
    end

    local lowerName = string_lower(name or "")
    local fieldKind = classifyChoiceField(lowerName, options or {})

    logMsg("parseTelemetryField: fieldId=" .. tostring(currentField) .. " name='" .. tostring(name) .. "' kind=" .. tostring(fieldKind) .. " selectedIndex=" .. tostring(selectedIndex) .. " selectedLabel='" .. tostring(selectedLabel) .. "'")

    if selectedLabel == nil or fieldKind == nil then return end

    if fieldKind == "rate" then
        local rateNum = parseRateFromLabel(selectedLabel)
        if rateNum then
            rateField = { id = currentField, name = name, options = options, selectedIndex = selectedIndex, selectedLabel = selectedLabel, rate = rateNum }
            moduleRateLabel = selectedLabel
            logMsg("parseTelemetryField: rateField matched - rate=" .. tostring(rateNum) .. " label='" .. tostring(selectedLabel) .. "'")
        else
            logMsg("parseTelemetryField: fieldKind rate rejected parseRateFromLabel for label='" .. tostring(selectedLabel) .. "'", "warn")
        end
    elseif fieldKind == "ratio" then
        ratioField = { id = currentField, name = name, options = options, selectedIndex = selectedIndex, selectedLabel = selectedLabel }
        moduleRatioLabel = selectedLabel
        logMsg("parseTelemetryField: ratioField matched - label='" .. tostring(selectedLabel) .. "'")
    end
end

local function resolveEffectiveRatio(packetRate, ratioKind, explicitRatio)
    if ratioKind == "explicit" then return explicitRatio end
    if ratioKind == "std" or ratioKind == "race" then
        return STD_TLM_RATIO_BY_PACKET_RATE[packetRate]
    end
    return nil
end

local function findRateTarget(field, targetRate)
    if type(field) ~= "table" or type(field.options) ~= "table" then return nil, nil end
    -- An air rate can describe several modes, so keep the current mode when it already matches.
    local selectedIndex = field.selectedIndex
    local selectedLabel = selectedIndex and field.options[selectedIndex + 1]
    if selectedLabel and parseRateFromLabel(selectedLabel) == targetRate then
        return selectedIndex, selectedLabel
    end
    
    local bestIdx = nil
    local bestLabel = nil
    local bestScore = -1

    for i = 1, #field.options do
        local label = field.options[i]
        if parseRateFromLabel(label) == targetRate then
            local score = 0
            local lowerLabel = string_lower(label)
            
            local prefix = string.match(lowerLabel, "^%s*([a-z]+)%d")
            if not prefix or prefix == "" then
                score = 10 -- Standard rate (no letter prefix)
            elseif DVDA_AIR_RATE_BY_MODE[string.match(lowerLabel, "^%s*(%w+)")] then
                score = 0 -- Prefer a non-repeated mode when choosing a different rate.
            else
                score = 1
            end
            
            if string_find(lowerLabel, "hz", 1, true) then
                score = score + 2
            end

            if score > bestScore then
                bestScore = score
                bestIdx = i - 1
                bestLabel = label
            end
        end
    end
    
    if bestLabel then
        logMsg("findRateTarget: mapped " .. tostring(targetRate) .. "Hz to module option '" .. tostring(bestLabel) .. "' (idx=" .. tostring(bestIdx) .. ", score=" .. tostring(bestScore) .. ")")
    end
    
    return bestIdx, bestLabel
end

local function findRatioTarget(field, targetRatio)
    if type(field) ~= "table" or type(field.options) ~= "table" then return nil, nil end
    for i = 1, #field.options do
        local explicitRatio, ratioKind = parseRatioLabel(field.options[i])
        if ratioKind == "explicit" and explicitRatio == targetRatio then
            return i - 1, field.options[i]
        end
    end
    return nil, nil
end

local function completeTask()
    -- Keep the cleanup owed until both effects have run. In particular a
    -- stopped callback after invalidation must not invalidate another reader
    -- that acquired the provider after our lease was released.
    if not completion then
        completion = {
            dirty = state == "ping" or state == "read" or state == "write",
            invalidate = state == "write" or state == "write_rf",
            provider = _G.rfsuite and _G.rfsuite.elrs_config,
            release = true
        }
    end
    local pending = completion
    if pending.provider then
        if pending.invalidate then
            pending.provider.invalidate(nil)
            pending.invalidate = false
        end
        if pending.release then
            pending.provider.release("diagnostics", pending.dirty)
            pending.release = false
        end
    end
    state = "done"
    taskComplete = true
    completion = nil
end

local function syncRotorflightToElrs(fcConfig)
    clearPendingWrites()
    local ratioIdx, ratioLbl = findRatioTarget(ratioField, fcConfig.linkRatio)
    local rateIdx, rateLbl = findRateTarget(rateField, fcConfig.linkRate)

    if ratioField and ratioIdx ~= nil and ratioField.selectedIndex ~= ratioIdx then
        pendingWriteCount = pendingWriteCount + 1
        pendingWrites[pendingWriteCount] = { fieldKind = "ratio", fieldId = ratioField.id, fieldName = ratioField.name, value = ratioIdx, label = ratioLbl }
    end
    if rateField and rateIdx ~= nil and rateField.selectedIndex ~= rateIdx then
        pendingWriteCount = pendingWriteCount + 1
        pendingWrites[pendingWriteCount] = { fieldKind = "rate", fieldId = rateField.id, fieldName = rateField.name, value = rateIdx, label = rateLbl }
    end

    if pendingWriteCount > 0 then
        setStatus("status_writing_elrs")
        state = "write"
        nextActionAt = 0
    else
        setStatus("status_elrs_probe_complete")
        completeTask()
    end
end

local function syncElrsToRotorflight(fcConfig, moduleRate, moduleRatioLabel, ratioKind, effectiveRatio)
    local session = getSession()
    local requireModule = _G.rfsuite.require or loadModule
    local msp = requireModule("tasks/msp/runtime.lua")
    local api = requireModule("tasks/msp/api/telemetry_config.lua")
    local pipeline = requireModule("tasks/msp/save_pipeline.lua")
    local record = rfRead and rfRead.done and rfRead.record
    if not effectiveRatio or effectiveRatio < 1 or effectiveRatio > 65535 or not moduleRate or moduleRate < 1 or moduleRate > 65535
        or not session or not record or not api or not pipeline
        or api.currentRecord(session, msp) ~= record then
        logMsg("syncElrsToRotorflight: missing parameters - rate=" .. tostring(moduleRate) .. " ratio=" .. tostring(effectiveRatio), "warn")
        setStatus("status_rotorflight_write_failed")
        completeTask()
        return
    end

    local config = record.config
    local matched = config.linkRate == moduleRate and config.linkRatio == effectiveRatio and config.mode == 1
    -- Values the flight controller runs already need no restart, unless one is owed for a write of them whose store was lost.
    local restarts = not matched or pipeline.unstored(api.writeCommand, true)
    if not restarts and not forceRfCommit then
        setStatus("status_rf_matches_elrs")
        completeTask()
        return
    end

    local steps, stored = {}, record
    if matched then
        logMsg("syncElrsToRotorflight: values match, stored again" .. (restarts and ", a restart is still owed" or ""), "info")
    else
        local writeBuffer = {}
        for i = 1, #record.buffer do writeBuffer[i] = record.buffer[i] end
        -- Only these link fields change; preserve every sensor and other raw byte.
        writeBuffer[8] = 1
        writeBuffer[9] = moduleRate % 256
        writeBuffer[10] = math_floor(moduleRate / 256)
        writeBuffer[11] = effectiveRatio % 256
        writeBuffer[12] = math_floor(effectiveRatio / 256)
        steps[1] = {command = api.writeCommand, label = "MSP_SET_TELEMETRY_CONFIG", payload = writeBuffer}
        local parsed = {}
        for k, v in pairs(record.parsed) do parsed[k] = v end
        parsed.buffer = writeBuffer
        parsed.crsf_telemetry_mode, parsed.crsf_telemetry_link_rate, parsed.crsf_telemetry_link_ratio = 1, moduleRate, effectiveRatio
        stored = api.prepareRecord(parsed, record.readIdentity)
    end

    local ticket = {}
    local write = {ticket = ticket, pipeline = pipeline, api = api, msp = msp, session = session,
        record = record, stored = stored, epoch = generation, owes = restarts and ownerRestarts}
    -- Publish the exact caller ticket before acquiring the shared transmit slot.
    rfWrite = write
    state = "write_rf"
    setStatus(matched and "status_saving_rotorflight" or "status_writing_rotorflight")
    local readRecord = session.telemetryConfigRecord
    session.telemetryConfigRecord = nil
    local accepted = pipeline.startBackground({
        client = ownerClient,
        pageId = "elrs_fc_sync",
        waits = true,
        restartBehind = restarts and (ownerRestarts and api.writeCommand or true),
        steps = steps,
        ticket = ticket,
        commitOnly = matched and true or nil,
        guard = function()
            return rfWrite == write and write.epoch == generation and (not ownerAllowed or ownerAllowed())
                and writeRefusal() == nil and session.telemetryConfigRecord == nil
                and session.telemetry_config == record.parsed and session.telemetryConfigBuffer == record.buffer
                and session.crsfTelemetryConfig == record.config and api.readIdentityCurrent(session, record.readIdentity, msp)
        end,
        onDone = function()
            if rfWrite == write and write.epoch == generation and (not ownerAllowed or ownerAllowed()) then pollRfWrite() end
        end
    }, record.readIdentity)
    if not accepted then
        session.telemetryConfigRecord = readRecord -- nothing has gone out
        failWrite("status_rotorflight_write_failed")
        rfWrite = nil
        return
    end
    ticket.accepted = true
end

local function finalize()
    local session = getSession()
    local provider = configProvider()
    if provider and manualSyncMode == SYNC_MODE_OFF then
        provider.publish(provider.currentIdentity(), {
            status = (moduleRateLabel or moduleRatioLabel or moduleMaxPowerLabel or moduleDynamicPowerLabel)
                and "ready" or "unavailable",
            reason = "diagnostics",
            moduleName = moduleName,
            packetRate = moduleRateLabel, telemetryRatio = moduleRatioLabel,
            maxPower = moduleMaxPowerLabel, dynamic = moduleDynamicPowerLabel,
            fields = {
                packetRate = rateField, telemetryRatio = ratioField,
                maxPower = moduleMaxPowerField, dynamic = moduleDynamicPowerField,
            },
        }, nowSeconds())
    end
    local fcConfig = session and session.crsfTelemetryConfig
    
    local moduleRate = parseRateFromLabel(moduleRateLabel)
    local explicitRatio, ratioKind = parseRatioLabel(moduleRatioLabel)
    local effectiveRatio = resolveEffectiveRatio(moduleRate, ratioKind, explicitRatio)

    logMsg("finalize: moduleRateLabel='" .. tostring(moduleRateLabel) .. "' moduleRate=" .. tostring(moduleRate) .. " ratioLabel='" .. tostring(moduleRatioLabel) .. "' effectiveRatio=" .. tostring(effectiveRatio))

    if session then
        session.elrsLinkConfig = {
            packetRateLabel = moduleRateLabel,
            packetRate = moduleRate,
            telemetryRatioLabel = moduleRatioLabel,
            telemetryRatio = effectiveRatio,
            telemetryRatioEffective = effectiveRatio,
            telemetryRatioKind = ratioKind,
            maxPowerMilliwatts = moduleMaxPower,
            dynamicPower = moduleDynamicPower
        }
    end

    if manualSyncMode == SYNC_MODE_OFF then
        setStatus("status_probe_complete")
        completeTask()
    elseif manualSyncMode == SYNC_MODE_ELRS_TO_ROTORFLIGHT then
        syncElrsToRotorflight(fcConfig, moduleRate, moduleRatioLabel, ratioKind, effectiveRatio)
    else
        syncRotorflightToElrs(fcConfig)
    end
end

function M.reset()
    -- Retire the exact ticket before releasing ownership. Its guard also
    -- refuses any queued send left behind by a stopped reset.
    generation = generation + 1
    if rfWrite then
        rfWrite.pipeline.cancelBackground(rfWrite.ticket)
        local result = rfWrite.ticket.result
        if rfWrite.owes and result and result.saved == true then owedRestart = result end
        rfWrite = nil
    end
    rfRead, forceRfCommit = nil, nil
    -- A page build resets an unstarted task. Do not load the provider just to release a lease this
    -- task cannot yet own; start/wakeup loads it when a parameter conversation can actually run.
    local rf = _G.rfsuite
    local provider = rf and rf.elrs_config
    if completion then completeTask()
    elseif provider then provider.release("diagnostics", state == "ping" or state == "read" or state == "write") end
    taskComplete = false
    configWaitStartedAt = 0
    probeStartedAt = 0
    nextActionAt = 0
    state = "idle"
    deviceId = CRSF_ADDRESS_CRSF_TRANSMITTER
    fieldCount = 0
    currentField = 1
    currentChunk = 0
    expectedChunksRemain = -1
    rateField = nil
    ratioField = nil
    moduleRateLabel = nil
    moduleRatioLabel = nil
    moduleMaxPower = nil
    moduleDynamicPower = nil
    moduleMaxPowerLabel = nil
    moduleDynamicPowerLabel = nil
    moduleMaxPowerField = nil
    moduleDynamicPowerField = nil
    moduleName = nil
    maxPowerSeen = false
    dynamicPowerSeen = false
    clearFieldData()
    clearPendingWrites()
    yesArmCount = nil
    walkArmCount = nil
    setStatus("status_idle")
end

-- Reset alone schedules another probe. A cancelled page probe releases its reader and stays
-- complete until the next explicit start, which resets all fields and time limits again.
function M.cancel()
    M.reset()
    state = "done"
    taskComplete = true
    setStatus("status_stopped_armed")
end

local function handleDeviceInfo(data)
    -- data[1] = Dest (0xEA)
    -- data[2] = Source Address
    local srcAddr = data[2] or 0x00
    
    -- If we are already reading or writing a specific device, ignore others
    if state ~= "ping" then return end

    local newName, offset = fieldGetStrOrOpts(data, 3, false)
    local serial = 0
    for i = 0, 3 do
        serial = serial * 256 + (data[offset + i] or 0)
    end
    
    local lowerName = string_lower(newName or "")
    -- The address identifies nothing on its own: 0xEE is the CRSF transmitter address of the
    -- protocol, so any transmitter module answers on it, and the ping above is a broadcast that
    -- reaches every device on the link. What says ExpressLRS is the serial -- their own module
    -- script reads the same four bytes for the same decision -- with the name as a fallback. The
    -- address then answers the second question, whether this ExpressLRS device is the transmitter
    -- module: packet rate and telemetry ratio are its fields, and the writes below go to it.
    local isExpressLrs = (serial == ELRS_SERIAL_ID)
        or string_find(lowerName, "elrs", 1, true)
        or string_find(lowerName, "expresslrs", 1, true)
    local isElrs = isExpressLrs and (srcAddr == CRSF_ADDRESS_CRSF_TRANSMITTER)
    
    if not isElrs then 
        logMsg("handleDeviceInfo: ignoring non-ELRS device '" .. tostring(newName) .. "' at " .. string.format("0x%02X", srcAddr) .. " serial=" .. string.format("0x%08X", serial))
        return 
    end

    deviceId = srcAddr
    moduleName = newName
    fieldCount = data[offset + 12] or 0
    logMsg("handleDeviceInfo: found ELRS module '" .. tostring(newName) .. "' at " .. string.format("0x%02X", deviceId) .. " with " .. tostring(fieldCount) .. " fields")
    
    currentField = 1
    currentChunk = 0
    expectedChunksRemain = -1
    clearFieldData()
    state = "read"
    nextActionAt = 0
    setStatus("status_reading_module")
    if fieldCount <= 0 then finalize() end
end

local function handleParameterEntry(data)
    if state ~= "read" then return end
    
    local src = data[2] or 0
    local fld = data[3] or 0
    if src ~= deviceId or fld ~= currentField then 
        logMsg("handleParameterEntry: mismatch src=" .. string.format("0x%02X", src) .. " (expected " .. string.format("0x%02X", deviceId) .. ") fld=" .. tostring(fld) .. " (expected " .. tostring(currentField) .. ")")
        return 
    end

    logMsg("handleParameterEntry: received field=" .. tostring(fld) .. " chunk=" .. tostring(data[4] or 0))

    local chunksRemain = data[4] or 0
    expectedChunksRemain = chunksRemain - 1
    for i = 5, #data do fieldData[#fieldData + 1] = data[i] end

    if chunksRemain > 0 then
        currentChunk = currentChunk + 1
        nextActionAt = 0
        return
    end

    parseTelemetryField()
    currentField = currentField + 1
    currentChunk = 0
    expectedChunksRemain = -1
    clearFieldData()
    nextActionAt = 0

    -- ExpressLRS registers the TX Power folder after Packet Rate and Telem Ratio, so the walk goes
    -- on past them until Max Power and Dynamic are in as well. A further field is a further name
    -- here and a further condition on this line.
    if (moduleRateLabel and moduleRatioLabel and maxPowerSeen and dynamicPowerSeen) or currentField > fieldCount then
        logMsg("handleParameterEntry: discovery complete")
        finalize()
    end
end

local function isSimulation()
  if type(getVersion) == "function" then
    local ok, _, fw = pcall(getVersion)
    if ok and type(fw) == "string" then
      local fwl = string_lower(fw)
      if string_find(fwl, "simu", 1, true) ~= nil then return true end
    end
  end
  return false
end

local CrsfManager = nil

-- The armed backstop, and it is here rather than at the button for two reasons.
--
-- The press that starts a sync is not the write. The module is pinged, then every parameter is
-- read in chunks, and only after all that does a PARAMETER_WRITE leave -- seconds later, one per
-- WRITE_DELAY_SECONDS. A check taken at the press therefore covers the press and not the window
-- after it, and the craft can be armed inside that window with the button already greyed out, so
-- the pilot cannot stop it either.
--
-- And this task has more than one caller. The diagnostics page drives it, and so does the setup
-- assistant's link procedure, from three separate places including a combo's own `set`. This
-- function is the single point all of their write paths pass through.
--
-- A probe only reads and is left alone. The refusal fails CLOSED: a predicate that cannot be
-- loaded is not a licence to write, which is the rule lib/armed.lua states for itself.
--
-- Being disarmed NOW is not enough. The tool wakes a page only while the craft is not armed, so
-- this function never runs during an armed period: a sync that was walking when the craft was
-- armed would simply carry on at the first pass after the disarm, and write on the strength of
-- a yes given before the flight. So the yes is tied to the disarmed period it was given in --
-- lib/armed.lua counts every change of its answer, the host asks it on every pass whether or not
-- it wakes the page, and a count that has moved since the yes ends the sync here. The count is a
-- witness only when it is the host's own instance, so a module that was not loaded through the
-- suite's shared cache refuses as well.
local Armed = nil
local armedShared = false

local function armedModule()
    if Armed == nil then
        if _G.rfsuite and _G.rfsuite.require then
            Armed = _G.rfsuite.require("lib/armed.lua")
            armedShared = true
        else
            Armed = loadModule("lib/armed.lua")
        end
        if type(Armed) ~= "table" then
            Armed = false
            logMsg("lib/armed.lua did not load; a sync will be refused rather than risked", "error")
        end
    end
    if type(Armed) ~= "table" then return nil end
    return Armed
end

local function armedUsable()
    local armed = armedModule()
    if not armed or not armedShared or type(armed.isArmed) ~= "function"
        or type(armed.changeCount) ~= "function" then
        return nil
    end
    return armed
end

-- The count at this moment. The current answer is asked for first: a disarm that nobody has
-- asked about yet would otherwise be counted only after the yes, and end a sync that was
-- confirmed on a disarmed model.
local function armChangeCount()
    local armed = armedUsable()
    if not armed then return nil end
    armed.isArmed()
    return armed.changeCount()
end

-- Why a write may not go on, as the status that says so; nil when it may.
writeRefusal = function()
    local armed = armedUsable()
    if not armed then return "status_arming_unknown" end
    if armed.isArmed() == true then return "status_stopped_armed" end
    if yesArmCount == nil or armed.changeCount() ~= yesArmCount then return "status_stopped_armed" end
    -- The configuration in the session can be the one of another flight controller by now.
    local msp = _G.rfsuite.require and _G.rfsuite.require("tasks/msp/runtime.lua")
    if msp and msp.pageGivenUp and msp.pageGivenUp() then return "status_rotorflight_write_failed" end
    return nil
end

-- A write the queue gave up on. The tool clears the MSP queue when the model is armed, and that
-- reaches the handlers below; it is the arming the row has to name then, not a failed write.
failWrite = function(key)
    setStatus(writeRefusal() or key)
    completeTask()
end

pollRfWrite = function()
    if completion or taskComplete then
        if completion then completeTask() end
        rfWrite = nil
        return
    end
    local write = rfWrite
    local result = write.ticket.result
    if result then
        if result.saved == true then
            if write.owes then owedRestart = result end
            local session, original, stored = write.session, write.record, write.stored
            -- A stopped publication can resume using exactly these two records.
            -- A newer accepted read or a different board cannot be replaced.
            if write.epoch == generation and write.api.readIdentityCurrent(session, original.readIdentity, write.msp)
                and (session.telemetryConfigRecord == nil or session.telemetryConfigRecord == stored)
                and (session.telemetry_config == original.parsed or session.telemetry_config == stored.parsed)
                and (session.telemetryConfigBuffer == original.buffer or session.telemetryConfigBuffer == stored.buffer)
                and (session.crsfTelemetryConfig == original.config or session.crsfTelemetryConfig == stored.config) then
                write.api.publishPrepared(session, stored, write.msp)
                setStatus("status_rotorflight_updated")
            else
                setStatus("status_rotorflight_write_failed")
            end
            completeTask()
        else
            local commit = result.commitSent or result.step == "commit" or result.phase == "commit"
            failWrite(commit and "status_rotorflight_save_failed" or "status_rotorflight_write_failed")
        end
        rfWrite = nil
        return
    end

    local refusal = writeRefusal()
    if refusal then
        write.pipeline.cancelBackground(write.ticket)
        -- Cancellation may have reconciled an already observed EEPROM reply
        -- through onDone. Do not overwrite that stored result with a refusal.
        if rfWrite ~= write then return end
        if write.ticket.result then return pollRfWrite() end
        setStatus(refusal)
        completeTask()
        rfWrite = nil
        return
    end
    local tasks = _G.rfsuite and _G.rfsuite.tasks
    local shared = tasks and tasks.savePipeline
    local active = shared and shared.run
    if write.pipeline.isWaiting(write.ticket) then return end
    if not active or active.ticket ~= write.ticket then
        -- Dispatch stopped before acquiring the slot, so there is no run to wait for.
        failWrite("status_rotorflight_write_failed")
        rfWrite = nil
    elseif active.phase == write.pipeline.PHASE.COMMIT then
        setStatus("status_saving_rotorflight")
    end
end

function M.wakeup()
    if ownerAllowed and not ownerAllowed() then M.reset(); taskComplete = true; return end
    if rfWrite then pollRfWrite(); return end
    if completion then completeTask(); return end
    if taskComplete then return end
    local now = nowSeconds()
    local session = getSession()

    -- `state == "write"` and `"write_rf"` cover active writes; the mode covers a sync from the moment
    -- it is started, before the walk has reached its writes.
    local refusal = (state == "write" or state == "write_rf" or manualSyncMode ~= SYNC_MODE_OFF) and writeRefusal() or nil
    if refusal then
        logMsg("sync abandoned: " .. refusal, "warn")
        setStatus(refusal)
        clearPendingWrites()
        completeTask()
        return
    end

    -- A probe writes nothing, but one that spanned an arming wakes with its time limits spent
    -- and would end on half a walk -- and a timeout still records what it had read as the
    -- module's settings. So a probe stops the same way; Probe starts a fresh one.
    local count = armChangeCount()
    if walkArmCount == nil then walkArmCount = count end
    if count ~= walkArmCount then
        logMsg("probe abandoned: the model was armed while it ran", "warn")
        setStatus("status_stopped_armed")
        completeTask()
        return
    end

    if not session or session.isConnected ~= true or session.telemetryType ~= "crsf" then
        if not isSimulation() then
            setStatus("status_requires_active_link")
            completeTask()
            return
        end
    end

    if manualSyncMode == SYNC_MODE_ELRS_TO_ROTORFLIGHT and rfRead and rfRead.done and not rfRead.record then
        setStatus("status_rotorflight_config_not_ready")
        completeTask()
        return
    end
    if not session.crsfTelemetryConfig or (manualSyncMode == SYNC_MODE_ELRS_TO_ROTORFLIGHT and (not rfRead or not rfRead.done)) then
        if configWaitStartedAt == 0 then
            configWaitStartedAt = now
            setStatus("status_waiting_rotorflight_config")
        elseif (now - configWaitStartedAt) >= DISCOVERY_TIMEOUT_SECONDS then
            logMsg("Skipping ELRS link probe: CRSF telemetry config not ready", "warn")
            setStatus("status_rotorflight_config_not_ready")
            completeTask()
        end
        return
    end

    local provider = configProvider()
    if not CrsfManager then CrsfManager = loadModule("lib/crsf.lua") end
    if not provider or not CrsfManager then return end
    local drained, usedPopBudget = provider.drain({ owner = "diagnostics", crsf = CrsfManager, now = now })
    if not drained or usedPopBudget or not provider.acquire("diagnostics") then return end

    if state == "idle" then
        configWaitStartedAt = 0
        probeStartedAt = now
        state = "ping"
        nextActionAt = 0
        logMsg("Starting ELRS link probe (pinging 0xEE from 0xEA)")
        setStatus("status_pinging_module")
    end

    -- Simulator logic: inject dummy frames
    if isSimulation() then
        if state == "ping" and now >= nextActionAt then
            local dummyInfo = {
                CRSF_ADDRESS_RADIO_TRANSMITTER, CRSF_ADDRESS_CRSF_TRANSMITTER,
                string.byte('E'), string.byte('L'), string.byte('R'), string.byte('S'), 0x00,
                0x45, 0x4C, 0x52, 0x53, -- Serial ID
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                0x02 -- fieldCount
            }
            handleDeviceInfo(dummyInfo)
        elseif state == "read" and now >= nextActionAt then
            if currentField == 1 then
                local dummyRate = {
                    CRSF_ADDRESS_RADIO_TRANSMITTER, deviceId, currentField, 0x00,
                    0x00, -- parent
                    TYPE_TEXT_SELECTION,
                    string.byte('P'), string.byte('a'), string.byte('c'), string.byte('k'), string.byte('e'), string.byte('t'), string.byte(' '), string.byte('R'), string.byte('a'), string.byte('t'), string.byte('e'), 0x00,
                    string.byte('5'), string.byte('0'), string.byte('0'), string.byte('H'), string.byte('z'), 0x00,
                    0x00 -- selectedIndex
                }
                handleParameterEntry(dummyRate)
            elseif currentField == 2 then
                local dummyRatio = {
                    CRSF_ADDRESS_RADIO_TRANSMITTER, deviceId, currentField, 0x00,
                    0x00, -- parent
                    TYPE_TEXT_SELECTION,
                    string.byte('T'), string.byte('e'), string.byte('l'), string.byte('e'), string.byte('m'), string.byte(' '), string.byte('R'), string.byte('a'), string.byte('t'), string.byte('i'), string.byte('o'), 0x00,
                    string.byte('1'), string.byte(':'), string.byte('4'), 0x00,
                    0x00 -- selectedIndex
                }
                handleParameterEntry(dummyRatio)
            end
        end
    end

    -- Process frames via CrsfManager
    if CrsfManager then
        local info = CrsfManager.popFrame(CRSF_FRAMETYPE_DEVICE_INFO)
        if info then handleDeviceInfo(info) end
        local entry = CrsfManager.popFrame(CRSF_FRAMETYPE_PARAMETER_SETTINGS_ENTRY)
        if entry then handleParameterEntry(entry) end
    end

    if taskComplete then return end

    if state == "ping" and (now - probeStartedAt) >= DISCOVERY_TIMEOUT_SECONDS then
        logMsg("ELRS probe failed: discovery timeout (no device info response)", "warn")
        setStatus("status_no_module")
        completeTask()
        return
    end

    if state == "read" and (now - probeStartedAt) >= READ_TIMEOUT_MAX_SECONDS then
        logMsg("ELRS probe failed: read timeout", "warn")
        setStatus("status_read_timeout")
        finalize()
        return
    end

    if now < nextActionAt then return end

    if state == "ping" then
        if type(crossfireTelemetryPush) == "function" then
            logMsg("pinging 0xEE from 0xEA")
            crossfireTelemetryPush(CRSF_FRAMETYPE_DEVICE_PING, {CRSF_ADDRESS_CRSF_TRANSMITTER, CRSF_ADDRESS_RADIO_TRANSMITTER})
        end
        nextActionAt = now + PING_RETRY_SECONDS
    elseif state == "read" then
        if type(crossfireTelemetryPush) == "function" then
            -- Note: Using 0xEF as source (handsetId) for parameter reads
            logMsg("requesting field " .. tostring(currentField) .. " from " .. string.format("0x%02X", deviceId))
            crossfireTelemetryPush(CRSF_FRAMETYPE_PARAMETER_READ, {deviceId, CRSF_ADDRESS_ELRS_LUA, currentField, currentChunk})
        end
        nextActionAt = now + READ_TIMEOUT_SECONDS
    elseif state == "write" then
        local action = pendingWrites[pendingWriteIndex]
        if not action then completeTask(); return end
        if type(crossfireTelemetryPush) == "function" then
            -- Note: Using 0xEF as source (handsetId) for parameter writes
            logMsg("writing field " .. tostring(action.fieldId) .. " to " .. string.format("0x%02X", deviceId))
            crossfireTelemetryPush(CRSF_FRAMETYPE_PARAMETER_WRITE, {deviceId, CRSF_ADDRESS_ELRS_LUA, action.fieldId, action.value})
        end
        setStatus("status_writing_prefix", tostring(action.fieldName))
        pendingWriteIndex = pendingWriteIndex + 1
        if pendingWriteIndex > pendingWriteCount then
            setStatus("status_elrs_updated")
            completeTask()
        else
            nextActionAt = now + WRITE_DELAY_SECONDS
        end
    end
end

function M.start(mode, readTicket, commitOnlyWhenMatching)
    manualSyncMode = mode or SYNC_MODE_OFF
    M.reset()
    if manualSyncMode == SYNC_MODE_ELRS_TO_ROTORFLIGHT then
        local session = getSession()
        rfRead = readTicket or {record = session and session.telemetryConfigRecord, done = true}
        forceRfCommit = commitOnlyWhenMatching == true
    end
    local provider = configProvider()
    -- The hosted tool pauses the dashboard audio loop. Preempt any audio or standby parameter
    -- read before waiting for this task's lease; invalidate supplies the bounded late-frame drain.
    if provider then provider.invalidate(nil) end
    yesArmCount = armChangeCount()
    taskComplete = false
    return true
end

-- What the walk found, so a caller can offer the CHOICE rather than only the two syncs.
--
-- Both sync modes answer the question "which side wins"; neither lets the pilot say what the link
-- should actually run at, and the option list needed for that is already here -- it was read off
-- the module and then used only to compare. Returned as-is rather than copied: the caller reads
-- it, and the walk owns it.
function M.getRateField() return rateField end
function M.getRatioField() return ratioField end

-- Write ONE option of one field, without the comparison the sync modes make.
--
-- The same queue and the same state the sync modes use, so the write is paced, reported and
-- completed identically -- the difference is only that the value comes from the pilot instead of
-- from the other side of the link. `index` is the module's own zero-based option index, which is
-- what the parameter frame carries.
function M.selectOption(kind, index)
    local field = (kind == "rate") and rateField or ratioField
    if type(field) ~= "table" or type(index) ~= "number" then return false end
    local provider = configProvider()
    if provider then provider.invalidate(nil) end

    local label = field.options and field.options[index + 1] or nil
    clearPendingWrites()
    pendingWriteCount = 1
    pendingWrites[1] = { fieldKind = kind, fieldId = field.id, fieldName = field.name,
                         value = index, label = label }

    manualSyncMode = SYNC_MODE_OFF
    yesArmCount = armChangeCount()
    walkArmCount = yesArmCount
    taskComplete = false
    state = "write"
    nextActionAt = 0
    setStatus("status_writing_elrs")
    return true
end

local function statusFallback()
    local entry = STATUS_TEXT[statusI18nKey]
    return entry and entry.labelFallback or tostring(statusI18nKey)
end

function M.getStatus()
    return statusI18nKey, statusFallback() .. (statusDetail or "")
end

-- The status in the language of `i18n`, for a page to show.
function M.getStatusText(i18n)
    if not statusT then
        Common = Common or loadModule("app/pages/settings/common.lua")
        statusT = Common and Common.pageT("diagnostics_elrs_link") or nil
    end
    local entry = STATUS_TEXT[statusI18nKey]
    local text = statusFallback()
    if entry and statusT then
        text = statusT(i18n, entry.labelKey, entry.labelFallback)
    end
    return text .. (statusDetail or "")
end

function M.isRunning() return not taskComplete or completion ~= nil or rfWrite ~= nil end
function M.getMode() return manualSyncMode end

--- For an owner that restarts itself: what a sync has stored on the flight controller and it does not use before it starts
-- again, the result of that write, or nil. It stands over a reset, until the owner says that it sees to it (`restartTaken`).
function M.restartOwed() return owedRestart end
function M.restartTaken() owedRestart = nil end

M.MODE_PROBE = SYNC_MODE_OFF
M.MODE_ROTORFLIGHT_TO_ELRS = SYNC_MODE_ROTORFLIGHT_TO_ELRS
M.MODE_ELRS_TO_ROTORFLIGHT = SYNC_MODE_ELRS_TO_ROTORFLIGHT

M.reset()
return M
