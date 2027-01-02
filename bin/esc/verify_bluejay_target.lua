-- Run the real Bluejay page through target isolation, session restore and save refusal.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

-- Keep a failed scenario in the summary, including errors from the real page.
local function scenario(label, run)
  local ok, err = pcall(run)
  equal(ok and "no error" or tostring(err), "no error", label)
end

local readReplies, refusedReplies = 0, 0
local rows, header, firmware, version, notice, overlay, failed = {}, nil, nil, nil, nil, nil, nil

-- Capture the values and callbacks supplied by the real page's build function.
local controls = {
  appendStaticSectionHeader = function(_, _, _, _, text) header = text end,
  appendEscSubheader = function(_, _, _, _, fw, ver)
    firmware, version = fw, ver
    return 20
  end,
  appendComboSelect = function(_, _, _, _, label, _, value, set)
    rows[label] = { value = value, set = set }
    return 20
  end,
  appendNumberField = function(_, _, _, _, label, options)
    rows[label] = { value = options.get(), set = options.set }
    return 20
  end
}

local good = {
  [5] = 209,
  parsed = {
    motor_direction = 2,
    rpm_power_slope = 7,
    startup_power_min = 1110,
    startup_power_max = 1200,
    pwm_frequency = 48,
    commutation_timing = 3,
    beep_strength = 66
  },
  model = "ESC1-MODEL",
  version = "ESC1-VERSION",
  firmware = "ESC1-FIRMWARE"
}
local refused = { [5] = 209 }

local newWorld = dofile("bin/esc/esc_page_world.lua")
local h, ctx

-- The page as it is opened, with its cache and its selection of the ESC real; the parser and the ESC's names are the check's own.
local function open()
  h = newWorld("bluejay", { session = { esc4WayMotorCount = 2 }, modules = {
    ["ui/controls.lua"] = controls,
    ["tasks/msp/api/esc_parameters_bluejay.lua"] = {
      command = 217,
      writeCommand = 218,
      minimum = 0,
      parse = function(buf)
        if not buf.parsed then refusedReplies = refusedReplies + 1 end
        return buf.parsed
      end,
      buildWritePayload = function(data) return data end
    },
    ["app/pages/setup/esc_motors/esc_tools/escmfg/bluejay/init.lua"] = {
      getEscModel = function(buf) return buf.model end,
      getEscVersion = function(buf) return buf.version end,
      getEscFirmware = function(buf) return buf.firmware end,
      supportsLedControl = function() return false end
    },
    ["ui/loading_overlay.lua"] = {
      append = function(_, options) overlay = options end,
      appendNotice = function(_, options) notice = options.press end
    },
  } })
  ctx = h.ctx
  return h.page
end

local function render(page)
  rows, header, firmware, version, notice, overlay, failed = {}, nil, nil, nil, nil, nil, nil
  ctx.children = {}
  page.build(ctx)
  if notice then
    local dismiss = notice
    notice = nil
    dismiss()
    ctx.children = {}
    page.build(ctx)
  end
  failed = ctx.children[1] and ctx.children[1].text == "@i18n(app.read_failed)@"
end

-- Goes on until the page asks for its block, and answers that.
local function deliverRead(page, reply)
  local message = h.untilRead()
  readReplies = readReplies + 1
  h.answer(message, reply)
  h.pass()
  render(page)
end

local function rowValue(label)
  return assert(rows[label], "missing row: " .. label).value
end

local function selectTarget(value)
  assert(rows["ESC Target"], "missing ESC Target control").set(value)
end

