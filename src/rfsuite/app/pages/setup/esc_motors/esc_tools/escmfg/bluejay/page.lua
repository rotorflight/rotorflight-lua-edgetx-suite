local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui
M, ui = Esc.new({
  id = "bluejay",
  name = "Bluejay",
  api = "esc_parameters_bluejay",
  config = {
    -- Basic / General
    motor_direction = 0,
    rpm_power_slope = 0,
    startup_power_min = 1000,
    startup_power_max = 1300,
    pwm_frequency = 0,

    -- Advanced / Brake
    commutation_timing = 0,
    demag_compensation = 0,
    brake_on_stop = 0,
    braking_strength = 0,
    led_control = 0,

    -- Beacon
    beep_strength = 40,
    beacon_strength = 80,
    beacon_delay = 4,
    startup_beep = 0,

    -- Other
    temperature_protection = 0,
    low_rpm_power_protection = 0,
    power_rating = 0,
    force_edt_arm = 0,
    dithering = 0,
    threshold_96to48 = 0,
    threshold_48to24 = 0
  },
  fourWay = true,
  shown = function(ui, _, bytes)
    ui.layoutRevision, ui.supportsLedControl = bytes[5], M.part("init").supportsLedControl(bytes)
  end
})

function M.onHelp(ctx)
  local help = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/escmfg/bluejay/help.lua", "t")()
  return help({ i18n = ctx and ctx.i18n, section = ui.currentSection })
