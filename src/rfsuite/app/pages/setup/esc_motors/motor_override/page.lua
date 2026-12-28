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
local Reader = nil
local Common = nil
local ConfirmDialog = nil
local t = nil

--- How often the override is written again while the page holds a motor.
---
--- The flight controller drops every override MOTOR_OVERRIDE_TIMEOUT after the last write
--- (src/main/flight/motors.c, one second), so the value has to be repeated or the motor stops
--- by itself. Four times inside that window, which is what the Configurator sends.
local REFRESH_INTERVAL = 0.25

--- How long a write that has neither answered nor failed blocks the next one: one that waits in
--- the queue behind another request.
---
--- The same second, and for the same reason: past it the override has lapsed at the far end
--- anyway, so there is nothing left to protect by waiting. Below it the page sends one write
--- at a time, which is what keeps the queue from growing on a link slower than the refresh.
local WRITE_GIVE_UP = 1.0

--- After so long without a value the flight controller has let go. The second above, and less by what the radio's
--- clock, which counts in hundredths, can hide of it.
local LAPSE = WRITE_GIVE_UP - 0.015

--- How long a write that went out waits for its answer, in seconds.
---
--- After an unanswered one the queue keeps the command quiet for as long again, so the next value,
--- a zero above all, goes out well inside the second of the flight controller.
local ANSWER_TIMEOUT = 0.3

--- How long a throttle above zero is held while no answer arrives, not even a late one.
---
--- Lost requests cannot be told from lost answers. Where the requests are lost the flight controller has let
--- go, and the next one that arrives would start the motor again. Longer than the second above, so that a link
--- like one measured on a radio, where single answers took up to 1.5 seconds, does not stop a motor.
local SILENCE_GIVE_UP = 2.0

--- How often a release is sent again without an answer. Nothing refreshes it once the override is
--- off or the page is left. The value of a running override is not sent again: the next refresh
--- carries the one that is wanted by then.
local RELEASE_REPEATS = 3

--- After so many values in a row without an answer each further one is repeated once after all. The
--- queue takes a request that was repeated in vain for a doubt about who is on the link, and has
--- the flight controller asked: another one behind the same receiver must not get the value.
local UNANSWERED_IN_A_ROW = 4

--- Only the forward half of the range is offered. MOTOR_OVERRIDE_MIN is -1000 and drives the
--- motor backwards, which is not part of any setup procedure and not something to put one turn
--- of a wheel away from zero.
local MAX_PERCENT = 100

local function nowSeconds()
  if getTime then
    local ok, value = pcall(getTime)
    if ok and type(value) == "number" then
      return value / 100
    end
  end
  if os and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

local ui = {
  loading = false,
  progress = 0,
  inOverride = false,
  motorCount = 0,
  selected = 0, -- 0-based, as the wire numbers motors
  percent = {}, -- [motorIndex] = 0..MAX_PERCENT
  writeInFlight = false,
  lastWriteAt = 0,
  runtime = {}
}

local function getSession()
  local root = _G and _G.rfsuite
  return root and root.session or nil
end

local function ensureDeps()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not Controls then Controls = loadModule("ui/controls.lua") end
  if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
  if not ConfirmDialog then ConfirmDialog = loadModule("ui/confirm_dialog.lua") end
  if not t then t = Common and Common.pageT("setup_esc_motors") or nil end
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

-- Through the global lib/log.lua publishes, as app/pages/lib/live_override.lua does: no second copy of the logger.
local function log(level, fmt, ...)
  local Log = _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then Log.emitf("motor_override", level, fmt, ...) end
end

--- How many motors to offer. A board that answers 0 has no motor outputs configured; the page
--- still shows the first one rather than a dead end, and the flight controller ignores an
--- override for a motor it does not have.
local function effectiveMotorCount()
  local count = tonumber(ui.motorCount) or 0
  if count < 1 then count = 1 end
  if count > 4 then count = 4 end
  return count
end

local function percentToValue(percent)
  local p = tonumber(percent) or 0
  if p < 0 then p = 0 end
  if p > MAX_PERCENT then p = MAX_PERCENT end
  return math.floor(p * Reader.api(ui, "motor_override").OVERRIDE_MAX / 100)
end

