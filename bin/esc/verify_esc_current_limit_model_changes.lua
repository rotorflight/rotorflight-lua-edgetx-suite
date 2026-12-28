-- Real hosted manufacturer pages, the actual MSP queue/CRSF reply and real model files
-- on the accounting stubs' isolated card. Retain the delivered parameter callback at
-- controlled boundaries, as a stopped or retired page can leave it behind.
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local API = "src/rfsuite/tasks/msp/api/"
local files = {}
local list = assert(io.popen('ls -1 "' .. API .. '"'))
for line in list:lines() do if string.sub(line, -4) == ".lua" then files[#files + 1] = line end end
list:close()
table.sort(files)

local families = {
  am32 = { page = "am32", api = "am32", protocol = 1, origin = "am32", expected = 80 },
  scorpion = { page = "scorp", api = "scorpion", protocol = 4, origin = "scorpion", field = "max_current", expected = 120 },
  yge = { page = "yge", api = "yge", protocol = 9, origin = "yge", field = "current_limit", expected = 120 }
}
local UID, ESC_READ, ESC_WRITE, EEPROM = 160, 217, 218, 250
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then failures = failures + 1; print("FAIL " .. label .. (detail and ": " .. tostring(detail) or "")) end
end
local function copy(t)
  local out = {}; for i, v in ipairs(t) do out[i] = v end; return out
end
local function bytes(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local result = f:read("*a"); f:close(); return result
end
local function find(fn, wanted, seen)
  seen = seen or {}
  if type(fn) ~= "function" or seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted and value ~= nil then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for _, value in ipairs(nested) do local found = find(value, wanted, seen); if found ~= nil then return found end end
end
local function fieldPosition(api, key)
  local sizes, offset = { U8 = 1, U16 = 2, U32 = 4 }, 1
  for _, field in ipairs(api.fields) do
    if field[1] == key then return offset end
    offset = offset + assert(sizes[field[2]], field[2])
  end
  error("missing field " .. key)
end
local function reply(spec, api, amps)
  local buf = copy(api.simulatorResponse)
  if spec.field then
    local at = fieldPosition(api, spec.field)
    local raw = amps * 100
    buf[at], buf[at + 1] = raw % 256, raw // 256
  else
    buf[47] = amps // 2
  end
  return buf
end

local w
local frameId = 0
local function pass()
  Stubs.tick()
  Stubs.sensors.RQly, Stubs.sensors["1RSS"] = w.down and 0 or 100, w.down and 0 or -60
  if not w.down then
    frameId = (frameId + 1) & 0xFF
    Stubs.pushFrame(0x88, { 0xEA, 0xC8, frameId, 0x10, 0x11, 0x00, 0xF6, 0x12, 0x02, 0, 0x10, 0x11, 0x09, 0x60, 0x10, 0x14, 60 })
  end
  if w.measure then
    local prior, writes = w.delivery, w.cardWrites
    local count, before = 0, collectgarbage("count")
    local peak = before
    if w.measure == "instructions" then
      debug.sethook(function() count = count + 1 end, "", 1)
    else
      debug.sethook(function() peak = math.max(peak, collectgarbage("count")) end, "", 100)
    end
    w.widget.refresh(w.widget, 0)
    debug.sethook()
    if prior ~= w.delivery and w.cardWrites > writes then
      w.writePass = { count = count, before = before, peak = math.max(peak, collectgarbage("count")), after = collectgarbage("count") }
    end
  else
    w.widget.refresh(w.widget, 0)
  end
end
local function run(n, stop)
  for _ = 1, n do pass(); if stop and stop() then return true end end
  return false
end
local function session() return _G.rfsuite.session end

local function openManufacturer(stopAtTarget)
  local host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
  assert(host.request(w.widget, "esc_tools_menu", true), "ESC menu open refused")
  assert(run(400, function()
    return w.widget._toolHost and w.widget._toolHost.phase == "run" and session().esc4WayDetectedProto == w.spec.protocol
  end), "actual ESC protocol not read")
  local home = w.widget._toolHost.home
  local menuState = assert(find(home.run, "state") or find(home.init, "state"))
  assert(menuState.menu.getCurrentMenuId() == "esc_tools_menu" and menuState.menu.isEntryEnabled(w.spec.page), "manufacturer tile not available")
  menuState.pendingMenuOpen = w.spec.page
  local acknowledged = false
  local arrived = run(500, function()
    if not acknowledged then
      local tree = Stubs.lvgl.trees[#Stubs.lvgl.trees]
      for _, node in ipairs(tree and tree[1] and tree[1].children or {}) do
        if node.type == "button" and node.text == "OK" and type(node.press) == "function" then
          node.press(); acknowledged = true; break
        end
      end
    end
    return stopAtTarget and w.targetDelivery ~= nil or w.delivery ~= nil
  end)
  if not arrived then
    local hostState = w.widget._toolHost
    home = hostState and hostState.home
    local state = home and (find(home.run, "state") or find(home.init, "state"))
    local menu = state and state.menu and state.menu.getCurrentMenuId()
    error("actual ESC parameter reply did not arrive: " .. w.spec.page .. " host=" .. tostring(hostState and hostState.phase)
      .. " menu=" .. tostring(menu) .. " safety=" .. tostring(acknowledged) .. " MSP=" .. table.concat(w.wire, ","))
  end
  home = w.widget._toolHost.home
  w.page = assert(find(home.run, "getActivePageModule") or find(home.init, "getActivePageModule"))()
end

local function start(family, initialOrigin, opts)
  opts = opts or {}
  Stubs.clearCard(); Stubs.install("."); FC.install(Stubs); Stubs.reset(); FC.reset()
  FC.loadReplies(API, files); Stubs.installTool()
  local spec = families[family]
  local api = assert(loadfile(API .. "esc_parameters_" .. spec.api .. ".lua"))()
  local sensor = assert(loadfile(API .. "esc_sensor_config.lua"))()
  local sensorReply = copy(sensor.simulatorResponse); sensorReply[1] = spec.protocol
  FC.replies[sensor.command] = sensorReply
  FC.replies[ESC_READ] = reply(spec, api, opts.amps or spec.expected)
  frameId = 0
  w = { spec = spec, api = api, muteId = opts.noId, hold = opts.hold ~= false, wire = {}, cardWrites = 0, measure = opts.measure }
  local publish, written = _G.setTelemetryValue, {}
  _G.setTelemetryValue = function(id, sub, instance, value, unit, prec, name)
    if type(name) == "string" and name ~= "" then Stubs.sensors[name] = value; written[name] = true end
    return publish(id, sub, instance, value, unit, prec, name)
  end
  _G.getSourceValue = function(name)
    local value = Stubs.sensors[name]
    if value == nil then return nil end
    if name == "RQly" or name == "1RSS" then return value, true end
    return value, written[name] == true
  end
  _G.getRSSI = function() return w.down and 0 or 90, 45, 42 end
  _G.getRtcTime = function() return 1767268800 end
  _G.playFile, _G.playNumber, _G.playHaptic = function() end, function() end, function() end
  FC.dynamicReply = function(cmd, data)
    w.wire[#w.wire + 1] = cmd
    if cmd == 244 then w.selected = data[1] elseif cmd == ESC_READ then w.askedOf = w.selected end
    return FC.replies[cmd]
  end
  local toBoard, muted = Stubs.onPush, false
  Stubs.onPush = function(frameType, p)
    if (frameType == 0x7A or frameType == 0x7C) and p[3] and (p[3] & 0x10) ~= 0 then
      local compact = ((p[3] >> 5) & 3) == 3
      local cmd = compact and ((p[4] or 0) | ((p[5] or 0) << 8)) or ((p[5] or 0) | ((p[6] or 0) << 8))
      muted = w.muteId and cmd == UID
    end
    if muted then return true end
    return toBoard(frameType, p)
  end
  local parts = {}; for i = 1, 12 do parts[i] = string.format("%02x", FC.replies[UID][i]) end
  w.id = table.concat(parts)
  w.otherId = "FEDCBA9876543210FEDCBA98"
  w.MP = _G.rfsuite.require("lib/model_preferences.lua")
  w.CS = _G.rfsuite.require("lib/config_store.lua")
  assert(w.MP.saveByMcuId(w.id, { craft = { name = "Pilot" }, battery = {
    esc_current_limit = opts.initialLimit or 60, esc_current_limit_origin = initialOrigin, pack = 4000 } }))
  assert(w.MP.saveByMcuId(w.otherId, { craft = { name = "Other" }, battery = { esc_current_limit = 99, esc_current_limit_origin = "hand" } }))
  w.path, w.otherPath = w.MP.buildPath(w.id), w.MP.buildPath(w.otherId)
  if opts.missing then assert(os.remove(w.path)) end
  if opts.broken then
    local file = assert(io.open(w.path, "w")); file:write("return { battery = {\n-- generation 1 \n"); file:close()
  end
  w.before, w.beforeOther = bytes(w.path), bytes(w.otherPath)
  local cardOpen = io.open
  io.open = function(path, mode)
    if type(mode) == "string" and string.sub(mode, 1, 1) == "w" and (string.find(path, w.id, 1, true) or string.find(path, w.otherId, 1, true)) then
      w.cardWrites = w.cardWrites + 1
      if w.refuseWrite then return nil, "card refused write" end
    end
    return cardOpen(path, mode)
  end
  w.widget = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))().new({ x = 0, y = 0, w = 800, h = 458 }, {})
  if opts.noId then
    assert(run(900, function() return session().modelPreferencesResolved == true end), "connection did not resolve without UID")
  else
    assert(run(600, function() return session().mcu_id == w.id end), "known board did not identify")
  end
  run(30)
  w.msp = _G.rfsuite.require("tasks/msp/runtime.lua")
  local queue = w.msp.getState().queue
  local originalAdd = queue.add
  function queue:add(message)
    if message.command == ESC_READ and type(message.processReply) == "function" then
      local accept = message.processReply
      message.processReply = function(self, buf)
        w.delivery = { accept = accept, message = self, buf = copy(buf) }
        if not w.hold then accept(self, buf) end
      end
    elseif opts.holdTarget and message.command == 244 and message.payload and message.payload[1] ~= 100
      and type(message.processReply) == "function" and not w.targetDelivery then
      local accept = message.processReply
      message.processReply = function(self, buf) w.targetDelivery = { accept = accept, message = self, buf = copy(buf) } end
    end
    return originalAdd(self, message)
  end
  function queue:holds() return true end -- an answer kept back above is on its way, not lost
  openManufacturer(opts.holdTarget)
  if opts.holdTarget then return w end
  assert(w.page and w.delivery.message.__pageVisit, "actual read did not carry page ownership")
  if opts.noId then assert(w.delivery.message.__pageReadId == nil, "unidentified read already has a UID")
  else assert(w.delivery.message.__pageReadId == w.id, "actual read did not carry expected identity") end
  local parsed = assert(api.parse(w.delivery.buf))
  assert((spec.field and parsed[spec.field] / 100 or parsed.current_limit) == (opts.amps or spec.expected), "actual parameter control did not reach parser")
  return w
end

local function fresh(path)
  local store = w.CS.new({ name = "model preferences", schema = w.MP.MODEL_SCHEMA })
  local prefs, info = store:load(path or w.path, { recover = false, legacy = false })
  assert(info.found and not info.error and not info.unread)
  return prefs, store
end
local function external(key, value)
  local prefs, store = fresh()
  prefs.battery[key] = value
  assert(store:save(w.path, prefs))
  w.cardWrites = 0
end
local function deliver(delivery)
  delivery = delivery or w.delivery
  local ok, err = pcall(delivery.accept, delivery.message, delivery.buf)
  -- The page takes the block here and writes the model's file in its next pass.
  local ui = find(w.page.hasUnsavedChanges, "ui")
  if ok and ui.runtime then return pcall(w.page.wakeup, { requestRebuild = function() end }) end
  return ok, err
end
-- The pilot takes the other ESC, by the page's own control.
local function chooseEsc(number)
  local ui = find(w.page.hasUnsavedChanges, "ui")
  local ctx = { children = {}, x = 0, y = 0, w = 760, h = 380, requestRebuild = function() end }
  ui.notice, ui.motorCount = nil, 2 -- the scripted flight controller has one
  w.page.build(ctx)
  for _, node in ipairs(ctx.children) do
    if node.type == "choice" and node.values[1] == "ESC 1" then node.set(number) return end
  end
  error("no choice of the ESC")
end
local function wireUnchanged()
  for _, cmd in ipairs(w.wire) do if cmd == ESC_WRITE or cmd == EEPROM then return false end end
  return true
end

if arg[1] == "--measure" then
  for _, family in ipairs({ "am32", "scorpion", "yge" }) do
    for _, mode in ipairs({ "instructions", "heap" }) do
      start(family, "hand", { hold = false, measure = mode })
      assert(fresh().battery.esc_current_limit == w.spec.expected and w.writePass and wireUnchanged(), "write-pass positive control failed")
      local m = w.writePass
      print(string.format("%s %s actual changed ESC read pass: instructions=%d before=%.3f KiB peak=%.3f KiB after=%.3f KiB",
        family, mode, m.count, m.before, m.peak, m.after))
    end
  end
  Stubs.releaseCard()
  os.exit(0)
end

for family, spec in pairs(families) do
  start(family, "hand")
  external("pack", 5000)
  local ok, err = deliver()
  local file = fresh()
  check(ok and file.battery.esc_current_limit == spec.expected and file.battery.esc_current_limit_origin == spec.origin,
    family .. ": actual accepted ESC limit and origin stored", err)
  check(file.battery.pack == 5000, family .. ": actual newer unrelated stored scalar preserved", file.battery.pack)
  check(session().modelPreferences.battery.pack == 5000, family .. ": fresh merged table published")
  check(bytes(w.otherPath) == w.beforeOther and wireUnchanged(), family .. ": other model and parameter wire unchanged")

  start(family, "hand")
  external("esc_current_limit_origin", "other-origin")
  -- The newer card generation is also published before this delayed reply. A
  -- baseline captured at delivery would silently address this changed group.
  local newer, path = w.MP.loadByMcuId(w.id, true)
  w.msp.setModelPreferences(newer, path)
  local prior = bytes(w.path)
  ok, err = deliver()
  check(ok and bytes(w.path) == prior and w.cardWrites == 0, family .. ": newer origin conflict preserves entire group", err)

  start(family, spec.origin, { amps = 0 })
  external("esc_current_limit", 71)
  prior = bytes(w.path)
  ok, err = deliver()
  check(ok and bytes(w.path) == prior and w.cardWrites == 0, family .. ": forget refuses a newer conflicting limit", err)
end

start("am32", "am32", { initialLimit = 80 })
local unchanged = bytes(w.path)
local writeMark = w.cardWrites
check(deliver() and w.cardWrites == writeMark and bytes(w.path) == unchanged, "identical accepted ESC observation writes nothing")

start("am32", "hand")
w.refuseWrite = true
unchanged = bytes(w.path)
local live = session().modelPreferences
check(deliver() and bytes(w.path) == unchanged and live.battery.esc_current_limit == 60 and live.loadError == nil,
  "actual write refusal leaves accepted pair and unchanged file intact")

start("am32", nil, { missing = true })
check(session().modelPreferencesFile == nil and session().modelPreferences.modelStoreMissing == true and bytes(w.path) == nil,
  "known connected model load established missing store (control)")
check(deliver() and fresh().battery.esc_current_limit == 80 and session().modelPreferencesFile == w.path,
  "actual accepted ESC observation can initialize a proven missing known store")

start("am32", nil, { missing = true })
assert(w.MP.saveByMcuId(w.id, { battery = { esc_current_limit = 71, esc_current_limit_origin = "hand" } }))
unchanged = bytes(w.path); w.cardWrites = 0
check(deliver() and bytes(w.path) == unchanged and w.cardWrites == 0,
  "intervening new model file is preserved instead of initialized again")

start("am32", nil, { broken = true })
unchanged = bytes(w.path)
writeMark = w.cardWrites
check(session().modelPreferences.modelStoreBroken == true, "broken model file actually read as broken (control)")
check(deliver() and bytes(w.path) == unchanged and w.cardWrites == writeMark,
  "automatic ESC observation does not repair broken defaults")

-- Stop after a real file commit and before the caller can adopt it. The next legacy writer
-- cannot back-write the old live table over the committed pair or the newer unrelated scalar.
start("am32", "hand")
external("pack", 5000)
local old = session().modelPreferences
local methods = getmetatable(w.CS.new({}))
local save = methods.save
methods.save = function(self, path, prefs, opts)
  local ok, err = save(self, path, prefs, opts)
  if ok and path == w.path then error("CPU limit", 0) end
  return ok, err
end
local called, reason = deliver()
methods.save = save
local after = fresh()
check(not called and reason == "CPU limit" and after.battery.esc_current_limit == 80 and after.battery.pack == 5000,
  "actual stopped commit preserves newer unrelated scalar", reason)
check(session().modelPreferences == old and old.loadError ~= nil, "old live table is marked before stopped file commit")
local before = bytes(w.path)
check(w.MP.saveByMcuId(session().mcu_id, session().modelPreferences) == false and bytes(w.path) == before,
  "legacy whole-file write refuses stopped merge")

-- Unidentified delivery was accepted by the queue before the first UID. A new ID cannot adopt it.
start("scorpion", "hand", { noId = true })
local unidentified = w.delivery
w.muteId = false
check(run(1500, function() return session().mcu_id == w.id end), "first UID arrived (control)")
before = bytes(w.path)
called, reason = deliver(unidentified)
check(called and bytes(w.path) == before and wireUnchanged(), "unidentified retained read cannot store on identified board", reason)

-- The link may already hold a new UID while runtime values or session publication are still old.
start("yge", "hand")
local state = w.msp.getState()
state.link.id = w.otherId
before = bytes(w.path)
called, reason = deliver()
check(called and bytes(w.path) == before and bytes(w.otherPath) == w.beforeOther,
  "mixed link/runtime/session identity refuses card write", reason)

start("yge", "hand")
state = w.msp.getState()
local otherPrefs, otherPath = w.MP.loadByMcuId(w.otherId, true)
state.link.id, state.values.mcuId = w.otherId, w.otherId
session().mcu_id = w.otherId
w.msp.setModelPreferences(otherPrefs, otherPath)
before = bytes(w.path)
called, reason = deliver()
check(called and bytes(w.path) == before and bytes(w.otherPath) == w.beforeOther,
  "retained A delivery cannot be re-attributed to published B", reason)

start("scorpion", "hand")
state = w.msp.getState()
state.link = { id = w.id, up = true, cleaned = true }
before = bytes(w.path)
writeMark = w.cardWrites
called, reason = deliver()
check(called and bytes(w.path) == before and w.cardWrites == writeMark,
  "replacement link with same ID cannot acquire the old observation", reason)

start("scorpion", "hand")
local oldLink = w.msp.getState().link
local beforeLoss = w.delivery
w.down = true
check(run(300, function() return not w.msp.getState().link.up end), "actual same-board link loss (control)")
w.down = false
check(run(1500, function()
  local link = w.msp.getState().link
  return link ~= oldLink and link.up and link.cleaned and link.id == w.id and session().mcu_id == w.id
end), "actual known board returned on a new link (control)")
before = bytes(w.path)
called, reason = deliver(beforeLoss)
check(called and bytes(w.path) == before, "retained actual pre-loss read cannot store after same-board return", reason)
local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
if Host.isOpen(w.widget) then Host.abandon(w.widget, "fixture reopen") end
w.delivery = nil; w.hold = true
openManufacturer(false)
check(w.delivery.message.__pageReadId == w.id and deliver() and fresh().battery.esc_current_limit == 120,
  "fresh actual read after same-board return stores the pair")

start("am32", "hand")
state = w.msp.getState()
state.lastArmed = true
before = bytes(w.path)
writeMark = w.cardWrites
called, reason = deliver()
check(called and bytes(w.path) == before and w.cardWrites == writeMark, "armed retained callback refuses card write", reason)

-- The read behind a save is out while the page is up, and the pilot takes the other ESC: its answer is the first one's.
start("am32", "hand")
local ui = assert(find(w.page.hasUnsavedChanges, "ui"))
assert(deliver() and fresh().battery.esc_current_limit == 80, "first ESC not read")
FC.replies[ESC_READ] = reply(w.spec, w.api, 120)
w.delivery, ui.notice = nil, nil
assert(w.page.onSave({}) == true, "save refused")
assert(run(400, function() return w.delivery ~= nil end), "no read behind the save")
chooseEsc(2)
before = bytes(w.path)
writeMark = w.cardWrites
called, reason = deliver()
check(called and bytes(w.path) == before and ui.parsedCache == nil and w.cardWrites == writeMark,
  "AM32 callback for retired ESC target does not keep its parameter block or limit", reason)

start("am32", "hand", { holdTarget = true })
ui = assert(find(w.page.hasUnsavedChanges, "ui"))
check(w.targetDelivery.message.payload[1] == 0, "actual ACK belongs to first ESC target (control)")
-- The pilot has taken the other ESC while the old target-0 ACK is held.
chooseEsc(2)
assert(pcall(w.targetDelivery.accept, w.targetDelivery.message, w.targetDelivery.buf))
check(not ui.runtime.selected and ui.runtime.selectedOn == nil, "AM32 old selected target ACK selects nothing for another target")
check(run(400, function() return w.delivery ~= nil end), "the other ESC's parameter block arrived after the retired target ACK")
check(w.askedOf == 1, "and it was asked of the ESC that was selected for it", w.askedOf)

start("scorpion", "hand")
local closed = w.delivery
local Host = _G.rfsuite.require("widgets/dashboard/tool_host.lua")
Host.abandon(w.widget, "fixture close")
before = bytes(w.path)
writeMark = w.cardWrites
called, reason = deliver(closed)
check(called and bytes(w.path) == before and w.cardWrites == writeMark, "closed ESC page retained callback is inert", reason)

-- A replayed same-visit reply must not publish the prior block after a newer read.
start("scorpion", "hand")
local retired = w.delivery
assert(deliver())
FC.replies[ESC_READ] = reply(w.spec, w.api, 130)
w.delivery = nil; w.hold = false
w.page.onReload({})
assert(run(400, function() return w.delivery ~= nil end), "new actual ESC read missing")
check(fresh().battery.esc_current_limit == 130, "fresh same-visit accepted record (positive control)")
before = bytes(w.path)
called, reason = deliver(retired)
check(called and bytes(w.path) == before and wireUnchanged(), "retired same-visit callback cannot regress newer scalar", reason)

Stubs.releaseCard()
print(string.format("%d ESC model change checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
