-- What Setup > Servos > PWM Output and BUS Output have in common: how a servo is read, saved and moved live. The pages draw the
-- values and say which servos are theirs.
--
--   local Servos = loadModule("app/pages/setup/servos/servo_records.lua")(ui, {
--     name = "pwm",               -- of the session's record, the save and the log
--     first = 0,                  -- the raw index of the page's first servo
--     packed = function(outputs, index) ... end,   -- the index MSP_SET_SERVO_CONFIGURATION takes for servo `index` of the page
--     rate = nil,                 -- a fixed value instead of the one that was read
--     count = function(outputs) ... end,           -- how many servos the page has on this flight controller
--   })
--
-- `ui.selectedServoIndex` is the servo on the page, `ui.config` its values, `ui.outputs` what the flight controller said about its
-- outputs: { swash_type, tail_rotor_mode, count, bus }.
--
-- The firmware speaks about servos in TWO index spaces. servoParams() is indexed 0 .. MAX_SUPPORTED_SERVOS-1, with the bus
-- servos starting at BUS_SERVO_OFFSET (8): MSP_SET_SERVO_CENTER and MSP_GET_SERVO_CONFIG take that RAW index.
-- MSP_SERVO_CONFIGURATIONS and MSP_SET_SERVO_CONFIGURATION take a PACKED one: the configured PWM servos first, then all bus
-- servos, with the unconfigured PWM slots between them skipped. The two agree only on a board that configures all eight PWM
-- outputs as servos.
--
-- The whole-table MSP_SERVO_CONFIGURATIONS is not used: every flight controller the suite connects to (12.09 and later) has the
-- single read. With bus servos configured the table's reply is 1 + (getServoCount() + BUS_SERVO_CHANNELS) * 16 bytes -- 353 with
-- four PWM servos, 417 with eight -- while the shared telemetry response buffer the CRSF path serialises into is
-- MSP_TLM_OUTBUF_SIZE = 320 bytes and sbufWriteU8 has no bound check, so the reply is written past the end of a static buffer.
-- Over USB that buffer is much larger and the command is safe there, which is why this is not visible from the configurator.

local MSP_SET_SERVO_CONFIGURATION = 212
local MSP_SET_SERVO_CENTER = 213
-- 0 holds every servo at its centre; 2001 hands them back to the flight controller.
local SERVO_OVERRIDE_CENTER = 0
local SERVO_OVERRIDE_OFF = 2001
-- A changed centre is sent at most every 200 ms while the override is on.
local LIVE_INTERVAL = 0.20
-- The function bits of a port that carries servos, FBUS and SBUS.
local BUS_PORTS = { [524288] = true, [262144] = true }

local function loadModule(path)
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  return ok and mod or nil
end

