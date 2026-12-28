local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Controls = nil
local Servos = nil
local Common = nil
local t = nil

local ui = {
  dirty = false,
  loading = false,
  progress = 0,
  -- The values of the servo on the page, and what the flight controller said about its outputs (servo_records.lua).
  config = {},
  outputs = {},
  selectedServoIndex = 0, -- 0-indexed
  override = nil,
  runtime = {}
}

-- The PWM servos are the head of the packed total MSP_STATUS reports; with bus servos on, the tail is the bus channels.
local function pwmServoCount(outputs)
  local total = outputs.count or 0
  if total < 1 then total = 4 end
  if outputs.bus and total >= 18 and not (system and system.getVersion and system.getVersion().simulation) then
    return total - 18
  end
  return total
end

-- With no PWM servo, servo 0 is a bus servo's record: nothing is drawn or saved then.
local SERVOS = {
  name = "pwm",
  first = 0,
  packed = function(_, index) return index end,
  count = pwmServoCount
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not t then t = Common and Common.pageT("setup_servos") or nil end

  if type(ui.runtime) ~= "table" then ui.runtime = {} end
  if not Servos then
    local new = loadModule("app/pages/setup/servos/servo_records.lua")
    Servos = new and new(ui, SERVOS) or nil
  end
end

local function pageText(i18n, key, fallback)
  if t then
    local translated = t(i18n, key, fallback)
    if translated ~= nil and translated ~= "" and translated ~= key then
      return translated
    end
  end
  return fallback
end

local function getServoTitle(i18n, idx)
  local swashType = ui.outputs.swash_type or 0
  local tailMode = ui.outputs.tail_rotor_mode or 0

  if swashType == 1 then -- DIRECT
    if tailMode == 0 and idx == 4 then
      return pageText(i18n, "tail", "TAIL")
    end
  elseif swashType >= 2 and swashType <= 4 then -- CPPM
    if idx == 1 then return pageText(i18n, "cyc_pitch", "CYC.PITCH") end
    if idx == 2 then return pageText(i18n, "cyc_left", "CYC.LEFT") end
    if idx == 3 then return pageText(i18n, "cyc_right", "CYC.RIGHT") end
    if tailMode == 0 and idx == 4 then
      return pageText(i18n, "tail", "TAIL")
    end
  elseif swashType == 5 or swashType == 6 then -- FPPM
    if tailMode == 0 and idx == 4 then
      return pageText(i18n, "tail", "TAIL")
    end
  end

  return pageText(i18n, "servo", "Servo") .. " " .. idx
end

local function overrideActive()
  return Servos ~= nil and Servos.overrideActive()
end

function M.canSave()
  return Servos ~= nil and Servos.canSave()
end

function M.wakeup(ctx)
  ensureDeps()
  if Servos then Servos.wakeup(ctx and ctx.requestRebuild) end
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
    -- Switching the override on waits for this visit's read, as Save does. Switching it off is
    -- always offered.
    star = overrideActive() or M.canSave(),
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Servos then return "loading", 0 end
  -- Asked before every build, and only looked up where it is shown.
  return Servos.view(requestRebuild, function() return pageText(i18n, "loading", "Reading servos configuration...") end,
    function() return pageText(i18n, "pwm", "PWM Output") end)
end

function M.build(ctx)
  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit() return Servos ~= nil and Servos.canEdit(visit, token) end
  visit.askUnsavedChanges = ctx and ctx.askUnsavedChanges or nil
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  -- Determine display title
  local title = pageText(i18n, "pwm", "PWM Output")
  -- While the override is on only Center is a control. The other settings and the servo selector
  -- are drawn as text, not as disabled controls: a disabled control still takes the focus (the
  -- first control does after every rebuild, and the rotary reaches the others), and one holding
  -- the focus keeps EXIT from the tool, so the page could not be left until the rotary was turned.
  local locked = overrideActive()
  if locked and ui.override:confirmed() then
    title = title .. " *"
  end

  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 50)
  end

  local Palette = _G.rfsuite and _G.rfsuite.palette or loadModule("ui/palette.lua")
  local rowH = Controls.ROW_H or 40
  local valueX = x + math.floor(w * 0.6)
  -- A setting the override holds still: its label and value as text, nothing that takes the focus.
  local function lockedRow(labelText, valueText)
    local labelY = type(Controls.labelY) == "function" and Controls.labelY(cursorY, rowH) or cursorY
    local muted = Palette and Palette.muted or nil
    children[#children + 1] = {
      type = "label", x = x, y = labelY, w = valueX - x - 8,
      text = labelText, color = muted, font = SMLSIZE
    }
    children[#children + 1] = {
      type = "label", x = valueX, y = labelY, w = x + w - valueX - 10,
      text = valueText, color = muted, font = SMLSIZE, align = RIGHT
    }
    children[#children + 1] = {
      type = "rectangle", x = x, y = cursorY + rowH, w = w, h = 1,
      color = Palette and Palette.border or nil, filled = true
    }
    return rowH + 1
  end
  local function yesNo(value)
    if value == 1 then return pageText(i18n, "tbl_yes", "YES") end
    return pageText(i18n, "tbl_no", "NO")
  end

  local pwmCount = pwmServoCount(ui.outputs)

  local servoOptions = {}
  for i = 1, pwmCount do
    servoOptions[#servoOptions + 1] = {
      label = getServoTitle(i18n, i),
      value = i - 1
    }
  end

  -- 1) Active Servo Dropdown
  if locked then
    cursorY = cursorY + lockedRow(pageText(i18n, "servo", "Servo"), getServoTitle(i18n, ui.selectedServoIndex + 1))
  else
    cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
      pageText(i18n, "servo", "Servo"),
      servoOptions,
      ui.selectedServoIndex,
      function(val)
        if ui.selectedServoIndex == val or not canEdit() then return end
        if not ui.dirty then return Servos.select(val) end
        -- Save writes the selected servo only, so an edit left on this one would be dropped by
        -- the pick. The host's unsaved-changes question comes first: Save stores this servo and
        -- then picks, Discard puts back what the board holds and then picks, Stay keeps both.
        -- Where it cannot be asked, the pick does not happen and the selector shows this servo.
        -- The answers act only on this visit: ui.runtime is dropped on close and made anew on the
        -- next visit, so a write that completes after the page has gone picks nothing.
        local from = ui.selectedServoIndex
        local function here() return ui.runtime == visit and ui.selectedServoIndex == from end
        local asked = type(visit.askUnsavedChanges) == "function" and visit.askUnsavedChanges({
          message = pageText(i18n, "switch_unsaved_msg",
            "This servo has changes that are not saved. Picking another servo discards them."),
          saved = function() if here() then Servos.select(val) end end,
          discard = function()
            if here() then
              Servos.discard()
              Servos.select(val)
            end
          end
        })
        if not asked and visit.requestRebuild then visit.requestRebuild() end
      end,
      {
        helpText = pageText(i18n, "help_servo",
          "The servo output whose settings are shown below.")
      }
    )
  end

  if pwmCount < 1 then return end

  local s = ui.config
  do
    -- 2) Center
    cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
      pageText(i18n, "center", "Center"),
      {
        min = 50,
        max = 2250,
        step = 1,
        get = function() return s.mid or 1500 end,
        set = function(val)
          if not canEdit() then return end
          if s.mid ~= val then
            s.mid = val
            ui.dirty = true
          end
        end,
        display = function(v) return tostring(v) .. "us" end,
        suffix = "us",
        helpText = pageText(i18n, "help_center",
          "Centre position in us; the servo arm should be level there. With * on, a change moves the servo at once.")
      }
    )

    -- 3) Minimum
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "minimum", "Minimum"), tostring(s.min or -700) .. "us")
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "minimum", "Minimum"),
        {
          min = -1000,
          max = 1000,
          step = 1,
          get = function() return s.min or -700 end,
          set = function(val)
            if not canEdit() then return end
            if s.min ~= val then
              s.min = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) .. "us" end,
          suffix = "us",
          helpText = pageText(i18n, "help_minimum",
            "Lowest point of travel; it limits the negative throw so the servo arm does not bind.")
        }
      )
    end

    -- 4) Maximum
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "maximum", "Maximum"), tostring(s.max or 700) .. "us")
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "maximum", "Maximum"),
        {
          min = -1000,
          max = 1000,
          step = 1,
          get = function() return s.max or 700 end,
          set = function(val)
            if not canEdit() then return end
            if s.max ~= val then
              s.max = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) .. "us" end,
          suffix = "us",
          helpText = pageText(i18n, "help_maximum",
            "Highest point of travel; it limits the positive throw so the servo arm does not bind.")
        }
      )
    end

    -- 5) Scale Negative
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "scale_negative", "Scale Negative"), tostring(s.scaleNeg or 500))
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "scale_negative", "Scale Negative"),
        {
          min = 100,
          max = 1000,
          step = 1,
          get = function() return s.scaleNeg or 500 end,
          set = function(val)
            if not canEdit() then return end
            if s.scaleNeg ~= val then
              s.scaleNeg = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) end,
          suffix = "",
          helpText = pageText(i18n, "help_scale_negative",
            "Scaling on the negative side; typically 500 for 1520 us servos and 250 for 760 us servos.")
        }
      )
    end

    -- 6) Scale Positive
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "scale_positive", "Scale Positive"), tostring(s.scalePos or 500))
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "scale_positive", "Scale Positive"),
        {
          min = 100,
          max = 1000,
          step = 1,
          get = function() return s.scalePos or 500 end,
          set = function(val)
            if not canEdit() then return end
            if s.scalePos ~= val then
              s.scalePos = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) end,
          suffix = "",
          helpText = pageText(i18n, "help_scale_positive",
            "Scaling on the positive side; typically 500 for 1520 us servos and 250 for 760 us servos.")
        }
      )
    end

    -- 7) Rate
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "rate", "Rate"), tostring(s.rate or 333) .. "Hz")
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "rate", "Rate"),
        {
          min = 50,
          max = 5000,
          step = 1,
          get = function() return s.rate or 333 end,
          set = function(val)
            if not canEdit() then return end
            if s.rate ~= val then
              s.rate = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) .. "Hz" end,
          suffix = "Hz",
          helpText = pageText(i18n, "help_rate",
            "PWM update rate; 50 Hz for analog servos, typically 100 to 560 Hz for digital ones. Check the servo's data sheet. Changing it restarts the flight controller on Save; the servos can move then.")
        }
      )
    end

    -- 8) Speed
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "speed", "Speed"), tostring(s.speed or 0) .. "ms")
    else
      cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
        pageText(i18n, "speed", "Speed"),
        {
          min = 0,
          max = 60000,
          step = 1,
          get = function() return s.speed or 0 end,
          set = function(val)
            if not canEdit() then return end
            if s.speed ~= val then
              s.speed = val
              ui.dirty = true
            end
          end,
          display = function(v) return tostring(v) .. "ms" end,
          suffix = "ms",
          helpText = pageText(i18n, "help_speed",
            "Limits the servo speed: the time in ms for 60 degrees of rotation; 0 means no limit.")
        }
      )
    end

    -- 9) Reverse
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "reverse", "Reverse"), yesNo(s.reverse))
    else
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
        pageText(i18n, "reverse", "Reverse"),
        {
          { label = pageText(i18n, "tbl_no", "NO"), value = 0 },
          { label = pageText(i18n, "tbl_yes", "YES"), value = 1 }
        },
        s.reverse or 0,
        function(val)
          if not canEdit() then return end
          if s.reverse ~= val then
            s.reverse = val
            ui.dirty = true
            if type(ui.runtime.requestRebuild) == "function" then
              ui.runtime.requestRebuild()
            end
          end
        end,
        {
          helpText = pageText(i18n, "help_reverse",
            "Reverse the servo when it moves the wrong way.")
        }
      )
    end

    -- 10) Geometry
    if locked then
      cursorY = cursorY + lockedRow(pageText(i18n, "geometry", "Geometry"), yesNo(s.geometry))
    else
      cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
        pageText(i18n, "geometry", "Geometry"),
        {
          { label = pageText(i18n, "tbl_no", "NO"), value = 0 },
          { label = pageText(i18n, "tbl_yes", "YES"), value = 1 }
        },
        s.geometry or 0,
        function(val)
          if not canEdit() then return end
          if s.geometry ~= val then
            s.geometry = val
            ui.dirty = true
            if type(ui.runtime.requestRebuild) == "function" then
              ui.runtime.requestRebuild()
            end
          end
        end,
        {
          helpText = pageText(i18n, "help_geometry",
            "Corrects the rotational geometry at the ends of travel; do not use it with linear servos.")
        }
      )
    end
  end
