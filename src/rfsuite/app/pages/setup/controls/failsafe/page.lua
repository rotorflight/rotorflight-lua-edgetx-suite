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
local ConfirmDialog = nil
local Reader = nil
local t = nil

-- One key and fallback pair per channel, in the form the packager translates in place, so an
-- installed suite shows the channel names in the pilot's language.
local CHANNEL_NAMES = {
  { labelKey = "roll", labelFallback = "Roll" },
  { labelKey = "pitch", labelFallback = "Pitch" },
  { labelKey = "yaw", labelFallback = "Yaw" },
  { labelKey = "collective", labelFallback = "Collective" },
  { labelKey = "throttle", labelFallback = "Throttle" },
  { labelKey = "aux1", labelFallback = "AUX 1" },
  { labelKey = "aux2", labelFallback = "AUX 2" },
  { labelKey = "aux3", labelFallback = "AUX 3" },
  { labelKey = "aux4", labelFallback = "AUX 4" },
  { labelKey = "aux5", labelFallback = "AUX 5" },
  { labelKey = "aux6", labelFallback = "AUX 6" },
  { labelKey = "aux7", labelFallback = "AUX 7" },
  { labelKey = "aux8", labelFallback = "AUX 8" },
  { labelKey = "aux9", labelFallback = "AUX 9" },
  { labelKey = "aux10", labelFallback = "AUX 10" },
  { labelKey = "aux11", labelFallback = "AUX 11" },
  { labelKey = "aux12", labelFallback = "AUX 12" },
  { labelKey = "aux13", labelFallback = "AUX 13" }
}

local RECORD = {
  key = "setup_controls_failsafe",
  pageId = "setup_controls_failsafe",
  reads = { { api = "rxfail_config" } },
  apply = function(_, records)
    local parsed, record = records.rxfail_config, {}
    for i = 1, parsed.channel_count do
      record[i] = { mode = parsed["channel_" .. i .. "_mode"], value = parsed["channel_" .. i .. "_value"] }
    end
    return record
  end,
  show = function(ui, record)
    ui.channels, ui.dirtyChannels = {}, {}
    for i, channel in ipairs(record) do ui.channels[i] = { mode = channel.mode, value = channel.value } end
  end,
}

local ui = {
  dirty = false,
  channels = {}, -- one for each channel, { mode = 0, value = 1500 }
  dirtyChannels = {}, -- maps channelIndex (1..18) -> true
  runtime = {},
  loading = false,
  progress = 0
}

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not t then t = Common and Common.pageT("setup_failsafe") or nil end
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
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading", "Loading failsafe configuration..."), pageText(i18n, "title", "Failsafe"))
end

