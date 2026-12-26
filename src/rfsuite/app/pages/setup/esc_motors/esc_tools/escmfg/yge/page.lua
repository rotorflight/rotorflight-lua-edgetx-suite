local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui = Esc.new({
  id = "yge",
  name = "YGE",
  api = "esc_parameters_yge",
  config = {
    -- Basic (Section 1)
    governor = 0,
    lv_bec_voltage = 55,
    auto_restart_time = 0,
    cell_cutoff = 0,
    current_limit = 10000,
    -- Flag bits (mapped to/from U8 flags field)
    flags_direction = 0,
    flags_f3cauto = 0,
    flags_keepmah = 0,
    flags_bec12v = 0,

    -- Advanced (Section 2)
    acceleration = 0,
    min_start_power = 0,
    max_start_power = 0,
    throttle_response = 0,
    timing = 0,
    active_freewheel = 0,

    -- Other (Section 3)
    gov_p = 5,
    gov_i = 5,
    motor_poll_pairs = 1,
    main_teeth = 1,
    pinion_teeth = 1,
    stick_zero_us = 1000,
    stick_range_us = 1000
  },
  readsBack = true,
  unpack = function(config, record)
    local flags = record.flags or 0
    config.flags_direction = flags & 1
    config.flags_f3cauto = (flags >> 1) & 1
    config.flags_keepmah = (flags >> 2) & 1
    config.flags_bec12v = (flags >> 3) & 1
  end,
  -- Only bits 0 to 2 belong to the controls of this page. The others go back as they were read, bit 3 too: whether it
  -- says what the ESC can do or switches its 12 V supply is not documented.
  write = function(data, record)
    data.flags = (record.flags or 0) & ~0x07
      | (data.flags_direction == 1 and 1 or 0) | (data.flags_f3cauto == 1 and 2 or 0) | (data.flags_keepmah == 1 and 4 or 0)
  end,
  -- Hundredths of an amp in the block, whole amps in the model's file. A block that ends before the field says nothing of a
  -- limit, and only a whole one says that there is none.
  limit = { origin = "yge", amps = function(record)
    if not (record._present and record._present.current_limit) then return nil end
    if record.current_limit <= 0 and not record._complete then return nil end
    return record.current_limit / 100
  end }
})

function M.onHelp(ctx)
  local help = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/escmfg/yge/help.lua", "t")()
  return help({ i18n = ctx and ctx.i18n })
end

-- By the table of models beside this page.
local function supports12vBec()
  local model = M.part("init").escModels[ui.parsedCache.esc_type]
  return model ~= nil and model.bec12v == true
