-- Drive the actual Flight Tuning Governor and Tail Rotor pages through their
-- required profile chains, including the optional last governor profile.
-- Each file is compiled once: every one of the stops below sets up its page anew, and a compiled file may be run again.
local compiled, compile = {}, loadfile
local function loadfile(path)
  compiled[path] = compiled[path] or compile(path)
  return compiled[path]
end
local source = "src/rfsuite/"
local readerWorld = dofile("bin/settings_core/reader_world.lua")
local answersProfile = dofile("bin/settings_core/profile_question.lua")
local checks, failures = 0, 0
local function equal(a, b, label)
  checks = checks + 1
  if a ~= b then failures = failures + 1; print("FAIL " .. label .. ": expected " .. tostring(b) .. ", got " .. tostring(a)) end
end
local specs = {
  { name = "governor", path = "governor", reads = {142, 148}, writes = {149}, fields = {"governor_gain", "governor_p_gain"} },
  { name = "tail", path = "advanced/tail_rotor", reads = {142, 94, 148}, writes = {95, 149}, fields = {"yaw_cw_stop_gain", "yaw_ccw_stop_gain"} }
}
local apis = {}
for cmd, name in pairs({ [142] = "governor_config", [94] = "pid_profile", [148] = "governor_profile" }) do
  apis[cmd] = assert(loadfile(source .. "tasks/msp/api/" .. name .. ".lua"))()
end
local initial, changed = {}, {}
for cmd, api in pairs(apis) do initial[cmd] = { table.unpack(api.simulatorResponse) }; changed[cmd] = { table.unpack(initial[cmd]) } end
changed[142][1], changed[94][21], changed[148][3] = 4, 123, 123
local function bytes(t) return table.concat(t, ",") end