local function writeOverride(index, percent, release)
  local runtime, identity = ui.runtime, ui.runtime.overrideIdentity
  if not identity then return false end
  local gate, api = Reader.runtime().pageIdentity(), Reader.api(ui, "motor_override")
  local function current()
    return ui.runtime == runtime and runtime.overrideIdentity == identity and ui.inOverride
      and gate.pageIdentityCurrent(identity)
  end
  if not release and not current() then return false end
  local ticket = {}
  local function payload(value) return api.buildWritePayload({ index = index, value = percentToValue(value) }) end
  -- Asked as the write goes out, also the second time: it carries the value of that moment, not the one
  -- it was queued with. Bytes the radio has not taken yet cannot be changed any more. They are dropped
  -- once the pilot is at zero, and not for any other change: a write stands half sent between two passes,
  -- and while the throttle is turned none would get through. The next refresh carries the new value.
  -- One assignment, so that a stop at the instruction limit leaves no half of it.
  local function refreshed(msg)
    if not current() then return false end
    local was, wanted = msg.payload, payload(ui.percent[index])
    -- Nothing went out for the second after which the flight controller lets go: a dialog stood over the tool,
    -- or another request was in front. The motor has stopped, and it is the pilot who starts it again. The same
    -- where no answer arrived for so long that it may have stopped. Asked in front of the bytes below: the rest
    -- of a value half sent before the dialog would start it as well.
    local common, now = Reader.runtime().getState().queue.common, nowSeconds()
    -- An answer behind its ANSWER_TIMEOUT ends the next value, if the send of that has begun. Otherwise the
    -- transport drops it and only notes when it came.
    local heard = math.max(runtime.askedAt or now, common.lateReplyAt(api.writeCommand) or 0)
    -- By the transport, which knows when a value has left whole: the rest of one that stood half sent under a dialog
    -- is held against the value before it, and one that was dropped does not count.
    local unsent, silent = now - math.max(runtime.runsAt or now, common.writtenAt(api.writeCommand) or 0), now - heard
    if wanted[2] + wanted[3] > 0 and (unsent >= LAPSE or silent >= SILENCE_GIVE_UP) then
      ui.percent[index] = 0
      wanted = payload(0)
      if type(runtime.requestRebuild) == "function" then runtime.requestRebuild() end
      local lapsed = unsent >= LAPSE
      log("warn", "%s for %.1f s: motor %d back to 0 %%", lapsed and "nothing sent" or "no answer", lapsed and unsent or silent, index + 1)
    end
    local turns = wanted[2] + wanted[3] > 0
    if msg.__sendStarted and common.txPending() then return turns or was[2] + was[3] == 0 end
    -- Counted from the first value above zero behind an answer: at zero there is nothing to stop, and a pilot
    -- who turns up again has the whole time.
    msg.payload, runtime.askedAt = wanted, turns and (runtime.askedAt or now) or nil
    return true
  end
  local function settle(_, reason)
    if ui.runtime ~= runtime then return end
    -- A write that was dropped says nothing about whether there are answers.
    if not release and reason ~= "withheld" then
      runtime.unanswered = reason == "max_retries" and (runtime.unanswered or 0) + 1 or 0
    end
    if runtime.writeTicket == ticket then ui.writeInFlight = false end
  end
  local repeats = (runtime.unanswered or 0) >= UNANSWERED_IN_A_ROW and 1 or 0
  if release then repeats = RELEASE_REPEATS end

  -- Before the write is queued: stopped in between by the instruction limit, the release still knows of it.
  ui.lastWriteAt = nowSeconds()
  -- A zero is owed to the flight controller that got the value, also where its link has just been lost.
  local queued = (release and gate.queueSessionRelease or gate.queueSessionWrite)(identity, {
    command = api.writeCommand,
    payload = payload(percent),
    isWrite = true,
    timeout = ANSWER_TIMEOUT,
    maxRetries = repeats,
    sendIf = not release and refreshed or nil,
    -- A late answer to the value before ends this one as well, also while the radio has not taken it.
    dropLeftoverOnComplete = not release,
    processReply = function()
      if not release and ui.runtime == runtime then runtime.askedAt = nil end
      settle()
    end,
    errorHandler = settle
  })
  if not queued then return false end
  runtime.writeTicket = ticket

  ui.writeInFlight = true
  return true
end

--- Put the motor of the override back to zero, whatever the page currently shows. If the queue is
--- gone the write cannot be made -- and then nothing can reach the board either, so the override
--- lapses on its own within the second.
---
--- Only this motor: it cannot be changed while the override is on, and the flight controller has one
--- deadline for all motors (motorOverrideTimeout). A zero for another motor would move it on, and this
--- one would go on turning should its own zero be lost. Twice: a late answer to the value before can be
--- taken for that of the first zero, which is then not repeated although it may be lost. And none at all
--- before the first value went into the queue: it would only move the deadline on for the motor before.
local function releaseMotor()
  ui.percent[ui.selected] = 0
  if ui.lastWriteAt == 0 then return end
  writeOverride(ui.selected, 0, true)
  writeOverride(ui.selected, 0, true)
  ui.writeInFlight = false
  ui.releasedAt = nowSeconds()
end

