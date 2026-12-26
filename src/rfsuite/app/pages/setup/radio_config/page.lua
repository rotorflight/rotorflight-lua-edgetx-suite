local M = {}

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Controls = nil
local Common = nil
local ApiVersion = nil
local Reader = nil
local t = nil
local validateThrottle
local RECORD = {
  key = "setup_radio_config",
  pageId = "setup_radio_config",
  reads = { { api = "rc_config" } },
  show = function(ui, record)
    for key, value in pairs(record) do ui.config[key] = value end
    validateThrottle()
  end,
}

local ui = {
  dirty = false,
  config = {},
  runtime = {},
  loading = false,
  progress = 0
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not ApiVersion then ApiVersion = (_G.rfsuite.require or loadModule)("lib/api_version.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not t then t = Common and Common.pageT("setup_radio_config") or nil end

  if type(ui.runtime) ~= "table" then ui.runtime = {} end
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

function validateThrottle()
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  local isAtLeast = rawApiVersion and ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, { 12, 0, 9 })
  if isAtLeast then
    return
  end
  local arm = tonumber(ui.config.rc_arm_throttle)
  local min = tonumber(ui.config.rc_min_throttle)
  if arm and min then
    if min < (arm + 10) then
      ui.config.rc_min_throttle = arm + 10
      ui.dirty = true
    end
  end
end

local function getBaseTitle()
  return pageText(nil, "title", "Radio Config")
end

local function appendDoubleFieldRow(children, x, y, w, rowLabelText, field1, field2)
  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  local rowH = (Controls and Controls.ROW_H) or 40
  local labelY = (Controls and Controls.labelY and Controls.labelY(y, rowH)) or (y + math.floor((rowH - 21) / 2))
  local cellTop = (Controls and Controls.controlY and Controls.controlY(y, rowH)) or (y + math.floor((rowH - 32) / 2))
  local dividerY = y + rowH

  local mainW    = math.floor(w * 0.18)
  local labelW1  = math.floor(w * 0.14)
  local editW1   = math.floor(w * 0.24)
  local gap      = 8
  local labelGap = 4

  -- Left row label
  if rowLabelText and rowLabelText ~= "" then
    children[#children + 1] = {
      type  = "label",
      x = x, y = labelY,
      w = mainW,
      text  = rowLabelText,
      color = Palette.text,
      font  = SMLSIZE
    }
  end

  -- Column 1
  local xLabel1 = x + mainW
  local xEdit1  = xLabel1 + labelW1

  if field1 then
    children[#children + 1] = {
      type  = "label",
      x = xLabel1, y = labelY,
      w = labelW1 - labelGap,
      text  = field1.label,
      color = Palette.text,
      font  = SMLSIZE,
      align = RIGHT
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = xEdit1,
      y = cellTop,
      w = editW1,
      min = field1.min,
      max = field1.max,
      active = function() return field1.active ~= false end,
      get = field1.get,
      set = function(val) if canEdit() then field1.set(val) end end,
      display = function(val)
        return tostring(val) .. "us"
      end
    }
  end

  -- Column 2
  if field2 then
    local labelW2 = math.floor(w * 0.14)
    local editW2  = math.floor(w * 0.24)
    -- The second field ends where the controls of the other rows end.
    local xEdit2  = math.max(xEdit1 + editW1 + gap + labelW2, x + w - 10 - editW2)
    local xLabel2 = xEdit2 - labelW2

    children[#children + 1] = {
      type  = "label",
      x = xLabel2, y = labelY,
      w = labelW2 - labelGap,
      text  = field2.label,
      color = Palette.text,
      font  = SMLSIZE,
      align = RIGHT
    }

    children[#children + 1] = {
      type = "numberEdit",
      x = xEdit2,
      y = cellTop,
      w = editW2,
      min = field2.min,
      max = field2.max,
      active = function() return field2.active ~= false end,
      get = field2.get,
      set = function(val) if canEdit() then field2.set(val) end end,
      display = function(val)
        return tostring(val) .. "us"
      end
    }
  end

  -- Divider
  children[#children + 1] = {
    type   = "rectangle",
    x = x, y = dividerY,
    w = w, h = 1,
    color  = Palette.border, filled = true
  }

  return rowH + 1
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
end

function M.getHeaderActions()
  return {
    save = true,
    reload = true,
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message", "Reading radio configuration"), getBaseTitle())
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n
  

  local displayTitle = getBaseTitle()

  if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(displayTitle, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, displayTitle)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  -- Stick row
  cursorY = cursorY + appendDoubleFieldRow(children, x, cursorY, w,
    pageText(i18n, "stick", "Stick"),
    {
      label = pageText(i18n, "center", "Center"),
      min = 1400,
      max = 1600,
      get = function() return ui.config.rc_center or 1500 end,
      set = function(val)
        if ui.config.rc_center ~= val then
          ui.config.rc_center = val
          ui.dirty = true
        end
      end
    },
    {
      label = pageText(i18n, "deflection", "Deflection"),
      min = 200,
      max = 700,
      get = function() return ui.config.rc_deflection or 510 end,
      set = function(val)
        if ui.config.rc_deflection ~= val then
          ui.config.rc_deflection = val
          ui.dirty = true
        end
      end
    }
  )

  -- Deadband row
  cursorY = cursorY + appendDoubleFieldRow(children, x, cursorY, w,
    pageText(i18n, "deadband", "Deadband"),
    {
      label = pageText(i18n, "cyclic", "Cyclic"),
      min = 0,
      max = 100,
      get = function() return ui.config.rc_deadband or 4 end,
      set = function(val)
        if ui.config.rc_deadband ~= val then
          ui.config.rc_deadband = val
          ui.dirty = true
        end
      end
    },
    {
      label = pageText(i18n, "yaw_deadband", "Yaw"),
      min = 0,
      max = 100,
      get = function() return ui.config.rc_yaw_deadband or 4 end,
      set = function(val)
        if ui.config.rc_yaw_deadband ~= val then
          ui.config.rc_yaw_deadband = val
          ui.dirty = true
        end
      end
    }
  )

  -- Throttle row(s) - dynamically drawn based on API version
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  local isAtLeast = rawApiVersion and ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, { 12, 0, 9 })

  if isAtLeast then
    -- API >= 12.0.9 has no rc_arm_throttle: only Min & Max
    cursorY = cursorY + appendDoubleFieldRow(children, x, cursorY, w,
      pageText(i18n, "throttle", "Throttle"),
      {
        label = pageText(i18n, "min_throttle", "Min"),
        min = 860,
        max = 1500,
        get = function() return ui.config.rc_min_throttle or 1100 end,
        set = function(val)
          if ui.config.rc_min_throttle ~= val then
            ui.config.rc_min_throttle = val
            ui.dirty = true
          end
        end
      },
      {
        label = pageText(i18n, "max_throttle", "Max"),
        min = 1510,
        max = 2150,
        get = function() return ui.config.rc_max_throttle or 1900 end,
        set = function(val)
          if ui.config.rc_max_throttle ~= val then
            ui.config.rc_max_throttle = val
            ui.dirty = true
          end
        end
      }
    )
  else
    -- API < 12.0.9 has Arming, Min, and Max
    cursorY = cursorY + appendDoubleFieldRow(children, x, cursorY, w,
      pageText(i18n, "throttle", "Throttle"),
      {
        label = pageText(i18n, "arming", "Arming"),
        min = 850,
        max = 1500,
        get = function() return ui.config.rc_arm_throttle or 1000 end,
        set = function(val)
          if ui.config.rc_arm_throttle ~= val then
            ui.config.rc_arm_throttle = val
            ui.dirty = true
            validateThrottle()
            if type(ui.runtime.requestRebuild) == "function" then
              ui.runtime.requestRebuild()
            end
          end
        end
      },
      {
        label = pageText(i18n, "min_throttle", "Min"),
        min = (ui.config.rc_arm_throttle or 1000) + 10,
        max = 1500,
        get = function() return ui.config.rc_min_throttle or 1100 end,
        set = function(val)
          if ui.config.rc_min_throttle ~= val then
            ui.config.rc_min_throttle = val
            ui.dirty = true
          end
        end
      }
    )

    -- Max Throttle goes on its own row in Column 1
    cursorY = cursorY + appendDoubleFieldRow(children, x, cursorY, w,
      "",
      {
        label = pageText(i18n, "max_throttle", "Max"),
        min = 1510,
        max = 2150,
        get = function() return ui.config.rc_max_throttle or 1900 end,
        set = function(val)
          if ui.config.rc_max_throttle ~= val then
            ui.config.rc_max_throttle = val
            ui.dirty = true
          end
        end
      },
      nil
    )
  end
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  validateThrottle()
  return Reader.saveRecord(ui, RECORD, nil, true)
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/radio_config/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end


function M.onClose()
  if Common and type(Common.resetPageState) == "function" then
    Common.resetPageState(ui, {
      resetLoaded = true,
      resetDirty = true
    })
  end
  Controls = nil
  Common = nil
  ApiVersion = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
