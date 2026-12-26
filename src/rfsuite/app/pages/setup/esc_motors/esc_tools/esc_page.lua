-- What every ESC page does alike: the safety warning, choosing the ESC on the four-way link, the read, the save and the
-- top of the page. A maker's page names its ESC and draws its rows (docs/reference/saving.md, ESC Configurator pages).
--
--   local M, ui = Esc.new({
--     id = "yge",                        -- its folder in escmfg/ and its name in the session
--     name = "YGE",                      -- in the heading; or a function of the menu, whose second answer true leaves the
--                                        -- ESC's own name out of it
--     api = "esc_parameters_yge",        -- tasks/msp/api/
--     config = { governor = 0, ... },    -- the values the page can change, with what stands for one the ESC does not send
--     details = function(bytes, record) return model, version, firmware end,   -- without it from escmfg/<id>/init.lua
--     shown = function(ui, record, bytes) end,          -- more to take from an accepted block; it only assigns
--     unpack = function(config, record) end,            -- values of `config` that are parts of a field of the block
--     write = function(data, record, ui) end,           -- the last word on the values of a write
--     readsBack = true,                  -- read again behind a save: the firmware refuses the next write until it was
--     fourWay = true,                    -- one of two ESCs has to be selected before it answers
--     limit = { origin = "yge", amps = function(record) end },  -- the ESC's own current limit, kept for the model:
--                                        -- amps, 0 for "has none", nil for "does not say"
--   })
--
-- The block of an ESC is written whole, so only what was read from this very ESC may go back to it. That is the reader's to
-- say (lib/settings_core/record_reader.lua); here the write asks it, and a page without an accepted block writes nothing.
local M = {}

local BASE = "app/pages/setup/esc_motors/esc_tools/"

local function loadModule(path)
  local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
  -- Not caught here: a pass that is stopped in the file is begun again, a file that is taken for missing is not.
  return type(chunk) == "function" and chunk() or nil
end

local function shared(path)
  return (_G.rfsuite.require or loadModule)(path)
end

local Palette = _G.rfsuite.palette or shared("ui/palette.lua")
local Common, Controls, Runtime, Reader, translate, ForwardProg = nil, nil, nil, nil, nil, nil

--- The texts of a page: `local pageText = Esc.pageT("setup_esc_motors")`, in the page's own file, as the packager looks there.
function M.pageT(pageId)
  return function(i18n, key, fallback)
    if not translate then
      Common = Common or loadModule("app/pages/settings/common.lua")
      translate = Common.pageT(pageId)
    end
    local text = translate(i18n, key, fallback)
    if text ~= nil and text ~= "" and text ~= key then return text end
    return fallback
  end
end

local pageText = M.pageT("setup_esc_motors")

local function seconds()
  return getTime() / 100
end

-- ---- the four-way link ------------------------------------------------------------------------------------------------------
-- The flight controller talks to one ESC at a time. The one chosen is let go first (100), then selected; it answers some
-- seconds later. A chain is a list of { seconds to wait, target to send }; its last entry sends nothing.
local LET_GO = 100

local function connectChain(target)
  return { { 0, LET_GO }, { 2.5, target }, { 5.0 } }
end

-- Behind a write the ESC has to start again to use it, and it is asked only then.
local function saveChain(target)
  return { { 1.0, LET_GO }, { 1.0, target }, { 0.5 }, timeout = 5, maxRetries = 1 }
end

-- `mine` holds the message back once it is not wanted any more; without it, it goes in any case.
local function selectEsc(queue, target, chain, mine, acknowledged, failed)
  ForwardProg = ForwardProg or loadModule("tasks/msp/api/4wif_esc_fwd_prog.lua")
  queue:add({
    command = ForwardProg.writeCommand,
    payload = ForwardProg.buildWritePayload({ target = target }),
    timeout = chain and chain.timeout,
    maxRetries = chain and chain.maxRetries,
    isWrite = true,
    simulatorResponse = {},
    sendIf = mine,
    processReply = acknowledged or function() end,
    errorHandler = failed or function() end,
  })