return function(ui, page)
  local M = {}
  local Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua")
  local LiveOverride = nil

  -- Reached through the global lib/log.lua publishes; absent logger, absent lines.
  local function logf(level, fmt, ...)
    local Log = _G.rfsuite.Log
    if type(Log) == "table" and type(Log.emitf) == "function" then
      pcall(Log.emitf, "rfsuite.servos." .. page.name, level, fmt, ...)
    end
  end

  local function selectedRaw() return page.first + ui.selectedServoIndex end
  local function outputsMissing() return ui.runtime.outputs == nil end

  -- The outputs are read once in a visit and with every Reload; picking a servo reads that one alone.
  local RECORD = {
    key = "setup_servos_" .. page.name,
    pageId = "setup_servos_" .. page.name,
    live = true,
    reads = {
      { api = "mixer_config", when = outputsMissing },
      { api = "status", when = outputsMissing },
      { api = "serial_config", when = outputsMissing },
      { api = "get_servo_config", payload = function()
        ui.runtime.askedRaw = selectedRaw()
        return { ui.runtime.askedRaw }
      end }
    },
    apply = function(ui, records)
      local visit = ui.runtime
      if records.status then
        local outputs = { swash_type = records.mixer_config.swash_type, tail_rotor_mode = records.mixer_config.tail_rotor_mode,
          count = records.status.servo_count, bus = false }
        for i = 1, 12 do
          if BUS_PORTS[records.serial_config["port_" .. i .. "_function_mask"]] then outputs.bus = true end
        end
        visit.outputs, ui.outputs = outputs, outputs
        if ui.selectedServoIndex >= page.count(outputs) then ui.selectedServoIndex = 0 end
      end
      -- The servo that was asked for: another one may have been picked since, and is read then.
      local read, raw = records.get_servo_config.servo_config, visit.askedRaw
      if ui.override then ui.override:snapshot({ raw = raw, mid = read.mid }, { mid = read.mid }) end
      return { raw = raw, mid = read.mid, min = read.min, max = read.max, scaleNeg = read.rneg, scalePos = read.rpos,
        rate = read.rate, speed = read.speed, reverse = read.flags & 1, geometry = (read.flags >> 1) & 1 }
    end,
    show = function(ui, record)
      local values = {}
      for key, value in pairs(record) do values[key] = value end
      ui.config = values
    end
  }

  function M.canSave()
    local visit = ui.runtime
    return Reader.canSave(ui, RECORD) and visit.record.raw == selectedRaw() and page.count(ui.outputs) > 0
  end

  function M.canEdit(visit, token)
    return Reader.canEdit(ui, RECORD, visit, token) and M.canSave()
  end

  -- MSP_SET_SERVO_CENTER takes the RAW index and the centre alone (API 12.09, the oldest the suite connects to), so it changes
  -- nothing else of the servo's record.
  local function sendCentre(queue, record, guard, failed)
    queue:add({
      command = MSP_SET_SERVO_CENTER,
      payload = { record.raw, record.mid % 256, math.floor(record.mid / 256) % 256 },
      isWrite = true,
      sendIf = guard,
      processReply = function() end,
      errorHandler = failed
    })
  end

  -- The override holds every servo, but only the centre of the one on the page is changed live: the selector is locked while it
  -- is on. Reused in every pass, so that nothing is allocated while nothing changes.
  local shown = {}
  local LIVE = {
    api = "servo_override_all",
    on = SERVO_OVERRIDE_CENTER,
    off = SERVO_OVERRIDE_OFF,
    cadence = "periodic",
    interval = LIVE_INTERVAL,
    canStart = M.canSave,
    canSend = M.canSave,
    record = function() return { raw = ui.runtime.record.raw, mid = ui.runtime.record.mid } end,
    values = function(record) return { mid = record.mid } end,
    shown = function() shown.mid = ui.config.mid return shown end,
    with = function(values) return { raw = ui.runtime.record.raw, mid = values.mid } end,
    send = sendCentre
  }

  function M.overrideActive()
    return ui.override ~= nil and ui.override:isOn()
  end

  --- The page's *: `text(on)` and `uncertainText` as in app/pages/lib/live_override.lua, which is loaded here.
  function M.press(text, uncertainText)
    if not LiveOverride then LiveOverride = loadModule("app/pages/lib/live_override.lua") end
    return LiveOverride ~= nil and LiveOverride.press(ui, LIVE, text, uncertainText)
  end

  -- What went out for this servo and was not stored is taken back: a centre sent live, and that of a save that failed, which
  -- may be in the flight controller's RAM without any override.
  local function takeBack(closing)
    local visit = ui.runtime
    -- Not while the servo is being saved once more: it would get between that write and its EEPROM commit, and the old
    -- centre would be stored as the new one.
    local unstored = not Reader.isSaving(RECORD) and visit.unstoredCentre or nil
    local sent = false
    if ui.override then
      -- Also one that was made only after that save, and knows nothing of it.
      if unstored then ui.override:saveFailed() end
      sent = ui.override:leave(closing, unstored ~= nil)
    end
    if not unstored then return end
    if not sent then
      sendCentre(Reader.runtime().getState().queue, unstored)
      logf("info", "servo %d: the stored centre %d sent back after a save that was not stored", unstored.raw, unstored.mid)
    end
    visit.unstoredCentre = nil -- last: once is enough, with the next servo it would be another one's
  end

  --- Another servo is picked. Its values are read before it is shown.
  function M.select(index)
    ui.selectedServoIndex = index
    ui.dirty = false
    Reader.read(ui, RECORD, false)
    if ui.runtime.requestRebuild then ui.runtime.requestRebuild() end
  end

  --- Discard on the question put before another servo is picked.
  function M.discard()
    takeBack()
    ui.dirty = false
  end

  --- `off`: the override ends with it.
  function M.reload(off)
    if not Reader.canReload(ui, RECORD) then return end
    takeBack()
    if off and ui.override then ui.override:off() end
    ui.runtime.outputs = nil
    Reader.reload(ui, RECORD)
  end

  function M.wakeup(requestRebuild)
    Reader.wakeup(ui, RECORD, requestRebuild)
    local visit = ui.runtime
    -- Picked while nothing could be read, right behind a save for example.
    if visit.record and visit.record.raw ~= selectedRaw() and not visit.readPending and not visit.readFailed then
      Reader.read(ui, RECORD, false)
    end
    if ui.override then ui.override:live() end
  end

  function M.view(requestRebuild, text, heading)
    if ui.override and ui.override.ended then return ui.override:notice() end
    local record = ui.runtime.record
    if record and record.raw ~= selectedRaw() and not ui.runtime.readFailed then
      ui.runtime.requestRebuild = requestRebuild
      return "loading", 0, text()
    end
    return Reader.view(ui, RECORD, requestRebuild, text, heading)
  end

  --- Does a save now carry a rate the flight controller has not started with? It sets its timers from it in servoInit() alone.
  -- Behind a save that ended half way what was read is no base for the comparison (Reader.unstored).
  function M.restarts()
    if page.rate or not M.canSave() then return false end
    return ui.config.rate ~= ui.runtime.record.rate or Reader.unstored(ui, "get_servo_config", MSP_SET_SERVO_CONFIGURATION)
  end

  --- `onSaved`: the pilot answered Save to the question put before another servo is picked, and the pick happens once this
  -- servo is stored, never before.
  function M.save(onSaved)
    if not M.canSave() then return false, "loaded_data_missing" end
    local visit, record, values = ui.runtime, ui.runtime.record, ui.config
    local flags = values.reverse + values.geometry * 2
    local payload = { page.packed(ui.outputs, ui.selectedServoIndex) }
    for _, value in ipairs({ values.mid, values.min, values.max, values.scaleNeg, values.scalePos, page.rate or values.rate, values.speed, flags }) do
      value = math.floor(value)
      payload[#payload + 1] = value & 0xFF
      payload[#payload + 1] = (value >> 8) & 0xFF
    end
    local desc = { reboot = M.restarts(), steps = { { label = "MSP_SET_SERVO_CONFIGURATION", command = MSP_SET_SERVO_CONFIGURATION, payload = payload } } }
    local function start(desc)
      local onDone = desc.onDone
      desc.onDone = function(result)
        if onDone then onDone(result) end
        if ui.runtime ~= visit then return end
        visit.unstoredCentre = not result.saved and { raw = record.raw, mid = record.mid } or nil
        if result.saved and onSaved then onSaved() end
        if not result.saved then logf("info", "save not stored: servo %d", record.raw) end
      end
      return Reader.save(ui, RECORD, desc)
    end
    if ui.override then return ui.override:save(start, desc, { raw = record.raw, mid = values.mid }, { mid = values.mid }) end
    return start(desc)
  end

  function M.close()
    takeBack(true)
    ui.outputs = {}
  end

  return M
end