local function stopOverride()
  ui.runtime.admission = nil
  if not ui.inOverride then return end
  -- Off only behind the zeros: stopped before by the instruction limit, the page goes on refreshing
  -- the zero, and the switch still says that the motor is held.
  releaseMotor()
  ui.inOverride = false
  ui.runtime.overrideIdentity = nil
  log("info", "override off, motor %d released", ui.selected + 1)
end

-- How many motors this board has, and what it is overriding right now. Normally nothing, and a value that is not nothing is
-- worth showing rather than replacing silently. Neither is guessed: without both replies no motor is offered.
local RECORD = {
  pageId = "setup_motor_override",
  live = true,
  reads = { { api = "status" }, { api = "motor_override" } },
  show = function(ui, record)
    ui.motorCount = record.count
    if ui.selected >= effectiveMotorCount() then ui.selected = 0 end
    ui.percent = record.percent
    ui.runtime.signature = getSession().signature
  end,
  apply = function(ui, records)
    local percent = {}
    for i = 0, 3 do
      local value = math.max(0, records.motor_override["motor_" .. (i + 1)] or 0)
      percent[i] = math.floor(value * 100 / Reader.api(ui, "motor_override").OVERRIDE_MAX)
    end
    return { count = records.status.motor_count, percent = percent }
  end
}

-- `ticket`: the read a control was drawn for.
local function ownsControls(ticket)
  local session = getSession()
  return Reader ~= nil and Reader.canEdit(ui, RECORD, ui.runtime, ticket) and Reader.runtime().getState().lastConnected ~= false
    and session ~= nil and session.signature == ui.runtime.signature
end

--- The switch. On: a dialog stands in front of a motor that is about to turn. Off: with the tap itself, and
--- not refused where another change would be: neither a lost link nor a new read is a reason to keep a motor.
local function requestOverride(i18n, enabled, ticket)
  if not enabled then
    stopOverride()
    if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
    return
  end
  if not ConfirmDialog or not ownsControls(ticket) then return end

  local dialogTicket = {}
  ui.runtime.dialogTicket = dialogTicket
  ConfirmDialog.show({
    title = pageText(i18n, "motor_override_enable", "Enable motor override"),
    -- One literal, not a concatenation -- see the note in help.lua. The precompiler takes the
    -- fallback out of the call, and a `..` chain is not a string it can read (#284).
    message = pageText(i18n, "motor_override_enable_msg", "The flight controller drives the motor directly. Remove the blades, secure the craft and stand clear."),
    onConfirm = function()
      if not ownsControls(ticket) or ui.runtime.dialogTicket ~= dialogTicket then return end
      ui.runtime.dialogTicket = nil
      local gate = Reader.runtime().pageIdentity()
      local identity = gate.captureLiveIdentity()
      if not identity then return end
      local admission = {}
      ui.runtime.admission = admission
      local function current()
        return ownsControls(ticket) and ui.runtime.admission == admission
      end
      local function refused()
        if not current() then return end
        ui.runtime.admission = nil
        if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
      end
      local accepted = gate.admitPageIdentity(identity, function()
        if not current() then return end
        ui.runtime.admission = nil
        ui.runtime.overrideIdentity = identity
        for i = 0, effectiveMotorCount() - 1 do ui.percent[i] = 0 end
        ui.writeInFlight = false
        ui.lastWriteAt = 0
        -- The first value must not go out behind a gap either.
        ui.runtime.runsAt, ui.runtime.askedAt = nowSeconds(), nil
        ui.inOverride = true
        log("info", "override on, motor %d", ui.selected + 1)
        if type(ui.runtime.requestRebuild) == "function" then ui.runtime.requestRebuild() end
      end, refused)
      if not accepted then refused() end
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end,
    onCancel = function()
      if not ownsControls(ticket) or ui.runtime.dialogTicket ~= dialogTicket then return end
      ui.runtime.dialogTicket = nil
      -- The switch draws itself in the new position the moment it is touched, so a cancel has
      -- to put the page back rather than only leaving the state alone.
      if type(ui.runtime.requestRebuild) == "function" then
        ui.runtime.requestRebuild()
      end
    end
  })
end

function M.wakeup(ctx)
  ensureDeps()
  if not Reader then return end
  Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
  local visit, session = ui.runtime, getSession()
  if visit.readPending or not visit.readComplete then return end

  -- A link that has gone takes the override with it: nothing can be written any more, so the
  -- deadline on the board ends it, and the switch on screen must not go on claiming otherwise.
  local changed = visit.signature ~= (session and session.signature)
  if changed or ui.inOverride and not Reader.runtime().pageIdentity().pageIdentityCurrent(visit.overrideIdentity) then
    ui.inOverride = false
    visit.admission, visit.overrideIdentity = nil, nil
    Reader.read(ui, RECORD, false)
    return
  end
  if not ui.inOverride then return end

  local now = nowSeconds()
  if ui.writeInFlight and (now - ui.lastWriteAt) < WRITE_GIVE_UP then return end
  if (now - ui.lastWriteAt) < REFRESH_INTERVAL then return end
  -- Switched on again right behind a release, maybe for another motor: not before the flight controller has
  -- let go of the last one. Were its zeros lost, a write for this one would keep it turning.
  if ui.releasedAt and (now - ui.releasedAt) < WRITE_GIVE_UP + REFRESH_INTERVAL then return end

  writeOverride(ui.selected, ui.percent[ui.selected] or 0)
end

function M.getHeaderActions()
  return {
    reload = true,
    help = true,
    menu = true
  }
end

function M.getViewState(requestRebuild, i18n)
  ensureDeps()
  if not Reader then return "loading", 0 end
  return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_motor_override", "Reading motor override..."),
    pageText(i18n, "title_motor_override", "Motor Override"))
