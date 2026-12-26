local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui
M, ui = Esc.new({
  id = "hw5",
  name = "Hobbywing V5",
  api = "esc_parameters_hw5",
  config = {
    -- Basic (Section 1)
    flight_mode = 0,
    rotation = 0,
    bec_voltage = 0,
    lipo_cell_count = 0,
    cutoff_type = 0,
    volt_cutoff_type = 0,
    cutoff_voltage = 3,

    -- Advanced (Section 2)
    gov_p_gain = 6,
    gov_i_gain = 5,
    startup_time = 15,
    restart_time = 1,
    auto_restart = 25,
    timing = 24,
    startup_power = 2,
    active_freewheel = 0,
    response_time = 0,
    brake_type = 0,
    brake_force = 0
  },
  readsBack = true,
  details = function(bytes, record)
    local Init = M.part("init")
    local model, version, firmware = Init.getEscModel(bytes), Init.getEscVersion(bytes), Init.getEscFirmware(bytes)
    if version == "" then version = record.hardware_version end
    if firmware == "" then firmware = record.firmware_version end
    -- The table of what each ESC of the family has asks for these (hw5/profile.lua).
    _G.rfsuite.session.escDetails = { version = version, model = model, firmware = firmware }
    return model, version, firmware
  end
})

local function isFieldAllowed(field)
  return M.part("profile").isFieldAllowed(field)
end

local function getFieldOptions(field, fallback)
  local Profile = M.part("profile")
  local names = (Profile.getProfile().tables or {})[field] or Profile.PROFILES.default.tables[field]
  if not names then return fallback or {} end
  local options = {}
  for i, label in ipairs(names) do options[i] = { value = i - 1, label = label } end
  return options