local function assertSaveRefused(page, label)
  local queued = #h.queue.entries
  local reported = nil
  local result = page.onSave({ reportSave = function(data) reported = data.message end })
  equal(result, false, label .. " save remains refused without a parsed read")
  equal(reported, "Read the ESC before saving.", label .. " save keeps the not-read message")
  equal(#h.queue.entries, queued, label .. " refused save queues no write")
end

-- An ESC that was not read: nothing of another one, no row to change, and the sentence that it could not be read.
local function assertNotRead(page, label)
  equal(overlay, nil, label .. " finishes loading")
  equal(failed, true, label .. " says that it could not be read")
  equal(header, nil, label .. " has no ESC 1 model")
  equal(firmware, nil, label .. " has no ESC 1 firmware")
  equal(version, nil, label .. " has no ESC 1 version")
  equal(next(rows), nil, label .. " offers no value to change")
  equal(h.ui.parsedCache, nil, label .. " holds no block")
  assertSaveRefused(page, label)
end

local page
scenario("initial ESC 1 read", function()
  -- Positive control: distinctive values must reach the real reply handler and UI.
  page = open()
  render(page)
  deliverRead(page, good)
  equal(header, "Bluejay Configurator - ESC1-MODEL", "good reply reaches the model text")
  equal(rowValue("Motor Direction"), 2, "good reply reaches the config")
  equal(rowValue("Min Startup Power"), 1110, "good reply reaches the numeric field")
  equal(_G.rfsuite.session.setup_esc_motors_esc_tools_bluejay, good.parsed, "good reply populates the session")
end)

scenario("switch to ESC 2", function()
  -- Exercise the actual target callback and the visit that follows it.
  selectTarget(1)
  render(page)
  deliverRead(page, refused)
  equal(h.ui.escTarget, 1, "target control switches to ESC 2")
  assertNotRead(page, "ESC 2")
end)

scenario("back to ESC 1", function()
  page.onReload(ctx)
  deliverRead(page, good)
  selectTarget(0)
  render(page)
  equal(header, nil, "nothing of ESC 2 is shown while ESC 1 is asked")
  equal(overlay and overlay.title, "@i18n(app.loading)@", "but that it is loading")
  deliverRead(page, refused)
  equal(h.ui.escTarget, 0, "target control switches back to ESC 1")
  assertNotRead(page, "ESC 1, read once and refused now,")
  equal(readReplies, 4, "two good reads and two refused reads are delivered")
  equal(refusedReplies, 2, "two replies are refused by the parser")
end)

local function switchWithReadPending()
  -- Each route starts independently, including when a previous assertion failed.
  local activePage = open()
  render(activePage)
  deliverRead(activePage, good)
  equal(rowValue("Motor Direction"), 2, "in-flight route starts with ESC 1's good read")
  rows["Motor Direction"].set(1)
  equal(activePage.onSave(ctx), true, "ESC 1 save starts the post-save read cycle")
  local lateRead = h.untilRead()
  render(activePage)
  equal(rowValue("ESC Target"), 0, "target control is available during the auto read")
  selectTarget(1)
  render(activePage)
  return activePage, lateRead
end

scenario("late ESC 1 reply before ESC 2 read", function()
  local activePage, lateRead = switchWithReadPending()
  local cached = _G.rfsuite.session.setup_esc_motors_esc_tools_bluejay
  h.answer(lateRead, good)
  h.pass()
  render(activePage)
  equal(overlay and overlay.title, "@i18n(app.loading)@", "late reply keeps ESC 2 loading")
  equal(overlay and overlay.progress, 0, "late reply preserves ESC 2 progress")
  equal(header, nil, "late reply does not display ESC 1's model in the window")
  equal(firmware, nil, "late reply does not display ESC 1's firmware in the window")
  equal(version, nil, "late reply does not display ESC 1's version in the window")
  equal(rows["Motor Direction"], nil, "late reply does not display ESC 1's values in the window")
  equal(h.ui.parsedCache, nil, "late reply leaves no block to save")
  equal(_G.rfsuite.session.setup_esc_motors_esc_tools_bluejay, cached,
    "late reply leaves the session cache untouched")
  assertSaveRefused(activePage, "ESC 2 in the late-reply window")
end)

scenario("a request to ESC 1 does not go out after the switch", function()
  local _, lateRead = switchWithReadPending()
  equal(lateRead.sendIf(lateRead), false, "ESC 1's read is withheld if it has not gone out")
end)

scenario("ESC 2 refuses its read after a late ESC 1 reply", function()
  local activePage, lateRead = switchWithReadPending()
  h.answer(lateRead, good)
  local before = refusedReplies
  deliverRead(activePage, refused)
  equal(refusedReplies, before + 1, "ESC 2's own reply reaches the parser and is refused")
  assertNotRead(activePage, "ESC 2 after the refused read")
end)

scenario("stale handlers preserve ESC 2's pending read", function()
  -- Exercise both stale handlers with the new target's actual read already queued.
  for _, handler in ipairs({ "processReply", "errorHandler" }) do
    local activePage, lateRead = switchWithReadPending()
    local currentRead = h.untilRead()
    lateRead[handler](lateRead, good)
    h.pass()
    render(activePage)
    equal(overlay and overlay.title, "@i18n(app.loading)@", handler .. " keeps the current read loading")
    equal(h.ui.parsedCache, nil, handler .. " brings no block")
    local queued = #h.queue.entries
    activePage.onReload(ctx)
    h.pass()
    equal(#h.queue.entries, queued, handler .. " keeps the read pending so reload queues no duplicate")
    h.answer(currentRead, refused)
    h.pass()
    render(activePage)
    assertNotRead(activePage, handler .. " followed by the current reply")
  end
end)

scenario("a read reply from before the page closed is ignored by the next visit", function()
  -- The host closes the page while its read is still queued, then opens it again. The page
  -- module survives its close, so the old reply finds the new visit's state.
  local activePage = open()
  render(activePage)
  local oldRead = h.untilRead()
  activePage.onClose()
  equal(h.queue.entries[#h.queue.entries].payload[1], 100, "the close lets the ESC go")
  render(activePage)
  h.pass()
  h.answer(oldRead, good)
  h.pass()
  render(activePage)
  equal(header, nil, "the old reply does not show its model in the new visit")
  equal(rows["Motor Direction"], nil, "the old reply does not show its values in the new visit")
  equal(_G.rfsuite.session.setup_esc_motors_esc_tools_bluejay, nil,
    "the old reply does not fill the new visit's session cache")
  oldRead.errorHandler(oldRead, "late")
  render(activePage)
  equal(overlay and overlay.title, "@i18n(app.loading)@", "the old error leaves the new visit loading")
  deliverRead(activePage, refused)
  assertNotRead(activePage, "new visit after a late reply")
end)

-- A module that the page needs up to there is broken or missing: it ends before anything goes to the four-way link, in the
-- next pass as well.
for _, file in ipairs({ "ui/controls.lua", "tasks/msp/api/motor_config.lua", "tasks/msp/api/4wif_esc_fwd_prog.lua" }) do
  for _, how in ipairs({ "broken", "missing" }) do
    scenario(file .. " " .. how, function()
      -- Without a number of ESCs in the session the page asks for it first.
      local h = newWorld("bluejay", { session = {} })
      local load, refused = _G.loadScript, 0
      _G.loadScript = function(path)
        if not string.find(path, file, 1, true) then return load(path) end
        refused = refused + 1
        if how == "broken" then return function() error("broken", 0) end end
        return nil, "missing"
      end
      local say = print
      print = function() end
      local first, second = pcall(h.page.wakeup, h.ctx), pcall(h.page.wakeup, h.ctx)
      print = say
      _G.loadScript = load
      equal(refused > 0, true, "the file is asked for")
      equal(first or second, false, "the page ends")
      for _, entry in ipairs(h.queue.entries) do equal(entry.isWrite, false, "no ESC is selected") end
    end)
  end
end

print("Bluejay target: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
