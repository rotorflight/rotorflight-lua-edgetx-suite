local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

-- The firmware enables a current limit only for bytes 1..100 (Src/main.c:730-731), and the API
-- module doubles the byte, so the highest working limit is 200 A. Byte 0 and every byte above 100
-- mean the ESC applies none, and reach this page as 0 or as 202 to 510.
local HIGHEST_LIMIT_AMPS = 200

-- The Goosky tile opens this page under a menu id of its own (app/pages/init.lua). The ESC reports
-- no brand, so the name comes from the tile and everything the ESC did report stays as it is.
local function shownName(menu)
  local goosky = menu and type(menu.getCurrentMenuId) == "function"
    and menu.getCurrentMenuId() == "setup_esc_motors_esc_tools_goosky_page"
  return goosky and "Goosky" or "AM32", goosky
end

local M, ui = Esc.new({
  id = "am32",
  name = shownName,
  api = "esc_parameters_am32",
  config = {
    -- Basic
    motor_direction = 0,
    motor_kv = 1400,
    motor_poles = 14,
    startup_power = 100,
    brake_on_stop = 0,
    brake_strength = 0,
    running_brake_level = 0,
    beep_volume = 10,

    -- Advanced
    bidirectional_mode = 0,
    sinusoidal_startup = 0,
    complementary_pwm = 0,
    variable_pwm_frequency = 0,
    stuck_rotor_protection = 0,
    timing_advance = 0,
    pwm_frequency = 24,
    stall_protection = 0,
    interval_telemetry = 0,
    rc_car_reversing = 0,
    use_hall_sensors = 0,
    sine_mode_range = 10,
    sine_mode_power = 7,
    auto_advance = 0,

    -- Limits
    servo_low_threshold = 1000,
    servo_high_threshold = 2000,
    servo_neutral = 1500,
    servo_dead_band = 50,
    low_voltage_cutoff = 0,
    low_voltage_threshold = 300,
    temperature_limit = 140,
    current_limit = 100,
    esc_protocol = 1
  },
  fourWay = true,
  -- Whole amps in the block (the API module doubles the byte the ESC sends).
  limit = { origin = "am32", amps = function(record)
    return record.current_limit <= HIGHEST_LIMIT_AMPS and record.current_limit or 0
  end }
})

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local _, goosky = shownName(ctx.menu)
  local record = ui.parsedCache
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced"),
    pageText(i18n, "section_limits", "Limits")
  }, {
    summary = goosky and string.format(pageText(i18n, "esc_goosky_summary", "Goosky AM32 / EEPROM %s / v%s"),
      tostring(record.eeprom_version), tostring(record.version_major) .. "." .. tostring(record.version_minor)) or nil,
    targetHelp = pageText(i18n, "help_am32_target",
      "Which ESC this page reads and writes. Changing it connects again and reads that ESC.")
  })
  local rowH
  local label
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- Basic Settings
    local dirOpts = {
      { value = 0, label = pageText(i18n, "opt_normal", "Normal") },
      { value = 1, label = pageText(i18n, "opt_reversed", "Reversed") }
    }
    local motorDirectionLabel = pageText(i18n, "esc_motor_direction", "Motor Direction")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorDirectionLabel, dirOpts, ui.config.motor_direction, function(val)
      ui.config.motor_direction = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_motor_direction",
        "The direction the motor turns. Reversed swaps it without rewiring."),
      helpTitle = motorDirectionLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_motor_kv", "Motor KV")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_motor_kv",
        "The motor's KV, 20 to 10220 in steps of 40. The ESC derives its low-speed throttle limit and RPM levels from it."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 20, max = 10220, step = 40, suffix = "KV",
      get = function() return ui.config.motor_kv end,
      set = function(val)
        ui.config.motor_kv = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_motor_poles", "Motor Poles")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_motor_poles",
        "The motor's pole count, 2 to 36. The ESC derives its RPM levels and start-up timing from it."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 2, max = 36, step = 1,
      get = function() return ui.config.motor_poles end,
      set = function(val)
        ui.config.motor_poles = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_startup_power", "Startup Power")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_startup_power",
        "The extra drive when the motor starts, 50 to 150 %, on top of the minimum duty."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 50, max = 150, step = 1, suffix = "%",
      get = function() return ui.config.startup_power end,
      set = function(val)
        ui.config.startup_power = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local brakeOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_brake", "Brake") },
      { value = 2, label = pageText(i18n, "am32_opt_active", "Active") }
    }
    local brakeOnStopLabel = pageText(i18n, "esc_brake_on_stop", "Brake on Stop")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, brakeOnStopLabel, brakeOpts, ui.config.brake_on_stop, function(val)
      ui.config.brake_on_stop = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_brake_on_stop",
        "What the ESC does at zero throttle: Off coasts, Brake drags by Brake Strength, Active brakes while armed."),
      helpTitle = brakeOnStopLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_brake_strength", "Brake Strength")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_brake_strength",
        "How hard the Brake setting of Brake on Stop drags the stopped motor, 0 to 10."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 0, max = 10, step = 1,
      get = function() return ui.config.brake_strength end,
      set = function(val)
        ui.config.brake_strength = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_running_brake_level", "Running Brake Level")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_running_brake_level",
        "Drag while the motor runs, set through the ESC's dead time, 0 to 10. 10 leaves the dead time as built."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 0, max = 10, step = 1,
      get = function() return ui.config.running_brake_level end,
      set = function(val)
        ui.config.running_brake_level = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_beep_volume", "Beep Volume")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_beep_volume",
        "Volume of the ESC's own beeps, 0 to 11."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 0, max = 11, step = 1,
      get = function() return ui.config.beep_volume end,
      set = function(val)
        ui.config.beep_volume = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    local offOnOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_on", "On") }
    }
    
    local bidirectionalMode = pageText(i18n, "esc_bidirectional_mode", "Bidirectional Mode")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, bidirectionalMode, offOnOpts, ui.config.bidirectional_mode, function(val)
      ui.config.bidirectional_mode = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_bidirectional_mode",
        "On, the throttle range runs through a centre point into reverse as well as forward."),
      helpTitle = bidirectionalMode,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local sinusoidalStartup = pageText(i18n, "esc_sinusoidal_startup", "Sinusoidal Startup")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, sinusoidalStartup, offOnOpts, ui.config.sinusoidal_startup, function(val)
      ui.config.sinusoidal_startup = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_sinusoidal_startup",
        "Starts the motor with a sine drive before normal commutation takes over. Needs Complementary PWM."),
      helpTitle = sinusoidalStartup,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local complementaryPwmLabel = pageText(i18n, "esc_complementary_pwm", "Complementary PWM")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, complementaryPwmLabel, offOnOpts, ui.config.complementary_pwm, function(val)
      ui.config.complementary_pwm = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_complementary_pwm",
        "Complementary switching of the output stage. Off, zero throttle switches the outputs off or brakes, and Sinusoidal Startup stops working."),
      helpTitle = complementaryPwmLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local varPwmOpts = {
      { value = 0, label = pageText(i18n, "am32_opt_fixed", "Fixed") },
      { value = 1, label = pageText(i18n, "am32_opt_variable", "Variable") },
      { value = 2, label = "RPM" }
    }
    label = pageText(i18n, "esc_variable_pwm_frequency", "Variable PWM Frequency")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, label, varPwmOpts, ui.config.variable_pwm_frequency, function(val)
      ui.config.variable_pwm_frequency = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_variable_pwm_frequency",
        "How the PWM frequency moves: Fixed stays at PWM Frequency, Variable maps motor speed onto a range, RPM derives it from the averaged speed."),
      helpTitle = label,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_stuck_rotor_protection", "Stuck Rotor Protection")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, label, offOnOpts, ui.config.stuck_rotor_protection, function(val)
      ui.config.stuck_rotor_protection = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_stuck_rotor_protection",
        "Turns the outputs off and zeroes the input when the ESC keeps losing the motor's back EMF, as a stuck rotor does."),
      helpTitle = label,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local timingOpts = {
      { value = 0, label = "0°" },
      { value = 1, label = "7.5°" },
      { value = 2, label = "15°" },
      { value = 3, label = "22.5°" }
    }
    local timingAdvanceLabel = pageText(i18n, "esc_timing_advance", "Timing Advance")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, timingAdvanceLabel, timingOpts, ui.config.timing_advance, function(val)
      ui.config.timing_advance = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_timing_advance",
        "Commutation timing advance. Ignored while Auto Advance is on."),
      helpTitle = timingAdvanceLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_pwm_frequency", "PWM Frequency")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_pwm_frequency",
        "Switching frequency of the outputs, 8 to 144 kHz. Used as set while Variable PWM Frequency is Fixed."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 8, max = 144, step = 1, suffix = "kHz",
      get = function() return ui.config.pwm_frequency end,
      set = function(val)
        ui.config.pwm_frequency = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local stallProtectionLabel = pageText(i18n, "esc_stall_protection", "Stall Protection")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, stallProtectionLabel, offOnOpts, ui.config.stall_protection, function(val)
      ui.config.stall_protection = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_stall_protection",
        "On, the ESC raises its drive at low speed to keep the motor from stalling, up to a fixed cap."),
      helpTitle = stallProtectionLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local intervalTelemetry = pageText(i18n, "esc_interval_telemetry", "Interval Telemetry")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, intervalTelemetry, offOnOpts, ui.config.interval_telemetry, function(val)
      ui.config.interval_telemetry = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_interval_telemetry",
        "On, the ESC sends serial telemetry at a fixed interval rather than on each request."),
      helpTitle = intervalTelemetry,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local rcCarReversingLabel = pageText(i18n, "esc_rc_car_reversing", "RC Car Reversing")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, rcCarReversingLabel, offOnOpts, ui.config.rc_car_reversing, function(val)
      ui.config.rc_car_reversing = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_rc_car_reversing",
        "Car-style proportional reverse. It overrides Bidirectional, Sinusoidal Startup, Variable PWM, Complementary PWM and Stuck Rotor Protection."),
      helpTitle = rcCarReversingLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local useHallSensorsLabel = pageText(i18n, "esc_use_hall_sensors", "Use Hall Sensors")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, useHallSensorsLabel, offOnOpts, ui.config.use_hall_sensors, function(val)
      ui.config.use_hall_sensors = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_use_hall_sensors",
        "Uses the motor's hall sensors. Only an ESC built with hall inputs honours it."),
      helpTitle = useHallSensorsLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_sine_mode_range", "Sine Mode Range")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_sine_mode_range",
        "The throttle point where the input mapping leaves the sine range, 5 to 25."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 5, max = 25, step = 1,
      get = function() return ui.config.sine_mode_range end,
      set = function(val)
        ui.config.sine_mode_range = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_sine_mode_power", "Sine Mode Power")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_sine_mode_power",
        "Scales the drive during sine start-up, 1 to 10."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 1, max = 10, step = 1,
      get = function() return ui.config.sine_mode_power end,
      set = function(val)
        ui.config.sine_mode_power = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local autoAdvanceLabel = pageText(i18n, "esc_auto_advance", "Auto Advance")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, autoAdvanceLabel, offOnOpts, ui.config.auto_advance, function(val)
      ui.config.auto_advance = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_auto_advance",
        "On, the ESC sets the advance from the duty cycle itself and ignores Timing Advance."),
      helpTitle = autoAdvanceLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 3 then
    -- Limits Settings
    label = pageText(i18n, "esc_servo_low_threshold", "Servo Low Threshold")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_servo_low_threshold",
        "Servo pulse read as the bottom of the throttle range, 750 to 1250 us. For a PWM input, not for DShot."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 750, max = 1250, step = 2, suffix = "us",
      get = function() return ui.config.servo_low_threshold end,
      set = function(val)
        ui.config.servo_low_threshold = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_servo_high_threshold", "Servo High Threshold")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_servo_high_threshold",
        "Servo pulse read as the top of the throttle range, 1750 to 2250 us. For a PWM input, not for DShot."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 1750, max = 2250, step = 2, suffix = "us",
      get = function() return ui.config.servo_high_threshold end,
      set = function(val)
        ui.config.servo_high_threshold = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_servo_neutral", "Servo Neutral")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_servo_neutral",
        "Centre pulse of a bidirectional PWM input, 1374 to 1630 us. Not for DShot."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 1374, max = 1630, step = 1, suffix = "us",
      get = function() return ui.config.servo_neutral end,
      set = function(val)
        ui.config.servo_neutral = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_servo_dead_band", "Servo Dead Band")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_servo_dead_band",
        "Width around the centre pulse that counts as neutral on a bidirectional input, 0 to 100."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 0, max = 100, step = 1,
      get = function() return ui.config.servo_dead_band end,
      set = function(val)
        ui.config.servo_dead_band = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local lvcOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "am32_opt_cell", "Cell") },
      { value = 2, label = pageText(i18n, "am32_opt_absolute", "Absolute") }
    }
    local lowVoltageCutoffLabel = pageText(i18n, "esc_low_voltage_cutoff", "Low Voltage Cutoff")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, lowVoltageCutoffLabel, lvcOpts, ui.config.low_voltage_cutoff, function(val)
      ui.config.low_voltage_cutoff = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_low_voltage_cutoff",
        "Stops the motor on a low battery until the next power cycle: Cell uses the threshold per cell, Absolute a fixed voltage."),
      helpTitle = lowVoltageCutoffLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_low_voltage_threshold", "Low Voltage Threshold")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_low_voltage_threshold",
        "Voltage per cell that trips the Cell cutoff, 250 to 350 cV, that is 2.50 to 3.50 V."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 250, max = 350, step = 1, suffix = "cV",
      get = function() return ui.config.low_voltage_threshold end,
      set = function(val)
        ui.config.low_voltage_threshold = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_temperature_limit", "Temperature Limit")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_temperature_limit",
        "ESC temperature around which it ramps its drive down, from 10 below to 10 above. 141 turns the limit off."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 70, max = 141, step = 1, suffix = "C",
      get = function() return ui.config.temperature_limit end,
      set = function(val)
        ui.config.temperature_limit = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    label = pageText(i18n, "esc_current_limit", "Current Limit")
    rowH = Controls.appendNumberField(children, x, cursorY, w, label, {
      helpText = pageText(i18n, "help_am32_current_limit",
        "Current the ESC holds its drive to, in amps. 0 and 202 turn it off, which clears a figure the radio took from AM32 for ESC load."),
      helpTitle = label,
      onHelp = M.showHelp,
      min = 0, max = 202, step = 2,
      get = function() return ui.config.current_limit end,
      set = function(val)
        ui.config.current_limit = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local protoOpts = {
      { value = 0, label = pageText(i18n, "opt_auto", "Auto") },
      { value = 1, label = "Dshot 300-600" },
      { value = 2, label = "Servo 1-2ms" },
      { value = 3, label = "Serial" },
      { value = 4, label = "BF Safe Arming" }
    }
    local protocolLabel = pageText(i18n, "esc_protocol", "ESC Protocol")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, protocolLabel, protoOpts, ui.config.esc_protocol, function(val)
      ui.config.esc_protocol = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_am32_protocol",
        "The input signal the ESC accepts. Auto detects it; the others fix it to one."),
      helpTitle = protocolLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH
  end

  M.foot(ctx, cursorY)
end

return M
