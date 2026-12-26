-- Run the real ESC pages with recorded MSP requests and the APIs' simulator replies.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local function copy(value)
  if type(value) ~= "table" then return value end
  local result = {}
  for k, v in pairs(value) do result[k] = copy(v) end
  return result
end

local function same(actual, expected)
  if type(actual) ~= "table" or type(expected) ~= "table" then return actual == expected end
  for k, v in pairs(expected) do if not same(actual[k], v) then return false end end
  for k in pairs(actual) do if expected[k] == nil then return false end end
  return true
end

local newWorld = dofile("bin/esc/esc_page_world.lua")
local function newPage(family, apiName)
  local remembers, forgets = {}, {}
  local h = newWorld(family, { modules = {
    ["app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua"] = {
      captureRead = function() return false end,
      remember = function(session, amps, source)
        remembers[#remembers + 1] = { session = session, amps = amps, source = source }
      end,
      forget = function(session, source)
        forgets[#forgets + 1] = { session = session, source = source }
      end
    },
  } })
  h.api = assert(loadfile("src/rfsuite/tasks/msp/api/esc_parameters_" .. apiName .. ".lua"))()
  h.remembers, h.forgets = remembers, forgets
  h.pass()
  h.ui.notice = nil
  -- What a pilot would see change, or the ESC and the card: not the reader's own marks of a request that is retired.
  function h.snapshot()
    local ui = {}
    for k, v in pairs(h.ui) do if type(v) ~= "function" then ui[k] = v end end
    return copy({ ui = ui, session = _G.rfsuite.session, queued = #h.queue.entries, remembers = #remembers, rebuilds = h.rebuilds })
  end
  return h
end

local function answer(entry, bytes) entry.processReply(entry, bytes) end
local function readInitial(h)
  local entry = assert(h.queue.entries[1], "initial read missing")
  answer(entry, h.api.simulatorResponse)
  h.pass()
end

for _, spec in ipairs({ { "flrtr", "flyrotor", "cell_count" }, { "yge", "yge", "current_limit" } }) do
  local family, apiName, field = table.unpack(spec)
  local function eq(actual, expected, label) equal(actual, expected, family .. " " .. label) end
  local h = newPage(family, apiName)
  local initial = h.queue.entries[1]
  eq(initial.command, h.api.command, "initial read command")
  eq(initial.retryOnErrorReply, nil, "initial read has no error-reply retry")
  eq(h.ui.loading, true, "initial read shows loading")
  readInitial(h)
  h.page.onReload(h.ctx)
  local manual = h.queue.entries[2]
  eq(manual.command, h.api.command, "manual read command")
  eq(manual.retryOnErrorReply, nil, "manual read has no error-reply retry")
  answer(manual, h.api.simulatorResponse)
  h.pass()

  local parsed = assert(h.api.parse(h.api.simulatorResponse))
  h.ui.config[field] = parsed[field] + 1
  h.ui.dirty = true
  eq(h.page.onSave(h.ctx), true, "save accepted after read")
  local write = h.queue.entries[3]
  eq(write.command, h.api.writeCommand, "save queues write command")
  eq(write.isWrite, true, "save classified as write")
  eq(assert(h.api.parse(write.payload))[field], parsed[field] + 1, "write carries edited value")
  local rememberedBefore = #h.remembers
  answer(write, {})
  h.pass()
  eq(#h.queue.entries, 4, "post-save read queued next")
  local readback = h.queue.entries[4]
  if readback then
    eq(readback.command, h.api.command, "post-save read command")
    eq(readback.retryOnErrorReply, true, "post-save read retries error replies")
    eq(h.ui.loading, false, "post-save read has no loading overlay")
    eq(h.ui.saving, false, "write success clears saving")
    eq(h.ui.dirty, false, "write success clears dirty")
    eq(h.ui.progress, 100, "post-save read keeps completed progress")
    eq(h.ui.runtime.readComplete, false, "until it has arrived the page has no accepted block")
    eq(#h.remembers, rememberedBefore, "write success does not remember unconfirmed limit")
    eq(h.page.onSave(h.ctx), false, "save refused until read-back arrives")
    eq(#h.queue.entries, 4, "pending read-back prevents another write")
    answer(readback, h.api.simulatorResponse)
    h.pass()
    eq(h.ui.config[field], parsed[field], "read-back replaces edited value with reply")
    eq(h.ui.runtime.readPending, false, "read-back clears pending")
    eq(h.ui.runtime.readComplete, true, "read-back gives the page its block")
    if family == "yge" then
      eq(#h.remembers, rememberedBefore + 1, "read-back remembers current limit")
      local remembered = h.remembers[#h.remembers]
      eq(remembered.session, _G.rfsuite.session, "remember uses current session")
      eq(remembered.amps, parsed.current_limit / 100, "remember uses read-back amps")
      eq(remembered.source, "yge", "remember uses YGE source")
      eq(#h.forgets, 0, "a real limit forgets nothing")

      -- A read-back of no limit forgets instead of remembering, and one too short to carry the
      -- field does neither, though its parse reads the missing field as 0.
      local function readBack(reply)
        h.page.onReload(h.ctx)
        answer(h.queue.entries[#h.queue.entries], reply)
        h.pass()
      end
      local rememberedNow = #h.remembers
      local zero = { table.unpack(h.api.simulatorResponse) }
      zero[57], zero[58] = 0, 0
      readBack(zero)
      eq(h.ui.config.current_limit, 0, "a reported 0 is what the page holds")
      eq(#h.forgets, 1, "a reported 0 forgets")
      eq(h.forgets[1].source, "yge", "forget uses YGE source")
      eq(#h.remembers, rememberedNow, "a reported 0 is not remembered")
      readBack({ table.unpack(h.api.simulatorResponse, 1, 56) })
      eq(#h.forgets, 1, "a block too short to carry the limit forgets nothing")
      eq(#h.remembers, rememberedNow, "a block too short to carry the limit remembers nothing")
      -- Its missing bytes were read as zeros, and a write is the whole block.
      local queued = #h.queue.entries
      eq(h.page.onSave(h.ctx), false, "a block that ended before its own length is not written back")
      eq(#h.queue.entries, queued, "and nothing is queued for it")
      readBack(h.api.simulatorResponse)
    end
    eq(h.page.onSave(h.ctx), true, "save accepted after read-back")
  end

  -- The reader alone says whether the page has an accepted block; the values on the page are not enough.
  h = newPage(family, apiName)
  readInitial(h)
  h.ui.runtime.readComplete = false
  eq(h.page.onSave(h.ctx), false, "save refused without an accepted block")
  eq(#h.queue.entries, 1, "and nothing is written")
  eq(h.ui.parsedCache ~= nil, true, "refused save retains the values shown")
  h.ui.runtime.readComplete = true
  eq(h.page.onSave(h.ctx), true, "save accepted with the same block once it is accepted")
  eq(#h.queue.entries, 2, "and it is written")

  -- Keep dependencies loaded here: a nil runtime alone must prevent every side effect.
  for _, kind in ipairs({ "write reply", "write error", "read reply", "read error" }) do
    h = newPage(family, apiName)
    local entry = h.queue.entries[1]
    if string.match(kind, "^write") then
      readInitial(h)
      assert(h.page.onSave(h.ctx))
      entry = h.queue.entries[2]
    end
    h.ui.runtime = nil
    local before = h.snapshot()
    local ok = pcall(function()
      if string.match(kind, "error$") then entry.errorHandler(entry)
      else answer(entry, string.match(kind, "^read") and h.api.simulatorResponse or {}) end
    end)
    eq(ok, true, "late " .. kind .. " does not raise")
    eq(same(h.snapshot(), before), true, "late " .. kind .. " changes nothing")
  end

  -- Closing also releases the API module; callbacks must return before using it.
  for _, kind in ipairs({ "read reply", "read error" }) do
    h = newPage(family, apiName)
    local entry = h.queue.entries[1]
    h.page.onClose()
    eq(h.ui.runtime, nil, "close releases runtime")
    local before = h.snapshot()
    local ok = pcall(function()
      if kind == "read error" then entry.errorHandler(entry)
      else answer(entry, h.api.simulatorResponse) end
    end)
    eq(ok, true, "closed-page " .. kind .. " does not raise")
    eq(same(h.snapshot(), before), true, "closed-page " .. kind .. " changes nothing")
  end
end

-- A value changed while the ESC is read again behind a save: it stands, on the block that was read and not on the one before.
do
  local h = newPage("flrtr", "flyrotor")
  readInitial(h)
  h.ui.dirty = true
  equal(h.page.onSave(h.ctx), true, "first save")
  answer(h.queue.entries[2], {})
  h.pass()
  h.ui.config.cell_count = 9
  h.ui.dirty = true
  local reply = { table.unpack(h.api.simulatorResponse) }
  reply[22] = 99 -- the low byte of throttle_min, which the page does not show
  answer(h.queue.entries[3], reply)
  h.pass()
  equal(h.ui.config.cell_count, 9, "the change stands")
  equal(h.page.hasUnsavedChanges(), true, "and is not saved yet")
  equal(h.page.onSave(h.ctx), true, "the next save is taken")
  local payload = h.queue.entries[4].payload
  equal(payload[22], 99, "with the byte the ESC has now")
  equal(h.api.parse(payload).cell_count, 9, "and the change")
end

if failures > 0 then
  error("ESC read-back after save: " .. failures .. " of " .. checks .. " assertions failed")
end
print("ESC read-back after save: " .. checks .. " assertions passed")