end

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "bluejay_section_general", "General"),
    pageText(i18n, "opt_brake", "Brake"),
    pageText(i18n, "bluejay_section_beacon", "Beacon"),
    pageText(i18n, "section_other", "Other")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- The option values are the bytes the ESC itself stores, which Bluejay numbers from 1
    -- for direction, timing, demag compensation, beacon delay and power rating
    -- (bird-sanctuary/bluejay, src/Settings/BluejaySettings.asm). The byte goes to the ESC as
    -- it is: a 0 is read by
    -- the firmware as bidirectional and reversed. A byte with no entry in a list is shown as
    -- unknown and cannot be chosen.
    -- General Settings
    local dirOpts = {
      { value = 1, label = pageText(i18n, "opt_normal", "Normal") },
      { value = 2, label = pageText(i18n, "opt_reversed", "Reversed") },
      { value = 3, label = pageText(i18n, "bluejay_opt_forward_reverse_3d", "Forward/Reverse (3D)") },
      { value = 4, label = pageText(i18n, "bluejay_opt_forward_reverse_3d_rev", "Forward/Reverse (3D) Rev") }
    }
    local motorDirectionLabel = pageText(i18n, "esc_motor_direction", "Motor Direction")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorDirectionLabel, dirOpts, ui.config.motor_direction, function(val)
      ui.config.motor_direction = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    -- Rampup Power slope configuration
    if ui.layoutRevision == nil or ui.layoutRevision <= 200 then
      local startPowerOpts = {
        { value = 1, label = "0.5% (0.031)" },
        { value = 7, label = "5% (0.25)" },
        { value = 8, label = "7% (0.38)" },
        { value = 9, label = "10% (0.50)" },
        { value = 10, label = "15% (0.75)" },
        { value = 11, label = "20% (1.00)" },
        { value = 12, label = "24% (1.25)" },
        { value = 13, label = "29% (1.50)" }
      }
      rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_rampup_start_power", "Rampup Start Power"), startPowerOpts, ui.config.rpm_power_slope, function(val)
        ui.config.rpm_power_slope = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    else
      local rampPowerOpts = {
        { value = 1, label = pageText(i18n, "bluejay_opt_1x_more_protection", "1x (More protection)") },
        { value = 2, label = "2x" },
        { value = 3, label = "3x" },
        { value = 4, label = "4x" },
        { value = 5, label = "5x" },
        { value = 6, label = "6x" },
        { value = 7, label = "7x" },
        { value = 8, label = "8x" },
        { value = 9, label = "9x" },
        { value = 10, label = "10x" },
        { value = 11, label = "11x" },
        { value = 12, label = "12x" },
        { value = 13, label = pageText(i18n, "bluejay_opt_13x_less_protection", "13x (Less protection)") },
        { value = 0, label = pageText(i18n, "opt_off", "Off") }
      }
      local rampupPowerLabel = pageText(i18n, "esc_rampup_power", "Rampup Power")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, rampupPowerLabel, rampPowerOpts, ui.config.rpm_power_slope, function(val)
        ui.config.rpm_power_slope = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_min_startup_power", "Min Startup Power"), {
      min = 1000, max = 1125, step = 5,
      get = function() return ui.config.startup_power_min end,
      set = function(val)
        ui.config.startup_power_min = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    if ui.layoutRevision == nil or ui.layoutRevision >= 201 then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_max_startup_power", "Max Startup Power"), {
        min = 1004, max = 1300, step = 4,
        get = function() return ui.config.startup_power_max end,
        set = function(val)
          ui.config.startup_power_max = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    local showPwmFrequency = (ui.layoutRevision == nil) or (ui.layoutRevision == 205) or (ui.layoutRevision >= 209)
    if showPwmFrequency then
      local pwmOpts = {}
      if ui.layoutRevision ~= nil and ui.layoutRevision >= 209 then
        pwmOpts = {
          { value = 24, label = "24kHz" },
          { value = 48, label = "48kHz" },
          { value = 96, label = "96kHz" },
          { value = 0, label = pageText(i18n, "bluejay_opt_dynamic", "Dynamic") }
        }
      else
        pwmOpts = {
          { value = 24, label = "24kHz" },
          { value = 48, label = "48kHz" },
          { value = 96, label = "96kHz" }
        }
      end
      local pwmFrequencyLabel = pageText(i18n, "esc_pwm_frequency", "PWM Frequency")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, pwmFrequencyLabel, pwmOpts, ui.config.pwm_frequency, function(val)
        ui.config.pwm_frequency = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

  elseif ui.currentSection == 2 then
    -- Brake Settings
    local timingOpts = {
      { value = 1, label = pageText(i18n, "bluejay_opt_0_deg_low", "0 deg (Low)") },
      { value = 2, label = pageText(i18n, "bluejay_opt_7_5_deg_medium_low", "7.5 deg (Medium Low)") },
      { value = 3, label = pageText(i18n, "bluejay_opt_15_deg_medium", "15 deg (Medium)") },
      { value = 4, label = pageText(i18n, "bluejay_opt_22_5_deg_medium_high", "22.5 deg (Medium High)") },
      { value = 5, label = pageText(i18n, "bluejay_opt_30_deg_high", "30 deg (High)") }
    }
    local motorTimingLabel = pageText(i18n, "esc_motor_timing", "Motor Timing")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorTimingLabel, timingOpts, ui.config.commutation_timing, function(val)
      ui.config.commutation_timing = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    local demagOpts = {
      { value = 1, label = pageText(i18n, "opt_off", "Off") },
      { value = 2, label = pageText(i18n, "opt_low", "Low") },
      { value = 3, label = pageText(i18n, "opt_high", "High") }
    }
    local demagCompensation = pageText(i18n, "esc_demag_compensation", "Demag Compensation")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, demagCompensation, demagOpts, ui.config.demag_compensation, function(val)
      ui.config.demag_compensation = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    local brakeOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_on", "On") }
    }
    local brakeOnStopLabel = pageText(i18n, "esc_brake_on_stop", "Brake on Stop")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, brakeOnStopLabel, brakeOpts, ui.config.brake_on_stop, function(val)
      ui.config.brake_on_stop = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    if ui.layoutRevision == 202 then
      local brakingModeOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = pageText(i18n, "bluejay_opt_not_during_startup", "Not during startup") },
        { value = 2, label = pageText(i18n, "opt_on", "On") }
      }
      local brakingMode = pageText(i18n, "esc_braking_mode", "Braking Mode")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, brakingMode, brakingModeOpts, ui.config.braking_strength, function(val)
        ui.config.braking_strength = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    elseif ui.layoutRevision ~= nil and ui.layoutRevision >= 204 then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_braking_strength", "Braking Strength"), {
        min = 0, max = 255, step = 1,
        get = function() return ui.config.braking_strength end,
        set = function(val)
          ui.config.braking_strength = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if ui.supportsLedControl then
      local ledOpts = {
        { value = 0x00, label = pageText(i18n, "opt_off", "Off") },
        { value = 0x03, label = pageText(i18n, "opt_blue", "Blue") },
        { value = 0x0C, label = pageText(i18n, "opt_green", "Green") },
        { value = 0x30, label = pageText(i18n, "opt_red", "Red") },
        { value = 0x0F, label = pageText(i18n, "opt_cyan", "Cyan") },
        { value = 0x33, label = pageText(i18n, "bluejay_opt_magenta", "Magenta") },
        { value = 0x3C, label = pageText(i18n, "opt_yellow", "Yellow") },
        { value = 0x3F, label = pageText(i18n, "opt_white", "White") }
      }
      local ledControlLabel = pageText(i18n, "esc_led_control", "LED Control")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, ledControlLabel, ledOpts, ui.config.led_control, function(val)
        ui.config.led_control = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

  elseif ui.currentSection == 3 then
    -- Beacon Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_beep_strength", "Beep Strength"), {
      min = 1, max = 255, step = 1,
      get = function() return ui.config.beep_strength end,
      set = function(val)
        ui.config.beep_strength = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_beacon_strength", "Beacon Strength"), {
      min = 1, max = 255, step = 1,
      get = function() return ui.config.beacon_strength end,
      set = function(val)
        ui.config.beacon_strength = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local beaconDelayOpts = {
      { value = 1, label = pageText(i18n, "opt_1_minute", "1 minute") },
      { value = 2, label = pageText(i18n, "opt_2_minutes", "2 minutes") },
      { value = 3, label = pageText(i18n, "opt_5_minutes", "5 minutes") },
      { value = 4, label = pageText(i18n, "opt_10_minutes", "10 minutes") },
      { value = 5, label = pageText(i18n, "opt_infinite", "Infinite") }
    }
    local beaconDelayLabel = pageText(i18n, "esc_beacon_delay", "Beacon Delay")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, beaconDelayLabel, beaconDelayOpts, ui.config.beacon_delay, function(val)
      ui.config.beacon_delay = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    local showStartupBeep = (ui.layoutRevision == nil) or (ui.layoutRevision <= 202) or (ui.layoutRevision == 205)
    if showStartupBeep then
      if ui.layoutRevision == 205 then
        local startupBeepOpts = {
          { value = 0, label = pageText(i18n, "opt_off", "Off") },
          { value = 1, label = pageText(i18n, "opt_normal", "Normal") },
          { value = 2, label = pageText(i18n, "opt_custom", "Custom") }
        }
        local startupBeepLabel = pageText(i18n, "esc_startup_beep", "Startup Beep")
        rowH = Controls.appendComboSelect(children, x, cursorY, w, startupBeepLabel, startupBeepOpts, ui.config.startup_beep, function(val)
          ui.config.startup_beep = val
          markDirty()
        end)
        cursorY = cursorY + rowH
      else
        local startupBeepOpts = {
          { value = 0, label = pageText(i18n, "opt_off", "Off") },
          { value = 1, label = pageText(i18n, "opt_on", "On") }
        }
        local startupBeep = pageText(i18n, "esc_startup_beep", "Startup Beep")
        rowH = Controls.appendComboSelect(children, x, cursorY, w, startupBeep, startupBeepOpts, ui.config.startup_beep, function(val)
          ui.config.startup_beep = val
          markDirty()
        end)
        cursorY = cursorY + rowH
      end
    end

  elseif ui.currentSection == 4 then
    -- Other Settings
    local tempOpts = {
      { value = 0, label = pageText(i18n, "opt_disabled", "Disabled") },
      { value = 1, label = "80C" },
      { value = 2, label = "90C" },
      { value = 3, label = "100C" },
      { value = 4, label = "110C" },
      { value = 5, label = "120C" },
      { value = 6, label = "130C" },
      { value = 7, label = "140C" }
    }
    rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_temperature_protection", "Temperature Protection"), tempOpts, ui.config.temperature_protection, function(val)
      ui.config.temperature_protection = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    if ui.layoutRevision == nil or ui.layoutRevision <= 200 then
      local lowRpmOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = pageText(i18n, "opt_on", "On") }
      }
      rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_low_rpm_power_protection", "Low RPM Power Protection"), lowRpmOpts, ui.config.low_rpm_power_protection, function(val)
        ui.config.low_rpm_power_protection = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if ui.layoutRevision ~= nil and ui.layoutRevision >= 206 then
      local powerOpts = {
        { value = 1, label = "1S" },
        { value = 2, label = "2S+" }
      }
      local powerRatingLabel = pageText(i18n, "esc_power_rating", "Power Rating")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, powerRatingLabel, powerOpts, ui.config.power_rating, function(val)
        ui.config.power_rating = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if ui.layoutRevision ~= nil and ui.layoutRevision >= 207 then
      local edtOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = pageText(i18n, "opt_on", "On") }
      }
      local forceEdtArmLabel = pageText(i18n, "esc_force_edt_arm", "Force EDT Arm")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, forceEdtArmLabel, edtOpts, ui.config.force_edt_arm, function(val)
        ui.config.force_edt_arm = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if ui.layoutRevision == nil or ui.layoutRevision <= 207 then
      local ditherOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = pageText(i18n, "opt_on", "On") }
      }
      local ditheringLabel = pageText(i18n, "esc_dithering", "Dithering")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, ditheringLabel, ditherOpts, ui.config.dithering, function(val)
        ui.config.dithering = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if ui.layoutRevision ~= nil and ui.layoutRevision >= 209 then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_threshold_96to48", "Threshold 96to48"), {
        min = 0, max = 100, step = 1, suffix = "%",
        get = function() return ui.config.threshold_96to48 end,
        set = function(val)
          ui.config.threshold_96to48 = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH

      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_threshold_48to24", "Threshold 48to24"), {
        min = 0, max = 100, step = 1, suffix = "%",
        get = function() return ui.config.threshold_48to24 end,
        set = function(val)
          ui.config.threshold_48to24 = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end
  end

  M.foot(ctx, cursorY)
end

return M