end

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced"),
    pageText(i18n, "section_other", "Other")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- Basic Settings
    local modeOpts = {
      { value = 0, label = pageText(i18n, "yge_opt_mode_free", "Mode Free") },
      { value = 1, label = pageText(i18n, "yge_opt_mode_ext", "Mode Ext") },
      { value = 2, label = pageText(i18n, "yge_opt_mode_heli", "Mode Heli") },
      { value = 3, label = pageText(i18n, "yge_opt_mode_store", "Mode Store") },
      { value = 4, label = pageText(i18n, "yge_opt_mode_glider", "Mode Glider") },
      { value = 5, label = pageText(i18n, "yge_opt_mode_air", "Mode Air") },
      { value = 6, label = pageText(i18n, "yge_opt_mode_f3a", "Mode F3A") }
    }
    local governorModeLabel = pageText(i18n, "esc_governor_mode", "Governor Mode")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, governorModeLabel, modeOpts, ui.config.governor, function(val)
      ui.config.governor = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_governor_mode", "Selects the ESC's operating mode: Mode Free, Mode Ext, Mode Heli, Mode Store, Mode Glider, Mode Air or Mode F3A."),
      helpTitle = governorModeLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local rotOpts = {
      { value = 0, label = pageText(i18n, "opt_normal", "Normal") },
      { value = 1, label = pageText(i18n, "opt_reverse", "Reverse") }
    }
    local directionLabel = pageText(i18n, "esc_direction", "Direction")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, directionLabel, rotOpts, ui.config.flags_direction, function(val)
      ui.config.flags_direction = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_direction", "Sets which way the motor turns: Normal or Reverse."),
      helpTitle = directionLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local maxVal = 84
    if supports12vBec() then
      maxVal = 120
    end

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_bec_voltage", "BEC Voltage"), {
      helpText = pageText(i18n, "help_esc_yge_bec_voltage", "Sets the BEC output voltage. The range depends on the ESC model."),
      helpTitle = pageText(i18n, "esc_bec_voltage", "BEC Voltage"),
      onHelp = M.showHelp,
      min = 55, max = maxVal, step = 1,
      display = function(val) return string.format("%.1fV", val / 10) end,
      get = function() return ui.config.lv_bec_voltage end,
      set = function(val)
        ui.config.lv_bec_voltage = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local autoRestartOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "yge_opt_slowdown", "Slowdown") },
      { value = 2, label = pageText(i18n, "yge_opt_cutoff", "Cutoff") }
    }
    rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_auto_restart_type", "Auto Restart Type"), autoRestartOpts, ui.config.auto_restart_time, function(val)
      ui.config.auto_restart_time = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_auto_restart_type", "Selects what the ESC does after a cutoff: Off, Slowdown or Cutoff."),
      helpTitle = pageText(i18n, "esc_auto_restart_type", "Auto Restart Type"),
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local cutoffOpts = {
      { value = 0, label = "2.9 V" },
      { value = 1, label = "3.0 V" },
      { value = 2, label = "3.1 V" },
      { value = 3, label = "3.2 V" },
      { value = 4, label = "3.3 V" },
      { value = 5, label = "3.4 V" }
    }
    local cellCutoffLabel = pageText(i18n, "esc_cell_cutoff", "Cell Cutoff")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, cellCutoffLabel, cutoffOpts, ui.config.cell_cutoff, function(val)
      ui.config.cell_cutoff = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_cell_cutoff", "Per-cell voltage at which the ESC cuts off."),
      helpTitle = cellCutoffLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_current_limit", "Current Limit"), {
      helpText = pageText(i18n, "help_esc_yge_current_limit", "Maximum current the ESC is set to allow, in amps."),
      helpTitle = pageText(i18n, "esc_current_limit", "Current Limit"),
      onHelp = M.showHelp,
      -- The ESC keeps the limit in hundredths of an amp and the control steps from min, so min
      -- sits on the whole-amp grid: from 1, every step would land on x.01 A.
      min = 100, max = 65500, step = 100,
      display = function(val) return string.format("%.2fA", val / 100) end,
      get = function() return ui.config.current_limit end,
      set = function(val)
        ui.config.current_limit = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local f3cOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_on", "On") }
    }
    local f3cAutoLabel = pageText(i18n, "esc_f3c_auto", "F3C Auto")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, f3cAutoLabel, f3cOpts, ui.config.flags_f3cauto, function(val)
      ui.config.flags_f3cauto = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_f3c_auto", "Enables or disables the ESC's F3C autorotation setting."),
      helpTitle = f3cAutoLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    -- Bit 2 of the flags byte, which unpackFlags and packFlags have always carried; it simply
    -- had no row. Without one the bit is read off the ESC and written straight back, so the
    -- setting could be seen in the ESC's own tool and not here.
    local keepMahOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_on", "On") }
    }
    local keepMahLabel = pageText(i18n, "esc_keep_mah", "Keep mAh")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, keepMahLabel, keepMahOpts, ui.config.flags_keepmah, function(val)
      ui.config.flags_keepmah = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_keep_mah", "Keeps the ESC's consumed-capacity count across a power cycle when enabled."),
      helpTitle = keepMahLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_min_start_power", "Min Start Power"), {
      helpText = pageText(i18n, "help_esc_yge_min_start_power", "Lower bound of the ESC's startup power, from 0% to 26%."),
      helpTitle = pageText(i18n, "esc_min_start_power", "Min Start Power"),
      onHelp = M.showHelp,
      min = 0, max = 26, step = 1, suffix = "%",
      get = function() return ui.config.min_start_power end,
      set = function(val)
        ui.config.min_start_power = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_max_start_power", "Max Start Power"), {
      helpText = pageText(i18n, "help_esc_yge_max_start_power", "Upper bound of the ESC's startup power, from 0% to 31%."),
      helpTitle = pageText(i18n, "esc_max_start_power", "Max Start Power"),
      onHelp = M.showHelp,
      min = 0, max = 31, step = 1, suffix = "%",
      get = function() return ui.config.max_start_power end,
      set = function(val)
        ui.config.max_start_power = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    -- `acceleration` in the field spec, and the same word of the parameter block that the
    -- older Lua suite draws as `Startup Response` -- it sits between max start power and
    -- throttle response there too. The ESC takes two values.
    local startupOpts = {
      { value = 0, label = pageText(i18n, "opt_normal", "Normal") },
      { value = 1, label = pageText(i18n, "yge_opt_smooth", "Smooth") }
    }
    local startupResponseLabel = pageText(i18n, "esc_startup_response", "Startup Response")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, startupResponseLabel, startupOpts, ui.config.acceleration, function(val)
      ui.config.acceleration = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_startup_response", "Sets how hard the ESC starts the motor: Normal or Smooth."),
      helpTitle = startupResponseLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local respOpts = {
      { value = 0, label = pageText(i18n, "opt_slow", "Slow") },
      { value = 1, label = pageText(i18n, "opt_medium", "Medium") },
      { value = 2, label = pageText(i18n, "opt_fast", "Fast") },
      { value = 3, label = pageText(i18n, "opt_custom", "Custom") }
    }
    local throttleResponseLabel = pageText(i18n, "esc_throttle_response", "Throttle Response")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, throttleResponseLabel, respOpts, ui.config.throttle_response, function(val)
      ui.config.throttle_response = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_throttle_response", "Selects Slow, Medium or Fast response, or Custom for the curve set in the ESC's PC tool."),
      helpTitle = throttleResponseLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local timingOpts = {
      { value = 0, label = pageText(i18n, "yge_opt_auto_normal", "Auto Normal") },
      { value = 1, label = pageText(i18n, "yge_opt_auto_efficient", "Auto Efficient") },
      { value = 2, label = pageText(i18n, "yge_opt_auto_power", "Auto Power") },
      { value = 3, label = pageText(i18n, "yge_opt_auto_extreme", "Auto Extreme") },
      { value = 4, label = "0 deg" },
      { value = 5, label = "6 deg" },
      { value = 6, label = "12 deg" },
      { value = 7, label = "18 deg" },
      { value = 8, label = "24 deg" },
      { value = 9, label = "30 deg" }
    }
    local motorTimingLabel = pageText(i18n, "esc_motor_timing", "Motor Timing")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorTimingLabel, timingOpts, ui.config.timing, function(val)
      ui.config.timing = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_motor_timing", "Sets commutation timing: one of four automatic modes or a fixed advance angle from 0 to 30 degrees."),
      helpTitle = motorTimingLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local fwOpts = {
      { value = 0, label = pageText(i18n, "opt_off", "Off") },
      { value = 1, label = pageText(i18n, "opt_auto", "Auto") },
      { value = 2, label = pageText(i18n, "yge_opt_unused", "Unused") },
      { value = 3, label = pageText(i18n, "opt_always_on", "Always On") }
    }
    local activeFreewheelLabel = pageText(i18n, "esc_active_freewheel", "Active Freewheel")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, activeFreewheelLabel, fwOpts, ui.config.active_freewheel, function(val)
      ui.config.active_freewheel = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_esc_yge_active_freewheel", "Selects Off, Auto, Unused or Always On for the ESC's active freewheel."),
      helpTitle = activeFreewheelLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 3 then
    -- Other Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_p_gain", "Governor P Gain"), {
      helpText = pageText(i18n, "help_esc_yge_governor_p_gain", "Sets the P gain of the ESC's governor, from 1 to 10."),
      helpTitle = pageText(i18n, "esc_governor_p_gain", "Governor P Gain"),
      onHelp = M.showHelp,
      min = 1, max = 10, step = 1,
      get = function() return ui.config.gov_p end,
      set = function(val)
        ui.config.gov_p = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_i_gain", "Governor I Gain"), {
      helpText = pageText(i18n, "help_esc_yge_governor_i_gain", "Sets the I gain of the ESC's governor, from 1 to 10."),
      helpTitle = pageText(i18n, "esc_governor_i_gain", "Governor I Gain"),
      onHelp = M.showHelp,
      min = 1, max = 10, step = 1,
      get = function() return ui.config.gov_i end,
      set = function(val)
        ui.config.gov_i = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_motor_pole_pairs", "Motor Pole Pairs"), {
      helpText = pageText(i18n, "help_esc_yge_motor_pole_pairs", "Number of pole pairs in the motor."),
      helpTitle = pageText(i18n, "esc_motor_pole_pairs", "Motor Pole Pairs"),
      onHelp = M.showHelp,
      min = 1, max = 100, step = 1,
      get = function() return ui.config.motor_poll_pairs end,
      set = function(val)
        ui.config.motor_poll_pairs = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_main_gear_teeth", "Main Gear Teeth"), {
      helpText = pageText(i18n, "help_esc_yge_main_gear_teeth", "Number of teeth on the main gear, from 1 to 1800."),
      helpTitle = pageText(i18n, "esc_main_gear_teeth", "Main Gear Teeth"),
      onHelp = M.showHelp,
      min = 1, max = 1800, step = 1,
      get = function() return ui.config.main_teeth end,
      set = function(val)
        ui.config.main_teeth = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_pinion_teeth", "Pinion Teeth"), {
      helpText = pageText(i18n, "help_esc_yge_pinion_teeth", "Number of teeth on the motor pinion, from 1 to 255."),
      helpTitle = pageText(i18n, "esc_pinion_teeth", "Pinion Teeth"),
      onHelp = M.showHelp,
      min = 1, max = 255, step = 1,
      get = function() return ui.config.pinion_teeth end,
      set = function(val)
        ui.config.pinion_teeth = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_stick_zero", "Stick Zero"), {
      helpText = pageText(i18n, "help_esc_yge_stick_zero", "Throttle pulse width the ESC reads as zero."),
      helpTitle = pageText(i18n, "esc_stick_zero", "Stick Zero"),
      onHelp = M.showHelp,
      min = 900, max = 1900, step = 10, suffix = "us",
      get = function() return ui.config.stick_zero_us end,
      set = function(val)
        ui.config.stick_zero_us = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_stick_range", "Stick Range"), {
      helpText = pageText(i18n, "help_esc_yge_stick_range", "Pulse-width span from zero to full throttle."),
      helpTitle = pageText(i18n, "esc_stick_range", "Stick Range"),
      onHelp = M.showHelp,
      min = 600, max = 1500, step = 10, suffix = "us",
      get = function() return ui.config.stick_range_us end,
      set = function(val)
        ui.config.stick_range_us = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH
  end

  M.foot(ctx, cursorY)
end

return M