end

function M.build(ctx)

  local children = ctx.children
  local x = ctx.x
  local y = ctx.y
  local w = ctx.w
  local h = ctx.h
  local i18n = ctx.i18n

  local title = pageText(i18n, "title_motor_override", "Motor Override")

  if ui.inOverride then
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

  children[#children + 1] = {
    type = "label",
    x = x, y = cursorY,
    w = w,
    text = pageText(i18n, "motor_override_note",
      "Blades off and the craft secured. The motor turns as soon as the throttle leaves zero."),
    color = Palette.text,
    font = SMLSIZE
  }
  cursorY = cursorY + (Controls.LABEL_H or 20) + 8

  local motorCount = effectiveMotorCount()
  local ticket = ui.runtime.readToken

  -- No row has a `?`: it opens a window of the radio's own, which stops the tool, and with it the motor. The help
  -- of the header is a page of the suite.

  -- The motor is chosen before the override is enabled. Changing it under an active override
  -- would leave the motor that is turning with nothing to refresh it: it would stop, but a
  -- second later and without the page ever having said so.
  if motorCount > 1 then
    local options = {}
    for i = 1, motorCount do
      options[#options + 1] = {
        label = pageText(i18n, "motor", "Motor") .. " " .. i,
        value = i - 1
      }
    end

    cursorY = cursorY + Controls.appendComboSelect(children, x, cursorY, w,
      pageText(i18n, "motor", "Motor"),
      options,
      ui.selected,
      function(value)
        if not ownsControls(ticket) or ui.inOverride then return end
        if ui.selected ~= value then
          ui.selected = value
          if type(ui.runtime.requestRebuild) == "function" then
            ui.runtime.requestRebuild()
          end
        end
      end,
      {
        active = function() return not ui.inOverride end
      }
    )
  end

  cursorY = cursorY + Controls.appendRadioSwitch(children, x, cursorY, w,
    pageText(i18n, "motor_override_enable", "Enable motor override"),
    function() return ui.inOverride end,
    function(enabled)
      requestOverride(i18n, enabled, ticket)
    end
  )

  cursorY = cursorY + Controls.appendNumberField(children, x, cursorY, w,
    pageText(i18n, "motor_override_throttle", "Throttle"),
    {
      min = 0,
      max = MAX_PERCENT,
      step = 1,
      suffix = "%",
      active = function() return ui.inOverride end,
      get = function() return ui.percent[ui.selected] or 0 end,
      set = function(value)
        if not ownsControls(ticket) or not ui.inOverride then return end
        -- Recorded here and sent by the refresh that is running anyway. A write per wheel
        -- click would queue faster than the wire drains.
        ui.percent[ui.selected] = value
      end
    }
  )
end

--- Reads the board again. A running override is ended first, as on leaving the page: the read
--- replaces the motor list it was chosen from.
function M.onReload()
  if ui.runtime.readPending then return false end
  stopOverride()
  Reader.reload(ui, RECORD)
  return true
end

function M.onHelp(ctx)
  local help = loadModule("app/pages/setup/esc_motors/motor_override/help.lua")
  if type(help) == "function" then
    return help(ctx)
  end
  return { title = "Help", message = "No help available" }
end

function M.allowMemAutoRefresh()
  return true
end

--- Every route off this page ends here: back, a page switch, the tool closing, and the module
--- being evicted from the page cache. What it cannot cover -- the script being killed, the
--- link dropping, a crash -- is covered by the flight controller instead, which forgets an
--- override one second after the last write.
function M.onClose()
  if Reader then stopOverride() end

  ui.loading = false
  ui.percent = {}
  ui.motorCount = 0
  ui.selected = 0
  ui.writeInFlight = false
  ui.runtime = {}

  Controls = nil
  Common = nil
  ConfirmDialog = nil
  Reader = nil
  t = nil
end

return M
