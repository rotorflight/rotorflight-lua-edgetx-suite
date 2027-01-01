-- Exercise the motor override page's actual callbacks without a flight controller.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label) end
end

local messages, controls, dialog = {}, {}, nil
local queue = {add = function(_, message) messages[#messages + 1] = message end,
  common = {txPending = function() return false end, lateReplyAt = function() end, writtenAt = function() end}}
local state = {queue = queue, lastConnected = true}
-- A `?` of a row opens a window of the radio's own (ui/controls.lua, showHelpAlert), which stops the tool: the flight controller lets
-- go of a motor that turns. The texts stand in the help of the header.
local rows, rowHelps = 0, 0
local function helps(opts)
  rows = rows + 1
  if opts and opts.helpText then rowHelps = rowHelps + 1 end
end
local modules = {
  ["app/pages/settings/common.lua"] = {pageT = function() return function(_, _, fallback) return fallback end end},
  ["ui/controls.lua"] = {
    LABEL_H = 20,
    appendStaticSectionHeader = function() end,
    appendComboSelect = function(_, _, _, _, _, _, _, set, opts) controls.select = set; helps(opts); return 30 end,
    appendRadioSwitch = function(_, _, _, _, _, get, set, opts) controls.toggle, controls.enabled = set, get; helps(opts); return 30 end,
    appendNumberField = function(_, _, _, _, _, opts) controls.throttle, controls.throttleValue = opts.set, opts.get; helps(opts); return 30 end,
  },
  ["ui/loading_overlay.lua"] = {append = function() end},
  ["ui/confirm_dialog.lua"] = {show = function(opts) dialog = opts end},
  ["tasks/msp/api/status.lua"] = {command = 101, minimum = 0, parse = function() return {motor_count = 2} end},
  ["tasks/msp/api/motor_override.lua"] = {
    command = 119, minimum = 0, writeCommand = 120, OVERRIDE_MAX = 1000,
    parse = function() return {motor_1 = 0, motor_2 = 0} end,
    buildWritePayload = function(values) return {values.index, values.value} end,
  },
}
_G.rfsuite = {paths = {core = "core"}, palette = {}, session = {signature = "A"}}
modules["tasks/msp/runtime.lua"] = dofile("bin/settings_core/reader_world.lua")(
  assert(loadfile("bin/accounting/stubs/page_identity.lua"))()({getState = function() return state end}))
local reader = assert(loadfile("src/rfsuite/lib/settings_core/record_reader.lua"))
_G.loadScript = function(path)
  if path == "core/lib/settings_core/record_reader.lua" then return reader end
  local module = modules[string.sub(path, 6)]
  if module then return function() return module end end
end
local time = 100
_G.getTime = function() return time end
assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/setup/esc_motors/motor_override/page.lua"))())
local ctx = {children = {}, x = 0, y = 0, w = 400, h = 300, requestRebuild = function() end}
local function drain()
  while #messages > 0 do
    local message = table.remove(messages, 1)
    if message.processReply then message.processReply(message, {}) end
  end
end
local function open()
  page.wakeup(ctx)
  drain()
  page.build(ctx)
end

open()
controls.toggle(true)
local formerConfirm = dialog.onConfirm
local formerThrottle = controls.throttle
page.onClose()
open()
formerConfirm()
check(not controls.enabled(), "a confirmation from the closed page cannot enable override")
controls.toggle(true)
state.lastConnected = false
dialog.onConfirm()
check(not controls.enabled(), "confirmation cannot enable override after known disconnect")
state.lastConnected = true
controls.toggle(true)
_G.rfsuite.session.signature = "B"
dialog.onConfirm()
check(not controls.enabled(), "confirmation cannot enable override after a session signature change before wakeup")
open()
controls.toggle(true)
local supersededConfirm = dialog.onConfirm
controls.toggle(true)
supersededConfirm()
check(not controls.enabled(), "a superseded confirmation cannot enable override")
dialog.onConfirm()
check(controls.enabled(), "current confirmation enables override")
formerThrottle(80)
check(controls.throttleValue() == 0, "closed throttle does not alter current draft")
controls.throttle(12)
check(controls.throttleValue() == 12, "current throttle changes the draft")
local formerSelect = controls.select
formerSelect(1)
check(controls.throttleValue() == 12, "motor selection is held during an active override")
time = time + 30
page.wakeup(ctx)
local sent = messages[1]
check(sent and sent.payload[1] == 0 and sent.payload[2] == 120, "only the currently selected motor receives the test value")
drain()
dialog = nil
controls.toggle(false)
check(dialog == nil and not controls.enabled(), "switching off asks nothing")
check(#messages == 2 and messages[1].payload[1] == 0 and messages[1].payload[2] == 0 and messages[2].payload[1] == 0
  and messages[2].payload[2] == 0, "switching off sends the selected motor its two zeros at once")
drain()
controls.toggle(true)
dialog.onConfirm()
time = time + 200
page.wakeup(ctx)
drain()
local oldThrottle = controls.throttle
page.onReload()
check(messages[1] and messages[1].command == 120 and messages[1].payload[1] == 0 and messages[1].payload[2] == 0
  and messages[2] and messages[2].command == 120 and messages[2].payload[1] == 0 and messages[2].payload[2] == 0,
  "reload releases the selected motor on the admitted session")
drain()
page.build(ctx)
controls.toggle(true)
dialog.onConfirm()
oldThrottle(90)
check(controls.throttleValue() == 0, "reloaded page retires earlier throttle controls")
time = time + 200
page.wakeup(ctx)
drain()
state.lastConnected = false
page.onClose()
check(#messages == 2 and messages[1].forLink and messages[1].payload[2] == 0 and messages[2].forLink and messages[2].payload[2] == 0,
  "a release on a lost link is queued for the flight controller that got the value")
state.lastConnected = true
drain()

page.wakeup(ctx)
local staleRead = table.remove(messages, 1)
page.onClose()
open()
check(not staleRead.sendIf(staleRead), "closed visit's queued read is withheld")
staleRead.processReply(staleRead, {})
check(#messages == 0, "closed status reply cannot start an override read in the new visit")
page.onClose()
check(rows >= 3 and rowHelps == 0, "no row of the page has a ? that opens a window of the radio's own")

print(string.format("Motor override controls: %d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