end

function M.new(maker)
  local page = {}
  local key = "setup_esc_motors_esc_tools_" .. maker.id
  -- What stands here outlives the page's close, as its module does; `runtime` is one visit, or one ESC chosen in it.
  local ui = { dirty = false, config = {}, currentSection = 1, loading = false, saving = false, progress = 0, runtime = nil }
  local CurrentLimit = nil

  local function redraw()
    local visit = ui.runtime
    if visit and visit.requestRebuild then visit.requestRebuild() end
  end

  --- A file of the maker's folder, loaded once a visit.
  function page.part(name)
    local parts = ui.runtime.parts or {}
    ui.runtime.parts = parts
    parts[name] = parts[name] or loadModule(BASE .. "escmfg/" .. maker.id .. "/" .. name .. ".lua")
    return parts[name]
  end

  local function details(bytes, record)
    if maker.details then return maker.details(bytes, record) end
    local Init = page.part("init")
    return Init.getEscModel(bytes), Init.getEscVersion(bytes), Init.getEscFirmware(bytes)
  end

  local spec = {
    key = key,
    pageId = key,
    reads = { { api = maker.api, timeout = 15, retryOnErrorReply = maker.readsBack } },
    apply = function(_, records, _, _, message)
      local record, visit = records[maker.api], ui.runtime
      local model, version, firmware = details(message.buf, record)
      ui.escModel, ui.escVersion, ui.escFirmware = model, version, firmware
      ui.parsedCache = record
      if maker.shown then maker.shown(ui, record, message.buf) end
      if maker.limit then visit.limitRead = { record = record, message = message, observation = visit.observation, tries = 0 } end
      return record
    end,
    show = function(_, record)
      for name, value in pairs(maker.config) do
        if record[name] ~= nil then value = record[name] end
        ui.config[name] = value
      end
      if maker.unpack then maker.unpack(ui.config, record) end
    end,
  }

  -- ---- the ESC's own current limit ------------------------------------------------------------------------------------------
  -- The model's file is compared with what it held as the ESC was asked (esc_current_limit.lua), so that is taken in the pass
  -- of the question; the file is written in a pass behind the answer. On the four-way link only for the ESC that was selected
  -- on this link.
  local function observe()
    local visit = ui.runtime
    local pending = maker.limit and visit.readPending
    if not pending or visit.observed == pending then return end
    CurrentLimit = CurrentLimit or loadModule(BASE .. "esc_current_limit.lua")
    local link, on = Runtime.getState().link, visit.selectedOn
    visit.observation = (not maker.fourWay or on ~= nil and on.link == link and on.id == link.id)
      and CurrentLimit.captureRead(_G.rfsuite.session, Runtime)
    -- Last: stopped before, it is taken in the next pass.
    visit.observed = pending
  end

  local function keepLimit()
    local visit = ui.runtime
    local read = visit.limitRead
    if not read then return end
    -- Not for ever, where writing the file is more than one pass can do.
    read.tries = read.tries + 1
    if read.tries <= 2 then
      CurrentLimit = CurrentLimit or loadModule(BASE .. "esc_current_limit.lua")
      local amps, session = maker.limit.amps(read.record), _G.rfsuite.session
      if amps and amps > 0 then CurrentLimit.remember(session, amps, maker.limit.origin, read.observation, read.message)
      elseif amps then CurrentLimit.forget(session, maker.limit.origin, read.observation, read.message) end
    end
    visit.limitRead = nil
  end

  -- ---- choosing the ESC ------------------------------------------------------------------------------------------------------
  -- Whether the selection was acknowledged on the link and by the flight controller it was sent to.
  local function acknowledgedOn(message)
    local state = Runtime.getState()
    local link, visit, session = state.link, state.pageVisit, _G.rfsuite.session
    if link and link.id and link.up and link.cleaned and state.lastConnected and state.lastArmed ~= true and visit
      and state.values and state.values.mcuId == link.id and session.mcu_id == link.id
      and message.__pageVisit == visit and message.__for == visit.link and message.__queuedOn == link then
      return { link = link, id = link.id }
    end
  end

  local function startChain(steps, done, failed)
    ui.runtime.selectedOn = nil
    ui.runtime.chain = { steps = steps, step = 1, at = seconds(), done = done, failed = failed }
  end

  -- Once a pass. That it is asked is noted after it is queued: stopped in between, it is not sent, and the next pass asks again.
  -- An answer puts the next step in the place of its own, so a handler that comes again finds nothing of its own to do.
  local function advanceChain()
    local visit = ui.runtime
    if maker.fourWay and not (visit.chain or visit.selected or visit.notSelected) then
      startChain(connectChain(ui.escTarget), function() visit.selected = true end, function() visit.notSelected = true end)
    end
    local chain = visit.chain
    if not chain or chain.asked or seconds() - chain.at < chain.steps[chain.step][1] then return end
    local target = chain.steps[chain.step][2]
    if not target then
      chain.done()
      visit.chain = nil
      redraw()
      return
    end
    local queue = Runtime.getState().queue
    if not queue then return end
    local asked = {}
    local function mine() return ui.runtime == visit and visit.chain == chain and chain.asked == asked end
    selectEsc(queue, target, chain.steps, mine, function(message)
      if not mine() then return end
      if target ~= LET_GO then visit.selectedOn = acknowledgedOn(message) end
      visit.chain = { steps = chain.steps, step = chain.step + 1, at = seconds(), done = chain.done, failed = chain.failed }
    end, function()
      if not mine() then return end
      chain.failed()
      visit.chain = nil
      redraw()
    end)
    chain.asked = asked
  end

  -- ---- how many ESCs there are ---------------------------------------------------------------------------------------------
  -- Asked once a session. Unknown, the page offers both.
  local function askMotorCount()
    local MotorConfig, visit = loadModule("tasks/msp/api/motor_config.lua"), ui.runtime
    local queue = Runtime.getState().queue
    if not MotorConfig or not queue then return end
    queue:add({
      command = MotorConfig.command,
      isWrite = false,
      simulatorResponse = { 10, 10, 10, 5, 0, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 },
      processReply = function(_, buf)
        if ui.runtime ~= visit then return end
        local count = tonumber((MotorConfig.parse(buf) or {}).motor_count_blheli) or 0
        if count > 0 then
          ui.motorCount = count
          _G.rfsuite.session.esc4WayMotorCount = count
          redraw()
        elseif (buf == nil or #buf == 0) and (ui.motorCountRetries or 0) < 3 then
          ui.motorCountRetries = (ui.motorCountRetries or 0) + 1
          visit.motorCountAt = seconds() + 0.5
        end
      end,
      errorHandler = function() end,
    })
  end

  -- ---- a visit -----------------------------------------------------------------------------------------------------------------
  -- The page has been opened, another ESC chosen, or the four-way link is to be set up anew. A new `runtime` ends everything
  -- the one before had asked: an answer does not say which ESC it came from, so one to an old question counts for nobody.
  -- What is wanted is noted in `ui.beginning` before anything of it is done. Stopped at any place, it is done again from the
  -- start by whatever the page is asked next (open), so nothing is shown or written that belongs to the ESC before.
  local function begin()
    local wanted, before = ui.beginning, ui.runtime
    ui.dirty, ui.saving, ui.loading, ui.progress = false, false, false, 0
    ui.parsedCache, ui.escModel, ui.escVersion, ui.escFirmware = nil, nil, nil, nil
    _G.rfsuite.session[key] = nil
    if wanted.warn then
      ui.motorCount = _G.rfsuite.session.esc4WayMotorCount
      ui.notice = {
        title = pageText(nil, "safety_warning_title", "Safety Warning"),
        message = pageText(nil, "remove_blades_warning", "Please remove main and tail blades before configuring the ESC!")
      }
    end
    ui.escTarget = wanted.target or ui.escTarget or 0
    ui.runtime = { requestRebuild = before and before.requestRebuild, openHelp = before and before.openHelp,
      parts = before and before.parts, motorCountAt = maker.fourWay and wanted.warn and not ui.motorCount and seconds() or nil }
    ui.beginning = nil
  end

  -- What a visit owes from its first pass on; page.wakeup goes on with it.
  local function proceed()
    local visit = ui.runtime
    if visit.motorCountAt and seconds() >= visit.motorCountAt then
      askMotorCount()
      visit.motorCountAt = nil
    end
    advanceChain()
  end

  local function restart(wanted)
    ui.beginning = wanted
    begin()
    proceed()
    if not maker.fourWay then
      Reader.read(ui, spec, false)
      observe()
    end
    redraw()
  end

  local function open()
    Common = Common or loadModule("app/pages/settings/common.lua")
    Controls = Controls or loadModule("ui/controls.lua")
    Runtime = Runtime or shared("tasks/msp/runtime.lua")
    Reader = Reader or shared("lib/settings_core/record_reader.lua")
    if ui.beginning or not ui.runtime then restart(ui.beginning or { warn = true }) end
  end

  function page.wakeup(ctx)
    open()
    local visit = ui.runtime
    visit.requestRebuild = ctx and ctx.requestRebuild or nil
    proceed()
    -- Stopped as it was pressed, before anything was handed over, or behind the end of the write: nobody else says so then.
    if ui.saving and not visit.chain and not Runtime.pageWrite() then
      local message = visit.write
      ui.saving, ui.notice = false, { notSaved = message and (message.__sentAt or message.__sendStarted) and "write_unconfirmed" or "write_not_sent" }
      redraw()
    end
    if ui.saving or visit.chain or (maker.fourWay and not visit.selected) then return end
    Reader.wakeup(ui, spec, visit.requestRebuild)
    observe()
    keepLimit()
  end

  local function shownName(menu)
    if type(maker.name) == "function" then return maker.name(menu) end
    return maker.name
  end

  -- docs/reference/page-states.md. The warning comes first; the page reads behind it.
  function page.getViewState(requestRebuild, _, menu)
    open()
    local visit, notice = ui.runtime, ui.notice
    visit.requestRebuild = requestRebuild
    if notice then
      local function read()
        ui.notice = nil
        redraw()
      end
      if notice.notSaved then return "notSaved", notice.notSaved, nil, read end
      return "notice", notice.title, notice.message, read
    end
    if ui.saving then return "saving", ui.progress / 100, "@i18n(app.pages.setup_esc_motors.saving_data)@" end
    local heading = string.format("@i18n(app.pages.setup_esc_motors.configurator_title)@", (shownName(menu)))
    if visit.notSelected then return "failed", nil, heading end
    if maker.fourWay and not visit.selected then return "loading", 0, "@i18n(app.pages.setup_esc_motors.loading_data)@" end
    return Reader.view(ui, spec, requestRebuild, "@i18n(app.pages.setup_esc_motors.loading_data)@", heading)
  end

  function page.getHeaderActions()
    -- `help` is named and not left to the header's registry, which is there only from the first `?` of a session on.
    return { help = true, save = true, reload = true, menu = true }
  end

  function page.onReload()
    ui.runtime.limitRead = nil -- what it asks for now is the newer answer
    if not maker.fourWay then
      Reader.reload(ui, spec)
      observe()
    elseif not (ui.runtime.readPending or ui.runtime.chain and ui.runtime.chain.asked) then -- not twice while it is asked
      restart({})
    end
    return true
  end

  -- ---- the save ----------------------------------------------------------------------------------------------------------------
  -- One write, without the EEPROM behind it: the ESC keeps its own settings. It goes out once the flight controller has said
  -- again who it is (tasks/msp/page_identity.lua), also where the page is left meanwhile.
  local function write()
    local visit, record = ui.runtime, ui.parsedCache
    local state = Runtime.getState()
    if ui.saving or not record then return false, "read_required" end
    if state.lastConnected ~= true or not state.link or state.link.up ~= true then return false, "write_not_sent" end
    if not Reader.canSave(ui, spec) then return false, "read_required" end
    -- A block that ended before its own length (OpenYGE names it) is shown as far as it goes. Written back, what is missing
    -- would go to the ESC as zeros.
    if record._complete == false then return false, "read_required" end
    local data = {}
    for name, value in pairs(record) do data[name] = value end
    for name, value in pairs(ui.config) do data[name] = value end
    if maker.write then maker.write(data, record, ui) end
    local api = Reader.api(ui, maker.api)
    local payload = api.buildWritePayload(data)
    if not payload or (api.payloadLength and #payload ~= api.payloadLength) then return false, "invalid_payload" end
    local identity, pageVisit = Runtime.pageIdentity(), state.pageVisit
    if not identity or not pageVisit then return false, "read_required" end

    -- By this very save: what one before it has left in the queue, or an answer that is handed in twice, is not taken for it.
    local message
    local function mine() return ui.runtime == visit and visit.write == message end
    local function saved()
      if maker.readsBack or maker.fourWay then
        -- Retired, so that a change made while it is read again stands on the new block and not on this one.
        Runtime.retireRecord(key)
        Reader.stored(ui)
      else _G.rfsuite.session[key] = record end -- what the ESC holds now is on the page: nothing to read again
      ui.saving = false
    end
    message = {
      command = api.writeCommand,
      timeout = 5,
      maxRetries = 1,
      payload = payload,
      isWrite = true,
      processReply = function()
        if not mine() then return end
        ui.dirty = false
        if maker.fourWay then
          startChain(saveChain(ui.escTarget), saved, function()
            -- The block was taken, but the ESC is not selected any more: nothing can be read from it or written to it.
            visit.selected, visit.notSelected = nil, true
            ui.saving, ui.notice = false, { notSaved = "write_unconfirmed" }
          end)
        else saved() end
        redraw()
      end,
      errorHandler = function(_, reason)
        if not mine() then return end
        ui.saving, ui.notice = false, { notSaved = reason }
        redraw()
      end,
    }
    visit.write = nil
    -- For the header's Save (ui/home.lua, saveHeld): behind the write's answer a 4-way ESC is let go, selected and read again.
    pageVisit.saves = function() return ui.runtime == visit and ui.saving == true end
    ui.saving = true
    visit.write = message -- in this order: page.wakeup ends a save that was stopped from here on, and says how far it came
    -- What the reader has just vouched for is on this link: the record stands for the flight controller that is on it now.
    local taken, why = identity.queueVerifiedPageWrite({ visit = pageVisit, link = state.link, id = state.link.id, readSerial = pageVisit.readSerial }, message, function() return mine() and ui.saving end)
    if not taken then
      ui.saving = false
      -- The block is this ESC's, as the reader has said; what is missing is a flight controller that has said who it is.
      return false, why == "read_required" and "write_not_sent" or why
    end
    redraw()
    return true
  end

  function page.onSave(ctx)
    open()
    local ok, why = write()
    if ok then return true end
    local i18n = ctx and ctx.i18n
    if why == "read_required" then return false, pageText(i18n, "save_error_not_read", "Read the ESC before saving.") end
    if why == "invalid_payload" then
      return false, pageText(i18n, "save_error_invalid_payload", "ESC data could not be built. Re-read the ESC before saving.")
    end
    return false, why or "write_failed"
  end

  -- Asked before the page is left (ui/home.lua): true while a change here is not saved.
  function page.hasUnsavedChanges()
    return ui.dirty == true
  end

  function page.onClose()
    -- An ESC that stays selected does not hear the receiver.
    local queue = maker.fourWay and Runtime and Runtime.getState().queue
    if queue then selectEsc(queue, LET_GO) end
    -- The module stays loaded: what the ESC has said must not be there for the next visit.
    ui.runtime, ui.beginning, ui.notice, ui.escTarget, ui.motorCount = nil, nil, nil, nil, nil
    ui.dirty, ui.saving, ui.loading = false, false, false
    ui.parsedCache, ui.escModel, ui.escVersion, ui.escFirmware = nil, nil, nil, nil
    for name in pairs(ui.config) do ui.config[name] = nil end
    if _G.rfsuite.session then _G.rfsuite.session[key] = nil end
    Common, Controls, Runtime, Reader, translate, CurrentLimit, ForwardProg = nil, nil, nil, nil, nil, nil, nil
  end

  -- ---- drawing -----------------------------------------------------------------------------------------------------------------
  --- The top of every ESC page: the heading, the ESC's version, the choice of the ESC on the four-way link and of the section.
  -- `sections` are the names; `opts.summary` a line in place of the version, `opts.targetHelp` the text behind `?`.
  -- Returns the controls and where the rows begin.
  function page.head(ctx, sections, opts)
    opts = opts or {}
    local children, x, y, w, i18n = ctx.children, ctx.x, ctx.y, ctx.w, ctx.i18n
    ui.runtime.openHelp = ctx.openHelp
    local name, plain = shownName(ctx.menu)
    local title = string.format(pageText(i18n, "configurator_title", "%s Configurator"), name)
    local model = not plain and ui.escModel or ""
    if model ~= "" and model ~= title then
      title = string.find(string.lower(model), string.lower(title), 1, true) and model or title .. " - " .. model
    end
    Controls.appendStaticSectionHeader(children, x, y, w, title)
    y = y + (Controls.STATIC_SECTION_H or 50)
    if opts.summary then
      children[#children + 1] = { type = "label", x = x, y = y, text = opts.summary, color = Palette.text, font = SMLSIZE }
      y = y + 18
    else
      y = y + Controls.appendEscSubheader(children, x, y, w, ui.escFirmware, ui.escVersion)
    end

    if maker.fourWay and (ui.motorCount == nil or ui.motorCount >= 2) then
      local label = pageText(i18n, "esc_target", "ESC Target")
      y = y + Controls.appendComboSelect(children, x, y, w, label, { { value = 0, label = "ESC 1" }, { value = 1, label = "ESC 2" } },
        ui.escTarget, function(target)
          if ui.escTarget ~= target then restart({ warn = true, target = target }) end
        end, opts.targetHelp and page.help(opts.targetHelp, label))
    end

    local options = {}
    for i, section in ipairs(sections) do options[i] = { value = i, label = section } end
    y = y + Controls.appendComboSelect(children, x, y, w, pageText(i18n, "esc_section", "Section"), options, ui.currentSection, function(section)
      ui.currentSection = section
      redraw()
    end)
    return Controls, y
  end

  --- The `?` of a row.
  function page.help(text, title)
    return { helpText = text, helpTitle = title, onHelp = page.showHelp }
  end

  function page.showHelp(text, title)
    local openHelp = ui.runtime and ui.runtime.openHelp
    if type(openHelp) == "function" and type(text) == "string" and text ~= "" then openHelp(text, title) end
  end

  --- The line behind the last row. It reads the flag itself, so that a change does not have to draw the page anew.
  function page.foot(ctx, y)
    local unsaved = pageText(ctx.i18n, "unsaved_changes", "Unsaved changes")
    ctx.children[#ctx.children + 1] = {
      type = "label",
      x = ctx.x + 16, y = y + 10,
      text = function() return ui.dirty and unsaved or "" end,
      color = Palette.accent,
      font = SMLSIZE
    }
  end

  return page, ui
end

return M