local function newPage(spec, start)
  local id = "board-a"
  _G.rfsuite = { palette = {}, paths = {core = "/SCRIPTS/RFSUITE/core"},
    session = { mcu_id = id, apiVersion = "12.09", governorFeature = true, activeProfile = 0 } }
  local ticks, live = 0, 1
  function getTime() return ticks end
  local state = { lastArmed = false, lastConnected = true, values = { mcuId = id }, link = { id = id, up = true, cleaned = true } }
  state.pageVisit = { link = state.link }
  local queue = { entries = {} }
  function queue:add(entry)
    entry.__queuedOn, entry.__for, entry.__pageVisit = state.link, state.pageVisit.link, state.pageVisit
    self.entries[#self.entries + 1] = entry
  end
  function queue:clear() end
  state.queue = queue
  local accepted = {}
  local stubs = {
    ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end,
      completePageRead = function(message) accepted[#accepted + 1] = message end }),
    ["tasks/events/runtime.lua"] = {},
    ["lib/profile.lua"] = { getLive = function() return live end, getActivePidProfile = function(default) return live or default end },
    ["lib/armed.lua"] = { isArmed = function() return state.lastArmed end, isUncertain = function() return false end },
    ["lib/log.lua"] = false, ["ui/loading_overlay.lua"] = { append = function() end }
  }
  local pipeline, refused
  function loadScript(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == refused then return nil end
    if relative == "tasks/msp/save_pipeline.lua" and pipeline then return function() return pipeline end end
    if stubs[relative] == false then return nil end
    if stubs[relative] then return function() return stubs[relative] end end
    return answersProfile(relative, assert(loadfile(source .. relative)))
  end
  pipeline = assert(loadfile(source .. "tasks/msp/save_pipeline.lua"))()
  -- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
  assert(loadfile("src/rfsuite/lib/require.lua"))()
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(source .. "app/pages/flight_tuning/" .. spec.path .. "/page.lua"))())
  local ui
  for i = 1, 20 do local n, v = debug.getupvalue(page.hasUnsavedChanges, i); if n == "ui" then ui = v; break end end
  assert(ui)
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, i18n = {}, requestRebuild = function() end, reportSave = function() end }
  local h = { page = page, ui = ui, queue = queue, state = state, pipeline = pipeline, accepted = accepted, ctx = ctx, spec = spec,
    live = function(v) if v then live = v end; return live end,
    refuse = function(module) refused = module end, wakePipeline = function() ticks = ticks + 1; pipeline.wakeup() end }
  function h.editors()
    ctx.children = {}; page.build(ctx)
    local editors = {}
    for _, node in ipairs(ctx.children) do if node.type == "numberEdit" then editors[#editors+1] = node end end
    return editors
  end
  if start ~= false then page.wakeup(ctx) end
  return h
end
local function reply(h, msg, buf)
  msg.__pageReadId = h.state.values.mcuId
  msg.processReply(msg, buf)
end
local function complete(h, records, optional)
  local session, visit = _G.rfsuite.session, h.ui.runtime
  if not session.governor_config or bytes(apis[142].buildWritePayload(session.governor_config)) ~= bytes(records[142])
    or visit.readProfile ~= h.live() then return false end
  if h.spec.name == "tail" then
    if not session.pid_profile or bytes(apis[94].buildWritePayload(session.pid_profile)) ~= bytes(records[94])
      or (h.ui.governorRecord ~= nil) ~= (optional ~= false) then return false end
    if optional == false then return h.ui.governorRecord == nil end
  end
  return session.governor_profile ~= nil and bytes(apis[148].buildWritePayload(session.governor_profile)) == bytes(records[148])
end
local function drain(h, first, records)
  local sent, i = {}, first
  while i <= #h.queue.entries do
    local msg = h.queue.entries[i]
    if records[msg.command] then
      if not msg.sendIf or msg.sendIf(msg) then sent[#sent+1] = msg.command; reply(h, msg, records[msg.command])
      else msg.errorHandler(msg, "withheld") end
    end
    i = i + 1; assert(i < first + 20)
  end
  return bytes(sent)
end
local function prepare(spec)
  local h = newPage(spec)
  assert(drain(h, 1, initial) == bytes(spec.reads) and h.page.canSave() and complete(h, initial), "control: initial profile chain")
  return h
end
local function scenario(spec, name, test)
  local function eq(a, b, label) equal(a, b, spec.name .. " " .. name .. " " .. label) end
  local ok, err = pcall(test, eq)
  eq(ok, true, "scenario completed" .. (ok and "" or ": " .. tostring(err)))
end
local function snapshot(config)
  local entries = {}
  for k, v in pairs(config) do entries[#entries+1] = k .. "=" .. tostring(v) end
  table.sort(entries); return table.concat(entries, ",")
end

for _, spec in ipairs(specs) do
  scenario(spec, "retained editors and profile switch", function(eq)
    local h = prepare(spec); local nodes = h.editors()
    eq(#nodes >= 6, true, "actual editors built")
    h.page.onReload(h.ctx)
    local original = snapshot(h.ui.config)
    for _, node in ipairs(nodes) do node.set(node.get() + 1) end
    eq(snapshot(h.ui.config), original, "pending read rejects old editors")
    eq(drain(h, #spec.reads+1, changed), bytes(spec.reads), "current chain reads")
    original = snapshot(h.ui.config)
    for _, node in ipairs(nodes) do node.set(node.get() + 1) end
    eq(snapshot(h.ui.config), original, "old scene cannot change new record")
    nodes = h.editors(); h.state.lastArmed = true
    for _, node in ipairs(nodes) do node.set(node.get() + 1) end
    eq(snapshot(h.ui.config), original, "armed editors cannot edit")
    h.state.lastArmed = false
    for _, node in ipairs(nodes) do if node.active == nil or node.active() then node.set(node.get() + 1); if h.ui.dirty then break end end end
    eq(h.ui.dirty, true, "current editor can edit")
    h.live(2)
    original = snapshot(h.ui.config)
    for _, node in ipairs(nodes) do node.set(node.get() + 2) end
    eq(snapshot(h.ui.config), original, "profile-switched retained editors cannot alter old edit")
    eq(h.page.canSave(), false, "changed profile refuses Save")
    h.page.wakeup(h.ctx)
    eq(#h.queue.entries, #spec.reads*2, "pending edit is not read over")
    h.page.onReload(h.ctx)
    eq(drain(h, #spec.reads*2+1, initial), bytes(spec.reads), "explicit reload reads active profile")
    eq(h.page.canSave() and complete(h, initial), true, "new profile can save")
  end)

  scenario(spec, "mixed profile and optional ownership", function(eq)
    local h = prepare(spec); local session = _G.rfsuite.session
    local before = session.governor_profile
    h.page.onReload(h.ctx)
    local first = #spec.reads+1
    for i = 1, #spec.reads-1 do reply(h, h.queue.entries[first+i-1], changed[spec.reads[i]]) end
    eq(session.governor_profile, before, "intermediate replies do not publish profile")
    h.live(2)
    local last = h.queue.entries[first+#spec.reads-1]
    reply(h, last, changed[148])
    eq(h.page.canSave(), false, "mixed profile chain cannot authorize save")
    eq(session.governor_profile, before, "mixed profile does not publish record")
    eq(#h.accepted, 1, "mixed profile cannot renew provenance")
    h.page.wakeup(h.ctx) -- it begins again by itself, under the new profile
    first = #spec.reads*2+1
    for i = 1, #spec.reads-1 do reply(h, h.queue.entries[first+i-1], changed[spec.reads[i]]) end
    last = h.queue.entries[first+#spec.reads-1]
    local oldLink = h.state.link
    h.state.link = { id = oldLink.id, up = true, cleaned = true }
    last.errorHandler(last, "refused")
    eq(h.page.canSave(), false, "optional failure cannot renew an old physical link")
    eq(#h.accepted, 1, "old physical chain remains unaccepted")
    h.page.onReload(h.ctx)
    eq(drain(h, #spec.reads*3+1, changed), bytes(spec.reads), "current physical chain")
    eq(h.page.canSave() and complete(h, changed), true, "current profile chain ready")
  end)

  scenario(spec, "module refusal", function(eq)
    local h = prepare(spec); h.page.onClose()
    h.refuse("lib/settings_core/record_reader.lua")
    eq(pcall(h.page.wakeup, h.ctx), true, "unavailable reader handled")
    eq(pcall(h.page.build, h.ctx), true, "build is controlled")
    eq(h.page.canSave(), false, "unavailable reader cannot save")
    h.refuse(nil); h.page.wakeup(h.ctx)
    eq(drain(h, #spec.reads+1, changed), bytes(spec.reads), "reader recovers")
    eq(h.page.canSave() and complete(h, changed), true, "recovered full record")
  end)

  scenario(spec, "active save and reopened visit", function(eq)
    local h = prepare(spec); local nodes = h.editors()
    for _, node in ipairs(nodes) do if node.active == nil or node.active() then node.set(node.get() + 1); if h.ui.dirty then break end end end
    eq(h.ui.dirty, true, "current editor changed a field")
    local before = snapshot(h.ui.config)
    eq(h.page.onSave(h.ctx), true, "complete record save starts")
    h.wakePipeline()
    for _, node in ipairs(nodes) do node.set(node.get() + 2) end
    eq(snapshot(h.ui.config), before, "active save locks captured edit")
    local index = #spec.reads+1
    h.page.onClose(); h.page.wakeup(h.ctx)
    eq(#h.queue.entries, index, "replacement visit cannot read during old save")
    local statusApi = assert(loadfile(source .. "tasks/msp/api/status.lua"))()
    for _, cmd in ipairs(spec.writes) do
      do
        local status = h.queue.entries[index]
        eq(status.command, 101, "profile check preserved")
        local buf = { table.unpack(statusApi.simulatorResponse) }; buf[24] = 0
        status.processReply(status, buf); h.wakePipeline(); index = index + 1
      end
      local write = h.queue.entries[index]
      eq(write.command, cmd, "original write command")
      write.processReply(write, {}); h.wakePipeline(); index = index + 1
    end
    local behind = h.queue.entries[index]; eq(behind.command, 101, "profile checked behind the last write")
    behind.processReply(behind, behind.simulatorResponse); h.wakePipeline(); index = index + 1
    local commit = h.queue.entries[index]; eq(commit.command, 250, "EEPROM follows writes")
    h.page.wakeup(h.ctx); eq(#h.queue.entries, index, "replacement visit still waits for EEPROM")
    commit.processReply(commit, {}); h.wakePipeline()
    h.page.wakeup(h.ctx)
    eq(drain(h, index+1, changed), bytes(spec.reads), "replacement visit reads after store")
    for _, node in ipairs(nodes) do node.set(node.get() + 2) end
    eq(h.ui.dirty, false, "old visit editors cannot affect replacement")
    eq(h.page.canSave() and complete(h, changed), true, "replacement record ready")
  end)

  scenario(spec, "newer accepted cache", function(eq)
    local h = prepare(spec)
    if spec.name == "tail" then _G.rfsuite.session.pid_profile = apis[94].parse(changed[94])
    else _G.rfsuite.session.governor_profile = apis[148].parse(changed[148]) end
    eq(h.page.canSave(), false, "superseded cache requires fresh read")
    eq(h.page.onSave(h.ctx), false, "old record cannot replace newer cache")
    eq(#h.queue.entries, #spec.reads, "superseded record queues no writes")
    h.page.onReload(h.ctx)
    eq(drain(h, #spec.reads+1, changed), bytes(spec.reads), "fresh complete reread")
    eq(h.page.canSave() and complete(h, changed), true, "fresh record can save")
  end)

  scenario(spec, "partial supported governor layout", function(eq)
    local h = prepare(spec); local count = #spec.reads
    h.page.onReload(h.ctx)
    for i = 1, count-1 do reply(h, h.queue.entries[count+i], changed[spec.reads[i]]) end
    reply(h, h.queue.entries[count*2], { table.unpack(changed[148], 1, 16) })
    eq(h.page.canSave(), spec.name == "tail", "short supported layout can authorize only required PID record")
    if spec.name == "tail" then
      eq(h.ui.governorRecord, nil, "short optional profile cannot authorize governor write")
      eq(h.accepted[#h.accepted], h.queue.entries[count*2-1], "provenance belongs to prior actual PID reply")
    else
      eq(#h.accepted, 1, "short required profile cannot renew provenance")
    end
  end)
end

local tail = specs[2]
scenario(tail, "optional final fallback", function(eq)
  local h = prepare(tail); local previous = _G.rfsuite.session.governor_profile
  h.page.onReload(h.ctx)
  reply(h, h.queue.entries[4], changed[142]); local required = h.queue.entries[5]
  reply(h, required, changed[94]); local optional = h.queue.entries[6]
  optional.errorHandler(optional, "refused")
  eq(h.page.canSave() and complete(h, changed, false), true, "PID-only path accepted")
  eq(_G.rfsuite.session.governor_profile, previous, "unread optional record retained as cache only")
  eq(h.accepted[#h.accepted], required, "accepted provenance is actual last required reply")
  h.ui.config.yaw_cw_stop_gain = h.ui.config.yaw_cw_stop_gain + 1; h.ui.dirty = true
  eq(h.page.onSave(h.ctx), true, "PID-only save accepted")
  h.wakePipeline()
  local status = h.queue.entries[7]
  eq(status.command, 101, "PID-only write still checks board profile")
  local api = assert(loadfile(source .. "tasks/msp/api/status.lua"))()
  local buf = { table.unpack(api.simulatorResponse) }; buf[24] = 0
  status.processReply(status, buf); h.wakePipeline()
  local write = h.queue.entries[8]; eq(write.command, 95, "only PID profile write")
  write.processReply(write, {}); h.wakePipeline()
  local behind = h.queue.entries[9]; eq(behind.command, 101, "profile checked behind the write")
  behind.processReply(behind, behind.simulatorResponse); h.wakePipeline()
  eq(h.queue.entries[10].command, 250, "EEPROM follows PID with no governor write")
end)

local function execute(fn, at)
  local steps = 0
  local ok, err = pcall(function()
    debug.sethook(function()
      steps = steps + 1
      if steps == at then debug.sethook(); error("CPU limit", 0) end
    end, "", 1)
    fn(); debug.sethook()
  end)
  debug.sethook()
  return ok, err, steps
end

-- Every instruction of every reply, including the next admission, plus the
-- optional terminal failure. A stopped callback can be replayed safely.
for _, spec in ipairs(specs) do
  for index, command in ipairs(spec.reads) do
    local function operation()
      local h = newPage(spec)
      for i = 1, index - 1 do reply(h, h.queue.entries[i], changed[spec.reads[i]]) end
      local message = assert(h.queue.entries[index])
      return h, function() reply(h, message, changed[command]) end
    end
    local control, fn = operation(); local ok, _, count = execute(fn)
    drain(control, index+1, changed)
    equal(ok and control.page.canSave() and complete(control, changed), true, spec.name .. " " .. command .. " callback control")
    local stops, unsafe, bad = 0, 0, 0
    for at = 1, count do
      local h, operationAt = operation()
      local delivered, err = execute(operationAt, at)
      if not delivered and err == "CPU limit" then
        stops = stops + 1
        if h.page.canSave() and not (complete(h, changed) and #h.accepted > 0) then unsafe = unsafe + 1 end
        local replayed = pcall(operationAt)
        h.page.wakeup(h.ctx); drain(h, index+1, changed)
        if not replayed or not h.page.canSave() or not complete(h, changed) then bad = bad + 1 end
      else bad = bad + 1 end
    end
    equal(stops, count, spec.name .. " " .. command .. " every callback instruction stopped")
    equal(unsafe, 0, spec.name .. " " .. command .. " no partial readiness")
    equal(bad, 0, spec.name .. " " .. command .. " stopped reply recovers")
    print(spec.name .. " " .. command .. " callback stops: " .. stops)
  end
end
do
  local function operation()
    local h = newPage(tail)
    reply(h, h.queue.entries[1], changed[142]); reply(h, h.queue.entries[2], changed[94])
    local message = h.queue.entries[3]
    return h, function() message.errorHandler(message, "refused") end
  end
  local control, fn = operation(); local ok, _, count = execute(fn)
  equal(ok and control.page.canSave() and complete(control, changed, false), true, "optional failure control")
  local stopped, bad = 0, 0
  for at = 1, count do
    local h, perform = operation(); local delivered, err = execute(perform, at)
    if not delivered and err == "CPU limit" then
      stopped = stopped + 1
      local replayed = pcall(perform)
      h.page.wakeup(h.ctx)
      if not replayed or not h.page.canSave() or not complete(h, changed, false) or h.accepted[#h.accepted] ~= h.queue.entries[2] then bad = bad + 1 end
    else bad = bad + 1 end
  end
  equal(stopped, count, "every optional failure instruction stopped")
  equal(bad, 0, "stopped optional failure recovers required record and provenance")
  print("optional failure stops: " .. stopped)
end
print("Profile sequences: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