end

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- Basic Settings
    if isFieldAllowed("flight_mode") then
      local fmOpts = {
        { value = 0, label = pageText(i18n, "hw5_opt_fixed_wing", "Fixed-wing") },
        { value = 1, label = pageText(i18n, "hw5_opt_heli_linear_throttle", "Heli (Linear Throttle)") },
        { value = 2, label = "Heli (Elf Gov)" },
        { value = 3, label = "Heli (Store Gov)" }
      }
      local flightModeLabel = pageText(i18n, "esc_flight_mode", "Flight Mode")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, flightModeLabel, fmOpts, ui.config.flight_mode, function(val)
        ui.config.flight_mode = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("rotation") then
      local rotOpts = getFieldOptions("rotation", {
        { value = 0, label = "CW" },
        { value = 1, label = "CCW" }
      })
      local rotationLabel = pageText(i18n, "esc_rotation", "Rotation")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, rotationLabel, rotOpts, ui.config.rotation, function(val)
        ui.config.rotation = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("bec_voltage") then
      local becOpts = getFieldOptions("bec_voltage")
      local becVoltageLabel = pageText(i18n, "esc_bec_voltage", "BEC Voltage")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, becVoltageLabel, becOpts, ui.config.bec_voltage, function(val)
        ui.config.bec_voltage = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("lipo_cell_count") then
      local lipoOpts = getFieldOptions("lipo_cell_count")
      local lipoCellsLabel = pageText(i18n, "esc_lipo_cells", "Lipo Cells")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, lipoCellsLabel, lipoOpts, ui.config.lipo_cell_count, function(val)
        ui.config.lipo_cell_count = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("cutoff_type") then
      local cutoffTypeOpts = {
        { value = 0, label = pageText(i18n, "hw5_opt_soft_cutoff", "Soft Cutoff") },
        { value = 1, label = pageText(i18n, "hw5_opt_hard_cutoff", "Hard Cutoff") }
      }
      rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_cutoff_type", "Cutoff Type"), cutoffTypeOpts, ui.config.cutoff_type or ui.config.volt_cutoff_type or 0, function(val)
        ui.config.cutoff_type = val
        ui.config.volt_cutoff_type = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("cutoff_voltage") then
      local cutoffVoltsOpts = getFieldOptions("cutoff_voltage")
      local cutoffVoltage = pageText(i18n, "esc_cutoff_voltage", "Cutoff Voltage")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, cutoffVoltage, cutoffVoltsOpts, ui.config.cutoff_voltage, function(val)
        ui.config.cutoff_voltage = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    if isFieldAllowed("gov_p_gain") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_p_gain", "Governor P Gain"), {
        min = 0, max = 9, step = 1,
        get = function() return ui.config.gov_p_gain end,
        set = function(val)
          ui.config.gov_p_gain = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("gov_i_gain") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_i_gain", "Governor I Gain"), {
        min = 0, max = 9, step = 1,
        get = function() return ui.config.gov_i_gain end,
        set = function(val)
          ui.config.gov_i_gain = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("startup_time") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_startup_time", "Startup Time"), {
        min = 4, max = 25, step = 1, suffix = "s",
        get = function() return ui.config.startup_time end,
        set = function(val)
          ui.config.startup_time = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("auto_restart") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_auto_restart_time", "Auto Restart Time"), {
        min = 0, max = 90, step = 1, suffix = "s",
        get = function() return ui.config.auto_restart end,
        set = function(val)
          ui.config.auto_restart = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("restart_time") then
      local restartOpts = {
        { value = 0, label = "1s" },
        { value = 1, label = "1.5s" },
        { value = 2, label = "2s" },
        { value = 3, label = "2.5s" },
        { value = 4, label = "3s" }
      }
      local restartTimeLabel = pageText(i18n, "esc_restart_time", "Restart Time")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, restartTimeLabel, restartOpts, ui.config.restart_time, function(val)
        ui.config.restart_time = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("timing") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_motor_timing", "Motor Timing"), {
        min = 0, max = 30, step = 1, suffix = "deg",
        get = function() return ui.config.timing end,
        set = function(val)
          ui.config.timing = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("startup_power") then
      local powerOpts = {
        { value = 0, label = "1" },
        { value = 1, label = "2" },
        { value = 2, label = "3" },
        { value = 3, label = "4" },
        { value = 4, label = "5" },
        { value = 5, label = "6" },
        { value = 6, label = "7" }
      }
      local startupPowerLabel = pageText(i18n, "esc_startup_power", "Startup Power")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, startupPowerLabel, powerOpts, ui.config.startup_power, function(val)
        ui.config.startup_power = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("active_freewheel") then
      local afOpts = {
        { value = 0, label = pageText(i18n, "hw5_opt_enabled", "Enabled") },
        { value = 1, label = pageText(i18n, "opt_disabled", "Disabled") }
      }
      local activeFreewheelLabel = pageText(i18n, "esc_active_freewheel", "Active Freewheel")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, activeFreewheelLabel, afOpts, ui.config.active_freewheel, function(val)
        ui.config.active_freewheel = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("response_time") then
      local respOpts = getFieldOptions("response_time", {
        { value = 0, label = "1" },
        { value = 1, label = "2" },
        { value = 2, label = "3" },
        { value = 3, label = "4" },
        { value = 4, label = "5" },
        { value = 5, label = "6" },
        { value = 6, label = "7" },
        { value = 7, label = "8" },
        { value = 8, label = "9" },
        { value = 9, label = "10" }
      })
      local responseTimeLabel = pageText(i18n, "esc_response_time", "Response Time")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, responseTimeLabel, respOpts, ui.config.response_time, function(val)
        ui.config.response_time = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("brake_type") then
      local brakeOpts = getFieldOptions("brake_type", {
        { value = 0, label = pageText(i18n, "opt_disabled", "Disabled") },
        { value = 1, label = pageText(i18n, "opt_normal", "Normal") },
        { value = 2, label = pageText(i18n, "hw5_opt_proportional", "Proportional") },
        { value = 3, label = pageText(i18n, "opt_reverse", "Reverse") }
      })
      local brakeTypeLabel = pageText(i18n, "esc_brake_type", "Brake Type")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, brakeTypeLabel, brakeOpts, ui.config.brake_type, function(val)
        ui.config.brake_type = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldAllowed("brake_force") then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_brake_force", "Brake Force"), {
        min = 0, max = 100, step = 1, suffix = "%",
        get = function() return ui.config.brake_force end,
        set = function(val)
          ui.config.brake_force = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end
  end

  M.foot(ctx, cursorY)
end

return M
