local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui = Esc.new({
  id = "flrtr",
  name = "Flyrotor",
  api = "esc_parameters_flyrotor",
  config = {
    -- Basic (Section 1)
    cell_count = 6,
    low_voltage_protection = 30,
    temperature_protection = 125,
    bec_voltage = 1,
    electrical_angle = 0,
    motor_direction = 0,
    starting_torque = 3,
    response_speed = 5,
    buzzer_volume = 2,
    current_gain = 20,
    fan_control = 0,

    -- Advanced (Section 2)
    auto_restart_time = 30,
    restart_acc = 5,

    -- Governor (Section 3)
    esc_mode = 0,
    soft_start = 15,
    gov_p = 45,
    gov_i = 35
  },
  readsBack = true
})

function M.onHelp(ctx)
  local help = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/escmfg/flrtr/help.lua", "t")()
  return help({ i18n = ctx and ctx.i18n })
end

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced"),
    pageText(i18n, "section_governor", "Governor")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- Basic Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_cell_count", "Cell Count"), {
      helpText = pageText(i18n, "help_esc_flrtr_cell_count", "Number of cells in the flight pack."),
      helpTitle = pageText(i18n, "esc_cell_count", "Cell Count"),
      onHelp = M.showHelp,
      min = 4, max = 14, step = 1,
      get = function() return ui.config.cell_count end,
      set = function(val)
        ui.config.cell_count = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_low_voltage_protection", "Low Voltage Protection"), {
      helpText = pageText(i18n, "help_esc_flrtr_low_voltage_protection", "Per-cell voltage at which low-voltage protection acts."),
      helpTitle = pageText(i18n, "esc_low_voltage_protection", "Low Voltage Protection"),
      onHelp = M.showHelp,
      min = 28, max = 38, step = 1,
      display = function(val) return string.format("%.1fV", val / 10) end,
      get = function() return ui.config.low_voltage_protection end,
      set = function(val)
        ui.config.low_voltage_protection = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_temperature_protection", "Temperature Protection"), {
      helpText = pageText(i18n, "help_esc_flrtr_temperature_protection", "ESC temperature at which temperature protection acts."),
      helpTitle = pageText(i18n, "esc_temperature_protection", "Temperature Protection"),
      onHelp = M.showHelp,
      min = 50, max = 135, step = 5, suffix = "C",
      get = function() return ui.config.temperature_protection end,
      set = function(val)
        ui.config.temperature_protection = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local becOpts = {
      { value = 0, label = pageText(i18n, "opt_disabled", "Disabled") },
      { value = 1, label = "7.5V" },
      { value = 2, label = "8.0V" },
      { value = 3, label = "8.5V" },
      { value = 4, label = "12.0V" }
    }
    local becVoltageLabel = pageText(i18n, "esc_bec_voltage", "BEC Voltage")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, becVoltageLabel, becOpts, ui.config.bec_voltage, function(val)
      ui.config.bec_voltage = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_flrtr_bec_voltage", "Sets the ESC's BEC output voltage, or switches it off."),
      helpTitle = becVoltageLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local angleOpts = {
      { value = 0, label = pageText(i18n, "opt_auto", "Auto") },
      { value = 1, label = "1 deg" },
      { value = 2, label = "2 deg" },
      { value = 3, label = "3 deg" },
      { value = 4, label = "4 deg" },
      { value = 5, label = "5 deg" },
      { value = 6, label = "6 deg" },
      { value = 7, label = "7 deg" },
      { value = 8, label = "8 deg" },
      { value = 9, label = "9 deg" },
      { value = 10, label = "10 deg" }
    }
    local electricalAngleLabel = pageText(i18n, "esc_electrical_angle", "Electrical Angle")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, electricalAngleLabel, angleOpts, ui.config.electrical_angle, function(val)
      ui.config.electrical_angle = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_flrtr_electrical_angle", "Auto is recommended; a fixed angle can run more smoothly. Raise it if the motor runs hot."),
      helpTitle = electricalAngleLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local dirOpts = {
      { value = 0, label = "CW" },
      { value = 1, label = "CCW" }
    }
    local motorDirectionLabel = pageText(i18n, "esc_motor_direction", "Motor Direction")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorDirectionLabel, dirOpts, ui.config.motor_direction, function(val)
      ui.config.motor_direction = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_flrtr_motor_direction", "Sets which way the motor turns."),
      helpTitle = motorDirectionLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_starting_torque", "Starting Torque"), {
      helpText = pageText(i18n, "help_esc_flrtr_starting_torque", "Lower this if the tail kicks as the motor spools up."),
      helpTitle = pageText(i18n, "esc_starting_torque", "Starting Torque"),
      onHelp = M.showHelp,
      min = 1, max = 15, step = 1,
      get = function() return ui.config.starting_torque end,
      set = function(val)
        ui.config.starting_torque = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_response_speed", "Response Speed"), {
      helpText = pageText(i18n, "help_esc_flrtr_response_speed", "Sets how directly the ESC follows the throttle."),
      helpTitle = pageText(i18n, "esc_response_speed", "Response Speed"),
      onHelp = M.showHelp,
      min = 1, max = 15, step = 1,
      get = function() return ui.config.response_speed end,
      set = function(val)
        ui.config.response_speed = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_buzzer_volume", "Buzzer Volume"), {
      helpText = pageText(i18n, "help_esc_flrtr_buzzer_volume", "Sets how loudly the ESC beeps."),
      helpTitle = pageText(i18n, "esc_buzzer_volume", "Buzzer Volume"),
      onHelp = M.showHelp,
      min = 1, max = 5, step = 1,
      get = function() return ui.config.buzzer_volume end,
      set = function(val)
        ui.config.buzzer_volume = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_current_gain", "Current Gain"), {
      helpText = pageText(i18n, "help_esc_flrtr_current_gain", "Corrects the ESC's current reading."),
      helpTitle = pageText(i18n, "esc_current_gain", "Current Gain"),
      onHelp = M.showHelp,
      min = 0, max = 40, step = 1,
      display = function(val) return tostring(val - 20) end,
      get = function() return ui.config.current_gain end,
      set = function(val)
        ui.config.current_gain = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local fanOpts = {
      { value = 0, label = pageText(i18n, "flrtr_opt_automatic", "Automatic") },
      { value = 1, label = pageText(i18n, "opt_always_on", "Always On") },
      { value = 2, label = pageText(i18n, "flrtr_opt_always_off", "Always Off") }
    }
    local fanControlLabel = pageText(i18n, "esc_fan_control", "Fan Control")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, fanControlLabel, fanOpts, ui.config.fan_control, function(val)
      ui.config.fan_control = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_flrtr_fan_control", "Runs the cooling fan by temperature, or keeps it always on or off."),
      helpTitle = fanControlLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_auto_restart_time", "Auto Restart Time"), {
      helpText = pageText(i18n, "help_esc_flrtr_auto_restart_time", "Time after a throttle cut during which the ESC can restart the motor quickly (bailout)."),
      helpTitle = pageText(i18n, "esc_auto_restart_time", "Auto Restart Time"),
      onHelp = M.showHelp,
      min = 0, max = 100, step = 1, suffix = "s",
      get = function() return ui.config.auto_restart_time end,
      set = function(val)
        ui.config.auto_restart_time = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_restart_acc", "Restart Acc"), {
      helpText = pageText(i18n, "help_esc_flrtr_restart_acc", "Sets how fast the motor spools back up during a bailout restart."),
      helpTitle = pageText(i18n, "esc_restart_acc", "Restart Acc"),
      onHelp = M.showHelp,
      min = 1, max = 10, step = 1,
      get = function() return ui.config.restart_acc end,
      set = function(val)
        ui.config.restart_acc = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 3 then
    -- Governor Settings
    local modeOpts = {
      { value = 0, label = "ESC Gov" },
      { value = 1, label = pageText(i18n, "flrtr_opt_linear_throttle", "Linear Throttle") },
      { value = 2, label = "RF Gov" }
    }
    local modeLabel = pageText(i18n, "esc_mode", "ESC Mode")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, modeLabel, modeOpts, ui.config.esc_mode, function(val)
      ui.config.esc_mode = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_flrtr_mode", "Selects ESC Gov for the ESC's governor, RF Gov for Rotorflight's governor, or Linear Throttle."),
      helpTitle = modeLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_soft_start", "Soft Start"), {
      helpText = pageText(i18n, "help_esc_flrtr_soft_start", "Time the ESC takes to spool the motor up."),
      helpTitle = pageText(i18n, "esc_soft_start", "Soft Start"),
      onHelp = M.showHelp,
      min = 5, max = 55, step = 1, suffix = "s",
      get = function() return ui.config.soft_start end,
      set = function(val)
        ui.config.soft_start = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_p", "Governor P"), {
      helpText = pageText(i18n, "help_esc_flrtr_governor_p", "Sets the ESC governor's P gain; it acts only in ESC Gov mode."),
      helpTitle = pageText(i18n, "esc_governor_p", "Governor P"),
      onHelp = M.showHelp,
      min = 0, max = 100, step = 1,
      get = function() return ui.config.gov_p end,
      set = function(val)
        ui.config.gov_p = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_i", "Governor I"), {
      helpText = pageText(i18n, "help_esc_flrtr_governor_i", "Sets the ESC governor's I gain; it acts only in ESC Gov mode."),
      helpTitle = pageText(i18n, "esc_governor_i", "Governor I"),
      onHelp = M.showHelp,
      min = 0, max = 100, step = 1,
      get = function() return ui.config.gov_i end,
      set = function(val)
        ui.config.gov_i = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH
  end

  M.foot(ctx, cursorY)
end

return M
