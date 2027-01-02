-- The page of OMP, XDFly and ZTW: one parameter block of 44 bytes and one set of settings, told apart by the signature the
-- block begins with (tasks/msp/api/esc_parameters_*.lua). maker = { id, name, model }: its folder and API, its name, and the
-- word its ESCs are called by in front of their rating.
local Esc = loadScript(_G.rfsuite.paths.core .. "/app/pages/setup/esc_motors/esc_tools/esc_page.lua", "t")()
local pageText = Esc.pageT("setup_esc_motors")

local RATINGS = { "RESERVED", "35A", "65A", "85A", "125A", "155A", "130A", "195A", "300A" }

return function(maker)
local M, ui = Esc.new({
  id = maker.id,
  name = maker.name,
  api = "esc_parameters_" .. maker.id,
  config = {
    -- Governor (Section 3)
    governor = 0,
    gov_p = 5,
    gov_i = 5,
    motor_poles = 10,

    -- Basic (Section 1)
    lv_bec_voltage = 0,
    hv_bec_voltage = 0,
    motor_direction = 0,
    startup_power = 0,
    led_color = 0,
    smart_fan = 0,

    -- Advanced (Section 2)
    timing = 0,
    acceleration = 1,
    brake_type = 0,
    brake_force = 0,
    sr_function = 0,
    capacity_correction = 10,
    auto_restart_time = 0,
    cell_cutoff = 2
  },
  details = function(bytes)
    local rating = RATINGS[bytes[4]]
    return rating and maker.model .. " " .. rating or maker.name, "", "SW" .. (bytes[3] >> 4) .. "." .. (bytes[3] & 0xF)
  end
})