function M.build(ctx)
  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local title = pageText(i18n, "title", "Failsafe")
  if type(ui.runtime.syncHeaderTitle) == "function" then
    ui.runtime.syncHeaderTitle(title, M.getHeaderActions())
  end

  local cursorY = y
  if Controls and type(Controls.appendStaticSectionHeader) == "function" then
    Controls.appendStaticSectionHeader(children, x, cursorY, w, title)
    cursorY = cursorY + (Controls.STATIC_SECTION_H or 38)
  end

  local rightMargin = 10
  local leftMargin = 10
  local gap = 8
  local modeW = math.floor(w * 0.32)
  local valueW = math.floor(w * 0.24)
  local rowH = (Controls and Controls.ROW_H) or 40
  local valueX = w - rightMargin - valueW
  local modeX = valueX - gap - modeW
  local titleW = modeX - leftMargin - gap

  -- Column heads with their own ? above the mode and the value column: the two settings every
  -- channel row repeats, so each is explained once rather than on 36 controls.
  local helpW, helpH = 30, 30
  local headH = helpH + 6
  local openHelp = ctx and ctx.openHelp
  local function columnHead(colX, colW, labelText, helpText)
    children[#children + 1] = {
      type = "label",
      x = x + colX, y = cursorY + math.floor((headH - 21) / 2),
      w = colW - helpW - 6,
      text = labelText,
      color = Palette.text,
      font = SMLSIZE
    }
    children[#children + 1] = {
      type = "button",
      x = x + colX + colW - helpW, y = cursorY + 3,
      w = helpW, h = helpH,
      text = "?",
      press = function()
        if type(openHelp) == "function" then openHelp(helpText, labelText) end
      end
    }
  end
  columnHead(modeX, modeW, pageText(i18n, "mode", "Mode"),
    pageText(i18n, "help_mode", "Auto: Roll, Pitch, Yaw and Collective go to center, Throttle to the failsafe throttle, AUX channels hold. Hold: the last good value. Set: the value beside it."))
  columnHead(valueX, valueW, pageText(i18n, "value", "Value"),
    pageText(i18n, "help_value", "The value a channel takes in Set mode, 875 to 2125 us in steps of 5 us; greyed in the other modes."))
  cursorY = cursorY + headH

  local labelYOffset = (Controls and Controls.labelY and Controls.labelY(0, rowH)) or math.floor((rowH - 21) / 2)
  local controlYOffset = (Controls and Controls.controlY and Controls.controlY(0, rowH)) or math.floor((rowH - 32) / 2)

  local modeOptions = {
    { label = pageText(i18n, "mode_auto", "Auto"), value = 0 },
    { label = pageText(i18n, "mode_hold", "Hold"), value = 1 },
    { label = pageText(i18n, "mode_set", "Set"), value = 2 }
  }

  local visit, token = ui.runtime, ui.runtime.readToken
  local function canEdit()
    return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
  end
  for i = 1, #ui.channels do
    local channelName = CHANNEL_NAMES[i]
    local chName = pageText(i18n, channelName.labelKey, channelName.labelFallback)
    local ch = ui.channels[i] or { mode = 0, value = 1500 }

    -- 1. Left Label
    children[#children + 1] = {
      type  = "label",
      x = x + leftMargin, y = cursorY + labelYOffset,
      w = titleW,
      text  = chName,
      color = Palette.text,
      font  = SMLSIZE
    }

    -- 2. Choice field for mode
    local values = {}
    local selectedIndex = 1
    for mIdx, opt in ipairs(modeOptions) do
      values[mIdx] = tostring(opt.label or "")
      if opt.value == ch.mode then
        selectedIndex = mIdx
      end
    end

    children[#children + 1] = {
      type  = "choice",
      x = x + modeX, y = cursorY + controlYOffset,
      w = modeW,
      title = chName,
      values = values,
      get = function()
        return selectedIndex
      end,
      set = function(nextIndex)
        if not canEdit() then return end
        local idx = tonumber(nextIndex) or selectedIndex
        if idx < 1 then idx = 1 end
        if idx > #modeOptions then idx = #modeOptions end
        local opt = modeOptions[idx]
        if opt and ch.mode ~= opt.value then
          ui.dirtyChannels[i] = true -- first: a value changed and not noted would be left out of the save
          ui.dirty = true
          ch.mode = opt.value
        end
        selectedIndex = idx
      end
    }

    -- 3. NumberEdit field for value, editable only while the mode is Set (2). Read on every pass,
    -- so a mode change greys or frees it without a rebuild (which would put the page back at its
    -- top and the rotary focus on its first control).
    children[#children + 1] = {
      type = "numberEdit",
      x = x + valueX, y = cursorY + controlYOffset,
      w = valueW,
      min = math.floor(875 / 5),
      max = math.ceil(2125 / 5),
      active = function()
        return ch.mode == 2
      end,
      get = function()
        local current = tonumber(ch.value) or 1500
        if current < 875 then current = 875 end
        if current > 2125 then current = 2125 end
        return math.floor(current / 5)
      end,
      set = function(val)
        if not canEdit() then return end
        local nextVal = (tonumber(val) or 300) * 5
        if nextVal < 875 then nextVal = 875 end
        if nextVal > 2125 then nextVal = 2125 end
        if ch.value ~= nextVal then
          ui.dirtyChannels[i] = true
          ui.dirty = true
          ch.value = nextVal
        end
      end,
      display = function(val)
        local shown = (tonumber(val) or 300) * 5
        return tostring(shown) .. "us"
      end
    }

    -- 4. Separator Line
    children[#children + 1] = {
      type   = "rectangle",
      x = x, y = cursorY + rowH,
      w = w, h = 1,
      color  = Palette.border, filled = true
    }

    cursorY = cursorY + rowH + 1
  end

  -- Always drawn, empty while nothing is unsaved: the function text follows ui.dirty on every pass.
  local unsavedText = pageText(i18n, "unsaved_changes", "Unsaved changes")
  children[#children + 1] = {
    type = "label",
    x = x + 16, y = cursorY + 10,
    text = function()
      return ui.dirty and unsavedText or ""
    end,
    color = Palette.accent,
    font = SMLSIZE
  }
end

function M.canSave()
  if not Reader then return false end
  return Reader.canSave(ui, RECORD)
end

function M.onSave()
  local ready, why = M.canSave()
  if not ready then return false, why or "loaded_data_missing" end
  local steps, sent = {}, ui.dirtyChannels
  for i, channel in ipairs(ui.channels) do
    if sent[i] then
      steps[#steps + 1] = Reader.step(ui, RECORD, "rxfail_config", { index = i - 1, mode = channel.mode, value = channel.value })
    end
  end
  if #steps == 0 then return true end -- nothing to write
  return Reader.save(ui, RECORD, { steps = steps, onSaved = function()
    if ui.dirtyChannels == sent then ui.dirtyChannels = {} end
  end })
end

function M.onReload()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/controls/failsafe/help.lua")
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
  ConfirmDialog = nil
  Reader = nil
  t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
  return ui.dirty == true
end

return M
