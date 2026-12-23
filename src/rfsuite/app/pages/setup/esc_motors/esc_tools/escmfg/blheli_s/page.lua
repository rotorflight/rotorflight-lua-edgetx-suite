local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui = Esc.new({
  id = "blheli_s",
  name = "BLHeli_S",
  api = "esc_parameters_blheli_s",
  config = {
    -- Basic
    motor_direction = 0,
    startup_power = 0,
    commutation_timing = 0,
    demag_compensation = 0,
    brake_on_stop = 0,

    -- Advanced
    temperature_protection = 0,
    beep_strength = 40,
    beacon_strength = 80,
    beacon_delay = 4,

    -- Input
    ppm_min_throttle = 1100,
    ppm_max_throttle = 1900,
    ppm_center_throttle = 1500
  },
  fourWay = true
})

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced"),
    pageText(i18n, "blheli_s_section_input", "Input")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- The option values are the bytes the ESC itself stores, which BLHeli_S numbers from 1
    -- for these rows (bitdump/BLHeli, BLHeli_S.asm, "Programming defaults"). The byte goes to
    -- the ESC as it is, so a value numbered from 0 here would reach it one entry off. A byte
    -- with no entry in a list (a 0 written by an earlier version of this page, say) is shown
    -- as unknown and cannot be chosen.
    -- Basic Settings
    local dirOpts = {
      { value = 1, label = pageText(i18n, "opt_normal", "Normal") },
      { value = 2, label = pageText(i18n, "opt_reversed", "Reversed") },
      { value = 3, label = pageText(i18n, "blheli_s_opt_bidirectional_3d", "Bidirectional 3D") },
      { value = 4, label = pageText(i18n, "blheli_s_opt_bidirectional_3d_rev", "Bidirectional 3D Rev") }
    }
    local motorDirectionLabel = pageText(i18n, "esc_motor_direction", "Motor Direction")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorDirectionLabel, dirOpts, ui.config.motor_direction, function(val)
      ui.config.motor_direction = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    local startupPowerOpts = {
      { value = 1, label = "0.031" },
      { value = 2, label = "0.047" },
      { value = 3, label = "0.063" },
      { value = 4, label = "0.094" },
      { value = 5, label = "0.125" },
      { value = 6, label = "0.188" },
      { value = 7, label = "0.25" },
      { value = 8, label = "0.38" },
      { value = 9, label = "0.50" },
      { value = 10, label = "0.75" },
      { value = 11, label = "1.00" },
      { value = 12, label = "1.25" },
      { value = 13, label = "1.50" }
    }
    local startupPowerLabel = pageText(i18n, "esc_startup_power", "Startup Power")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, startupPowerLabel, startupPowerOpts, ui.config.startup_power, function(val)
      ui.config.startup_power = val
      markDirty()
    end)
    cursorY = cursorY + rowH

    local timingOpts = {
      { value = 1, label = pageText(i18n, "opt_low", "Low") },
      { value = 2, label = pageText(i18n, "blheli_s_opt_medium_low", "Medium Low") },
      { value = 3, label = pageText(i18n, "opt_medium", "Medium") },
      { value = 4, label = pageText(i18n, "blheli_s_opt_medium_high", "Medium High") },
      { value = 5, label = pageText(i18n, "opt_high", "High") }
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

  elseif ui.currentSection == 2 then
    -- Advanced Settings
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

  elseif ui.currentSection == 3 then
    -- Input Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_ppm_min_throttle", "PPM Min Throttle"), {
      min = 1000, max = 1500, step = 4, suffix = "us",
      get = function() return ui.config.ppm_min_throttle end,
      set = function(val)
        ui.config.ppm_min_throttle = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_ppm_max_throttle", "PPM Max Throttle"), {
      min = 1504, max = 2020, step = 4, suffix = "us",
      get = function() return ui.config.ppm_max_throttle end,
      set = function(val)
        ui.config.ppm_max_throttle = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_ppm_center_throttle", "PPM Center Throttle"), {
      min = 1000, max = 2020, step = 4, suffix = "us",
      get = function() return ui.config.ppm_center_throttle end,
      set = function(val)
        ui.config.ppm_center_throttle = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH
  end

  M.foot(ctx, cursorY)
end

return M
