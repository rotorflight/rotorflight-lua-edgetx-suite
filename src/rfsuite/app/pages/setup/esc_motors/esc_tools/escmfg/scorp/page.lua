local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local M, ui = Esc.new({
  id = "scorp",
  name = "Scorpion",
  api = "esc_parameters_scorpion",
  config = {
    -- Basic (Section 1)
    esc_mode = 0,
    rotation = 0,
    bec_voltage = 0,
    telemetry_protocol = 0,

    -- Advanced (Section 2)
    soft_start_time = 10000,
    runup_time = 12000,
    bailout = 1500,
    gov_proportional = 100,
    gov_integral = 200,
    motor_startup_sound = 0,

    -- Limits (Section 3)
    protection_delay = 1000,
    cutoff_handling = 5000,
    max_temperature = 12000,
    max_current = 8000,
    min_voltage = 3000,
    max_used = 5000
  },
  readsBack = true,
  write = function(data)
    data.esc_command = 0 -- what the ESC wants to see in a write
  end,
  -- Hundredths of an amp in the block, whole amps in the model's file. A 0 is what the ESC sent: a short block is refused.
  limit = { origin = "scorpion", amps = function(record) return record.max_current / 100 end }
})

function M.onHelp(ctx)
  local help = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/escmfg/scorp/help.lua", "t")()
  return help({ i18n = ctx and ctx.i18n })
end