-- Which settings this ESC has: a bit for each in the last four bytes of its block, counted from 1 here.
local function isFieldActive(field)
  return (ui.parsedCache.activefields >> (field - 1)) & 1 ~= 0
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
    if isFieldActive(5) then
      local lvBecOpts = {
        { value = 0, label = "6.0V" },
        { value = 1, label = "7.4V" },
        { value = 2, label = "8.4V" }
      }
      local becVoltageLvLabel = pageText(i18n, "esc_bec_voltage_lv", "BEC Voltage (LV)")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, becVoltageLvLabel, lvBecOpts, ui.config.lv_bec_voltage, function(val)
        ui.config.lv_bec_voltage = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(11) then
      local hvBecOpts = {
        { value = 0, label = "6.0V" }, { value = 1, label = "6.2V" }, { value = 2, label = "6.4V" },
        { value = 3, label = "6.6V" }, { value = 4, label = "6.8V" }, { value = 5, label = "7.0V" },
        { value = 6, label = "7.2V" }, { value = 7, label = "7.4V" }, { value = 8, label = "7.6V" },
        { value = 9, label = "7.8V" }, { value = 10, label = "8.0V" }, { value = 11, label = "8.2V" },
        { value = 12, label = "8.4V" }, { value = 13, label = "8.6V" }, { value = 14, label = "8.8V" },
        { value = 15, label = "9.0V" }, { value = 16, label = "9.2V" }, { value = 17, label = "9.4V" },
        { value = 18, label = "9.6V" }, { value = 19, label = "9.8V" }, { value = 20, label = "10.0V" },
        { value = 21, label = "10.2V" }, { value = 22, label = "10.4V" }, { value = 23, label = "10.6V" },
        { value = 24, label = "10.8V" }, { value = 25, label = "11.0V" }, { value = 26, label = "11.2V" },
        { value = 27, label = "11.4V" }, { value = 28, label = "11.6V" }, { value = 29, label = "11.8V" },
        { value = 30, label = "12.0V" }
      }
      local becVoltageHvLabel = pageText(i18n, "esc_bec_voltage_hv", "BEC Voltage (HV)")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, becVoltageHvLabel, hvBecOpts, ui.config.hv_bec_voltage, function(val)
        ui.config.hv_bec_voltage = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(6) then
      local dirOpts = {
        { value = 0, label = "CW" },
        { value = 1, label = "CCW" }
      }
      local motorDirectionLabel = pageText(i18n, "esc_motor_direction", "Motor Direction")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, motorDirectionLabel, dirOpts, ui.config.motor_direction, function(val)
        ui.config.motor_direction = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(12) then
      local spOpts = {
        { value = 0, label = pageText(i18n, "opt_low", "Low") },
        { value = 1, label = pageText(i18n, "opt_medium", "Medium") },
        { value = 2, label = pageText(i18n, "opt_high", "High") }
      }
      local startupPowerLabel = pageText(i18n, "esc_startup_power", "Startup Power")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, startupPowerLabel, spOpts, ui.config.startup_power, function(val)
        ui.config.startup_power = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(18) then
      local colorOpts = {
        { value = 0, label = pageText(i18n, "opt_red", "Red") },
        { value = 1, label = pageText(i18n, "opt_yellow", "Yellow") },
        { value = 2, label = pageText(i18n, "opt_orange", "Orange") },
        { value = 3, label = pageText(i18n, "opt_green", "Green") },
        { value = 4, label = pageText(i18n, "opt_jade_green", "Jade Green") },
        { value = 5, label = pageText(i18n, "opt_blue", "Blue") },
        { value = 6, label = pageText(i18n, "opt_cyan", "Cyan") },
        { value = 7, label = pageText(i18n, "opt_purple", "Purple") },
        { value = 8, label = pageText(i18n, "opt_pink", "Pink") },
        { value = 9, label = pageText(i18n, "opt_white", "White") }
      }
      local ledColorLabel = pageText(i18n, "esc_led_color", "LED Color")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, ledColorLabel, colorOpts, ui.config.led_color, function(val)
        ui.config.led_color = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(19) then
      local fanOpts = {
        { value = 0, label = pageText(i18n, "opt_on", "On") },
        { value = 1, label = pageText(i18n, "opt_off", "Off") }
      }
      local smartFanLabel = pageText(i18n, "esc_smart_fan", "Smart Fan")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, smartFanLabel, fanOpts, ui.config.smart_fan, function(val)
        ui.config.smart_fan = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

  elseif ui.currentSection == 2 then
    -- Advanced Settings
    if isFieldActive(4) then
      local timingOpts = {
        { value = 0, label = pageText(i18n, "opt_auto", "Auto") },
        { value = 1, label = pageText(i18n, "opt_low", "Low") },
        { value = 2, label = pageText(i18n, "opt_medium", "Medium") },
        { value = 3, label = pageText(i18n, "opt_high", "High") }
      }
      local motorTimingLabel = pageText(i18n, "esc_motor_timing", "Motor Timing")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, motorTimingLabel, timingOpts, ui.config.timing, function(val)
        ui.config.timing = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(9) then
      local accelOpts = {
        { value = 0, label = pageText(i18n, "opt_fast", "Fast") },
        { value = 1, label = pageText(i18n, "opt_normal", "Normal") },
        { value = 2, label = pageText(i18n, "opt_slow", "Slow") },
        { value = 3, label = pageText(i18n, "opt_very_slow", "Very Slow") }
      }
      local accelerationLabel = pageText(i18n, "esc_acceleration", "Acceleration")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, accelerationLabel, accelOpts, ui.config.acceleration, function(val)
        ui.config.acceleration = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(14) then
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

    if isFieldActive(15) then
      local srOpts = {
        { value = 0, label = pageText(i18n, "opt_on", "On") },
        { value = 1, label = pageText(i18n, "opt_off", "Off") }
      }
      local synchronousRectificationLabel = pageText(i18n, "esc_synchronous_rectification", "Synchronous Rectification")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, synchronousRectificationLabel, srOpts, ui.config.sr_function, function(val)
        ui.config.sr_function = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(16) then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_capacity_correction", "Capacity Correction"), {
        min = 0, max = 20, step = 1,
        display = function(val) return tostring(val - 10) .. "%" end,
        get = function() return ui.config.capacity_correction end,
        set = function(val)
          ui.config.capacity_correction = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldActive(10) then
      local restartOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = "90s" }
      }
      rowH = Controls.appendComboSelect(children, x, cursorY, w, pageText(i18n, "esc_auto_restart_time", "Auto Restart Time"), restartOpts, ui.config.auto_restart_time, function(val)
        ui.config.auto_restart_time = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(3) or isFieldActive(11) then
      -- Ethos used activeFieldPos = 11 for cell_cutoff in advanced
      local cutoffOpts = {
        { value = 0, label = pageText(i18n, "opt_off", "Off") },
        { value = 1, label = "2.7V" },
        { value = 2, label = "3.0V" },
        { value = 3, label = "3.2V" },
        { value = 4, label = "3.4V" },
        { value = 5, label = "3.6V" },
        { value = 6, label = "3.8V" }
      }
      local cellCutoffLabel = pageText(i18n, "esc_cell_cutoff", "Cell Cutoff")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, cellCutoffLabel, cutoffOpts, ui.config.cell_cutoff, function(val)
        ui.config.cell_cutoff = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

  elseif ui.currentSection == 3 then
    -- Governor Settings
    if isFieldActive(2) then
      local govOpts = {
        { value = 0, label = "ESC Gov" },
        { value = 1, label = pageText(i18n, "opt_external_gov", "External Gov") },
        { value = 2, label = pageText(i18n, "opt_flybarless_gov", "Flybarless Gov") }
      }
      local governorModeLabel = pageText(i18n, "esc_governor_mode", "Governor Mode")
      rowH = Controls.appendComboSelect(children, x, cursorY, w, governorModeLabel, govOpts, ui.config.governor, function(val)
        ui.config.governor = val
        markDirty()
      end)
      cursorY = cursorY + rowH
    end

    if isFieldActive(7) then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_p_gain", "Governor P Gain"), {
        min = 1, max = 10, step = 1,
        get = function() return ui.config.gov_p end,
        set = function(val)
          ui.config.gov_p = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldActive(8) then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_governor_i_gain", "Governor I Gain"), {
        min = 1, max = 10, step = 1,
        get = function() return ui.config.gov_i end,
        set = function(val)
          ui.config.gov_i = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end

    if isFieldActive(17) then
      rowH = Controls.appendNumberField(children, x, cursorY, w, pageText(i18n, "esc_motor_pole_pairs", "Motor Pole Pairs"), {
        -- XDFly's manual has Pole Pairs, 1 to 30. An ESC that holds more, as earlier releases offered up to 55, shows it and
        -- keeps it until the value is changed.
        min = 1, max = math.max(30, ui.parsedCache.motor_poles), step = 1,
        helpText = pageText(i18n, "help_esc_motor_pole_pairs", "Half the number of poles: a motor with 10 poles has 5 pole pairs."),
        get = function() return ui.config.motor_poles end,
        set = function(val)
          ui.config.motor_poles = val
          markDirty()
        end
      })
      cursorY = cursorY + rowH
    end
  end

  M.foot(ctx, cursorY)
end

return M
end
