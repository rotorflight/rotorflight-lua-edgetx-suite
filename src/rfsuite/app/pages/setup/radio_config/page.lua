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
local Rows = nil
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

local function display(val)
  return tostring(val) .. "us"
end

-- One number of the page, kept in ui.config[key]. `changed` runs behind a change.
local function field(label, key, default, min, max, changed)
  return { label = label, min = min, max = max, display = display,
    get = function() return ui.config[key] or default end,
    set = Reader.setter(ui, RECORD, function(val)
      if ui.config[key] ~= val then
        ui.config[key] = val
        ui.dirty = true
        if changed then changed() end
      end
    end) }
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
  if not Rows then Rows = loadModule("ui/field_rows.lua")(Controls) end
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

  local rows = {
    { name = pageText(i18n, "stick", "Stick"),
      left = field(pageText(i18n, "center", "Center"), "rc_center", 1500, 1400, 1600),
      right = field(pageText(i18n, "deflection", "Deflection"), "rc_deflection", 510, 200, 700) },
    { name = pageText(i18n, "deadband", "Deadband"),
      left = field(pageText(i18n, "cyclic", "Cyclic"), "rc_deadband", 4, 0, 100),
      right = field(pageText(i18n, "yaw_deadband", "Yaw"), "rc_yaw_deadband", 4, 0, 100) }
  }

  -- Throttle row(s) - dynamically drawn based on API version
  local session = getSession()
  local rawApiVersion = session and session.apiVersion
  local isAtLeast = rawApiVersion and ApiVersion and ApiVersion.isAtLeast and ApiVersion.isAtLeast(rawApiVersion, { 12, 0, 9 })
  local throttle, minLabel = pageText(i18n, "throttle", "Throttle"), pageText(i18n, "min_throttle", "Min")
  local maximum = field(pageText(i18n, "max_throttle", "Max"), "rc_max_throttle", 1900, 1510, 2150)

  if isAtLeast then
    -- API >= 12.0.9 has no rc_arm_throttle: only Min & Max
    rows[3] = { name = throttle, left = field(minLabel, "rc_min_throttle", 1100, 860, 1500), right = maximum }
  else
    -- API < 12.0.9 has Arming, Min, and Max
    rows[3] = { name = throttle,
      left = field(pageText(i18n, "arming", "Arming"), "rc_arm_throttle", 1000, 850, 1500, function()
        validateThrottle()
        if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
      end),
      right = field(minLabel, "rc_min_throttle", 1100, (ui.config.rc_arm_throttle or 1000) + 10, 1500) }
    -- Max Throttle goes on its own row in Column 1
    rows[4] = { name = "", left = maximum }
  end
  Rows.appendAll(children, x, cursorY, w, rows)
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
  Rows = nil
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