end

-- A save that restarts the flight controller says so first, whatever the preference: the servos can move as it starts.
function M.getSaveConfirm(ctx)
  if not Servos or not ui.runtime or not Servos.restarts() then return nil end
  local message = pageText(ctx and ctx.i18n, "rate_restart_confirm",
    "The rate counts only after a restart: Save restarts the flight controller. The servos can move then. Save now?")
  ui.runtime.restartSaid = ui.config.rate -- last: the host goes on without the question where this call is stopped
  return { always = true, message = message }
end

function M.onSave(ctx)
  -- `ctx.onSaved` is the host's: the pilot answered Save to the question put before another servo
  -- was picked.
  if not Servos or not ui.runtime then return false, "loaded_data_missing" end
  local said = ui.runtime.restartSaid
  ui.runtime.restartSaid = nil
  if Servos.restarts() and said ~= ui.config.rate then
    return false, pageText(ctx and ctx.i18n, "rate_restart_unsaid",
      "Not saved: the question about the restart did not come up. Press Save again.")
  end
  return Servos.save(ctx and ctx.onSaved)
end

function M.onReload()
  -- Reload ends the override, as leaving does.
  if ui.runtime.readPending then return false end
  Servos.reload(true)
  return true
end

function M.onStar(ctx)
  if not Servos then return false end
  local i18n = ctx and ctx.i18n
  return Servos.press(function(on)
    if on then
      return pageText(i18n, "enable_servo_override", "Enable servo override"),
        pageText(i18n, "enable_servo_override_msg", "Servo override allows you to 'trim' your servo center point in real time.")
    end
    return pageText(i18n, "disable_servo_override", "Disable servo override"),
      pageText(i18n, "disable_servo_override_msg", "Return control of the servos to the flight controller.")
  end, pageText(i18n, "override_armed_unknown",
    "The flight controller does not report whether it is armed. Make sure the rotors cannot spin."))
end

function M.onClose()
  if Servos and ui.runtime then Servos.close() end
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true,
      resetConfig = true,
      resetApiData = true
    })
  end
  Controls = nil
  Servos = nil
  Common = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