function M.build(ctx)
  local children, x, w, i18n = ctx.children, ctx.x, ctx.w, ctx.i18n
  local Controls, cursorY = M.head(ctx, {
    pageText(i18n, "section_basic", "Basic"),
    pageText(i18n, "section_advanced", "Advanced"),
    pageText(i18n, "section_limits", "Limits")
  })
  local rowH
  local function markDirty()
    ui.dirty = true
  end

  if ui.currentSection == 1 then
    -- Basic Settings
    local modeOpts = {
      { value = 0, label = "Heli Gov" },
      { value = 1, label = "Heli Store" },
      { value = 2, label = "VBar Gov" },
      { value = 3, label = "Ext Gov" },
      { value = 4, label = pageText(i18n, "scorp_opt_airplane", "Airplane") },
      { value = 5, label = pageText(i18n, "scorp_opt_boat", "Boat") },
      { value = 6, label = "Quad" }
    }
    local modeLabel = pageText(i18n, "esc_mode", "ESC Mode")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, modeLabel, modeOpts, ui.config.esc_mode, function(val)
      ui.config.esc_mode = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_scorp_esc_mode", "The ESC's operating mode: one of its helicopter governor modes, or a mode for an airplane, a boat or a quad."),
      helpTitle = modeLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local rotOpts = {
      { value = 0, label = "CCW" },
      { value = 1, label = "CW" }
    }
    local motorRotationLabel = pageText(i18n, "esc_motor_rotation", "Motor Rotation")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, motorRotationLabel, rotOpts, ui.config.rotation, function(val)
      ui.config.rotation = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_scorp_rotation", "Direction the motor turns, counter-clockwise or clockwise."),
      helpTitle = motorRotationLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local becOpts = {
      { value = 0, label = "5.1 V" },
      { value = 1, label = "6.1 V" },
      { value = 2, label = "7.3 V" },
      { value = 3, label = "8.3 V" },
      { value = 4, label = pageText(i18n, "opt_disabled", "Disabled") }
    }
    local becVoltageLabel = pageText(i18n, "esc_bec_voltage", "BEC Voltage")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, becVoltageLabel, becOpts, ui.config.bec_voltage, function(val)
      ui.config.bec_voltage = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_scorp_bec_voltage", "The voltage the ESC's BEC puts out, or Disabled to leave the BEC off."),
      helpTitle = becVoltageLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

    local teleOpts = {
      { value = 0, label = "Standard" },
      { value = 1, label = "VBar" },
      { value = 2, label = "ExBus" },
      { value = 3, label = "Unsolicited" },
      { value = 4, label = "Fut S.Bus" }
    }
    local telemetryProtocolLabel = pageText(i18n, "telemetry_protocol", "Telemetry Protocol")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, telemetryProtocolLabel, teleOpts, ui.config.telemetry_protocol, function(val)
      ui.config.telemetry_protocol = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_scorp_telemetry_protocol", "The format the ESC sends its telemetry in."),
      helpTitle = telemetryProtocolLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_soft_start_time", "Soft Start Time"), {
      helpText = pageText(i18n, "help_scorp_soft_start_time", "How long the ESC takes to bring the motor up on a soft start, 0 to 60 seconds."),
      helpTitle = pageText(i18n, "esc_soft_start_time", "Soft Start Time"),
      onHelp = M.showHelp,
      min = 0, max = 60000, step = 1000,
      display = function(val) return string.format("%ds", math.floor(val / 1000)) end,
      get = function() return ui.config.soft_start_time end,
      set = function(val)
        ui.config.soft_start_time = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_runup_time", "Runup Time"), {
      helpText = pageText(i18n, "help_scorp_runup_time", "How long the ESC takes for a runup, 0 to 60 seconds."),
      helpTitle = pageText(i18n, "esc_runup_time", "Runup Time"),
      onHelp = M.showHelp,
      min = 0, max = 60000, step = 1000,
      display = function(val) return string.format("%ds", math.floor(val / 1000)) end,
      get = function() return ui.config.runup_time end,
      set = function(val)
        ui.config.runup_time = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_bailout_time", "Bailout Time"), {
      helpText = pageText(i18n, "help_scorp_bailout_time", "How long the ESC's bailout takes, 0 to 65 seconds. It holds the time in milliseconds, in 16 bits, so 65 is the longest whole second."),
      helpTitle = pageText(i18n, "esc_bailout_time", "Bailout Time"),
      onHelp = M.showHelp,
      -- Bailout is a 16-bit count of milliseconds on the wire (esc_parameters_scorpion.lua),
      -- so 65 s is the last whole second it holds; 66 s and up would wrap to under 35 s.
      min = 0, max = 65000, step = 1000,
      display = function(val) return string.format("%ds", math.floor(val / 1000)) end,
      get = function() return ui.config.bailout end,
      set = function(val)
        ui.config.bailout = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_p_gain", "Governor P Gain"), {
      helpText = pageText(i18n, "help_scorp_gov_p", "Proportional gain of the ESC's own governor, 0.30 to 1.80."),
      helpTitle = pageText(i18n, "esc_governor_p_gain", "Governor P Gain"),
      onHelp = M.showHelp,
      min = 30, max = 180, step = 1,
      display = function(val) return string.format("%.2f", val / 100) end,
      get = function() return ui.config.gov_proportional end,
      set = function(val)
        ui.config.gov_proportional = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_i_gain", "Governor I Gain"), {
      helpText = pageText(i18n, "help_scorp_gov_i", "Integral gain of the ESC's own governor, 1.50 to 2.50."),
      helpTitle = pageText(i18n, "esc_governor_i_gain", "Governor I Gain"),
      onHelp = M.showHelp,
      min = 150, max = 250, step = 1,
      display = function(val) return string.format("%.2f", val / 100) end,
      get = function() return ui.config.gov_integral end,
      set = function(val)
        ui.config.gov_integral = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    local soundOpts = {
      { value = 0, label = pageText(i18n, "opt_on", "On") },
      { value = 1, label = pageText(i18n, "opt_off", "Off") }
    }
    local startupSoundLabel = pageText(i18n, "esc_startup_sound", "Startup Sound")
    rowH = Controls.appendComboSelect(children, x, cursorY, w, startupSoundLabel, soundOpts, ui.config.motor_startup_sound, function(val)
      ui.config.motor_startup_sound = val
      markDirty()
    end, {
      helpText = pageText(i18n, "help_scorp_startup_sound", "Whether the motor plays its tune at start."),
      helpTitle = startupSoundLabel,
      onHelp = M.showHelp
    })
    cursorY = cursorY + rowH

  elseif ui.currentSection == 3 then
    -- Limits Settings
    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_protection_delay", "Protection Delay"), {
      helpText = pageText(i18n, "help_scorp_protection_delay", "How long the ESC waits before its protections take effect, 0 to 5 seconds."),
      helpTitle = pageText(i18n, "esc_protection_delay", "Protection Delay"),
      onHelp = M.showHelp,
      min = 0, max = 5000, step = 1000,
      display = function(val) return string.format("%ds", math.floor(val / 1000)) end,
      get = function() return ui.config.protection_delay end,
      set = function(val)
        ui.config.protection_delay = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_cutoff_handling", "Cutoff Handling"), {
      helpText = pageText(i18n, "help_scorp_cutoff_handling", "How hard the ESC cuts back when a limit is reached, 0 to 100 %."),
      helpTitle = pageText(i18n, "esc_cutoff_handling", "Cutoff Handling"),
      onHelp = M.showHelp,
      min = 0, max = 10000, step = 100,
      display = function(val) return string.format("%d%%", math.floor(val / 100)) end,
      get = function() return ui.config.cutoff_handling end,
      set = function(val)
        ui.config.cutoff_handling = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_max_temperature", "Max Temperature"), {
      helpText = pageText(i18n, "help_scorp_max_temperature", "The temperature the ESC limits at, 0 to 400 degrees Celsius."),
      helpTitle = pageText(i18n, "esc_max_temperature", "Max Temperature"),
      onHelp = M.showHelp,
      min = 0, max = 40000, step = 100,
      display = function(val) return string.format("%dC", math.floor(val / 100)) end,
      get = function() return ui.config.max_temperature end,
      set = function(val)
        ui.config.max_temperature = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_max_current", "Max Current"), {
      helpText = pageText(i18n, "help_scorp_max_current", "The current the ESC limits at, 0 to 300 A. The radio notes a set limit for the dashboard's ESC load and clears its note at 0."),
      helpTitle = pageText(i18n, "esc_max_current", "Max Current"),
      onHelp = M.showHelp,
      min = 0, max = 30000, step = 100,
      display = function(val) return string.format("%dA", math.floor(val / 100)) end,
      get = function() return ui.config.max_current end,
      set = function(val)
        ui.config.max_current = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_min_voltage", "Min Voltage"), {
      helpText = pageText(i18n, "help_scorp_min_voltage", "The pack voltage the ESC cuts back at, 0 to 70 V."),
      helpTitle = pageText(i18n, "esc_min_voltage", "Min Voltage"),
      onHelp = M.showHelp,
      min = 0, max = 7000, step = 100,
      display = function(val) return string.format("%.1fV", val / 100) end,
      get = function() return ui.config.min_voltage end,
      set = function(val)
        ui.config.min_voltage = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH

    rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_max_capacity_used", "Max Capacity Used"), {
      helpText = pageText(i18n, "help_scorp_max_capacity_used", "The capacity the ESC allows to be drawn, 0 to 60 Ah."),
      helpTitle = pageText(i18n, "esc_max_capacity_used", "Max Capacity Used"),
      onHelp = M.showHelp,
      min = 0, max = 6000, step = 100,
      display = function(val) return string.format("%.1fAh", val / 100) end,
      get = function() return ui.config.max_used end,
      set = function(val)
        ui.config.max_used = val
        markDirty()
      end
    })
    cursorY = cursorY + rowH
  end

  M.foot(ctx, cursorY)
end

return M
