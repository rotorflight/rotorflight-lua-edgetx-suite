-- Real GPS settings page with the shared reader and a scripted queue.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local source = "src/rfsuite/"
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end
local featureBytes, gpsBytes = {128, 0, 0, 0}, {3, 5, 0, 0, 1, 1}
local gpsApi = assert(loadfile(source .. "tasks/msp/api/gps_config.lua"))()
local function newPage()
  local session = { mcu_id = "board-a" }
  _G.rfsuite = { palette = {}, session = session, paths = { core = "/SCRIPTS/RFSUITE/core" } }
  local state = { lastArmed = false, lastConnected = true, link = { id = "board-a", up = true, cleaned = true },
    values = { mcuId = "board-a" } }
  local queue = { entries = {} }
  function queue:add(entry)
    entry.__queuedOn, entry.__for = state.link, state.link
    self.entries[#self.entries + 1] = entry
  end
  state.queue = queue
  local common = { pageT = function() return function(_, _, fallback) return fallback end end,
    resetPageState = function(ui) ui.runtime = nil; ui.loaded = false; ui.dirty = false end }
  local modules = {
    ["app/pages/settings/common.lua"] = common,
    ["ui/controls.lua"] = {}, ["ui/loading_overlay.lua"] = {},
    ["tasks/msp/runtime.lua"] = dofile("bin/settings_core/page_record_rule.lua")({ getState = function() return state end,
      completePageRead = function(message) state.acceptedMessage = message end }),
    ["tasks/msp/save_pipeline.lua"] = { unstored = function() return false end, isActive = function() return false end }
  }
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"))
    if modules[relative] then return function() return modules[relative] end end
    return assert(loadfile(source .. relative))
  end
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/setup/gps/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  local h = { page = page, ui = assert(ui), state = state, session = session, queue = queue,
    ctx = { requestRebuild = function() end } }
  function h.first()
    page.wakeup(h.ctx)
    local first = assert(queue.entries[1])
    equal(first.command, 36, "feature read is first")
    equal(page.canSave(), false, "pending feature read blocks save")
    first.processReply(first, featureBytes)
    local msg = assert(queue.entries[2])
    equal(msg.command, 132, "accepted feature read admits GPS")
    equal(page.canSave(), false, "pending GPS read blocks save")
    return msg
  end
  return h
end

local function complete(h, msg)
  local record = h.session.setup_gps
  return h.page.canSave() and h.state.acceptedMessage == msg and h.ui.featureEnabled == true
    and type(record) == "table" and table.concat(gpsApi.buildWritePayload(record), ",") == table.concat(gpsBytes, ",")
    and table.concat(gpsApi.buildWritePayload(h.ui.config), ",") == table.concat(gpsBytes, ",")
end

for _, reason in ipairs({ "refused", "timeout", "malformed" }) do
  local h = newPage()
  local msg = h.first()
  if reason == "malformed" then msg.processReply(msg, {3,5,0,0,1})
  elseif reason == "refused" then
    equal(msg.completeOnErrorReplyAttempt, 1, "the first refusal is the answer")
    msg.__errorReply = true -- as the queue marks it
    msg.processReply(msg, {})
  else msg.errorHandler(msg, reason) end
  equal(h.page.canSave(), false, "failed GPS read blocks save " .. reason)
  equal(h.ui.runtime.nothingToSave, reason == "refused" and "unsupported" or nil, "only real MSP error means unsupported " .. reason)
  equal(h.ui.runtime.readFailed, reason ~= "refused", "and only that is no failed read " .. reason)
  local _, why = h.page.canSave()
  equal(why, reason == "refused" and "This flight controller firmware was built without GPS support." or nil, "Save says why " .. reason)
  equal(h.session.setup_gps, nil, "failed GPS read cannot publish defaults " .. reason)
  h.page.onReload()
  local feature = assert(h.queue.entries[3]); feature.processReply(feature, featureBytes)
  local good = assert(h.queue.entries[4]); good.processReply(good, gpsBytes)
  equal(complete(h, good), true, "valid reload restores GPS settings " .. reason)
  equal(h.ui.runtime.nothingToSave, nil, "valid reload clears unsupported notice")
end

local function prepareFinal()
  local h = newPage()
  h.page.wakeup(h.ctx)
  local first = assert(h.queue.entries[1]); first.processReply(first, featureBytes)
  return h, assert(h.queue.entries[2])
end
local function execute(fn, cut)
  local count = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      count = count + 1
      if count == cut then debug.sethook(); error("CPU limit", 0) end
    end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, count
end
local h, msg = prepareFinal()
local ok, _, count = execute(function() msg.processReply(msg, gpsBytes) end)
equal(ok and complete(h, msg), true, "GPS final read positive control")
local stopped, unsafe, replayFailed = 0, 0, 0
for cut = 1, count do
  local scenario, reply = prepareFinal()
  local delivered, err = execute(function() reply.processReply(reply, gpsBytes) end, cut)
  if not delivered and err == "CPU limit" then
    stopped = stopped + 1
    if scenario.page.canSave() and not complete(scenario, reply) then unsafe = unsafe + 1 end
    local replayed = pcall(reply.processReply, reply, gpsBytes)
    if not replayed or not complete(scenario, reply) then replayFailed = replayFailed + 1 end
  end
end
equal(stopped, count, "GPS all final-read instructions interrupted")
equal(unsafe, 0, "GPS never permits partial record save")
equal(replayFailed, 0, "GPS interrupted final reads recover on replay")
print("GPS final accepted-record sweep: " .. stopped .. " stops")

-- A second accepted read retires the older request even on this same visit.
local h, msg = prepareFinal()
msg.processReply(msg, gpsBytes)
local old = h.session.setup_gps
h.page.onReload()
local feature = assert(h.queue.entries[3]); feature.processReply(feature, featureBytes)
local newer = assert(h.queue.entries[4]); newer.processReply(newer, gpsBytes)
local current = h.session.setup_gps
msg.processReply(msg, {0,0,1,1,0,0})
equal(current ~= old and h.session.setup_gps == current and complete(h, newer), true, "older GPS callback cannot replace newer read")

-- A cache invalidated outside the page is no longer the accepted record.
-- The next idle page pass owes the read and accepts the fresh reply before Save.
h.session.setup_gps = nil
equal(h.page.canSave(), false, "invalidated accepted pointer blocks GPS Save")
h.page.wakeup(h.ctx)
local featureAgain = assert(h.queue.entries[5]); featureAgain.processReply(featureAgain, featureBytes)
local gpsAgain = assert(h.queue.entries[6]); gpsAgain.processReply(gpsAgain, gpsBytes)
equal(complete(h, gpsAgain), true, "invalidated GPS record is read from the current controller")

print("GPS page read ownership: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
