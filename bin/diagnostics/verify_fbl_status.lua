-- FBL Status shows what it has read, on the link it was read on, and nothing else: "OK" for the arming flags is an answer
-- of the flight controller, never the lack of one. The real page and its real API modules, with a queue that answers when told.
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local RTC, STATUS, FLASH = 247, 101, 70
local prefix = "/SCRIPTS/RFSUITE/core/"
local now = 0
_G.SMLSIZE, _G.RIGHT = 0, 0
_G.getTime = function() return now * 100 end
_G.rfsuite = { palette = {}, session = {}, paths = dofile("src/rfsuite/lib/paths.lua") }

local queue = { sent = {} }
function queue:add(message) self.sent[#self.sent + 1] = message end
local msp = { queue = queue }

local notices = {}
local stubs = {
  ["tasks/msp/runtime.lua"] = { getState = function() return msp end },
  ["ui/controls.lua"] = {},
  ["ui/loading_overlay.lua"] = {
    append = function(children) children.loading = true end,
    appendNotice = function(_, notice) notices[#notices + 1] = notice end,
  },
  ["app/pages/settings/common.lua"] = { pageT = function() return function(_, _, fallback) return fallback end end },
}
_G.loadScript = function(path)
  assert(string.sub(path, 1, #prefix) == prefix, "unexpected path: " .. path)
  local name = string.sub(path, #prefix + 1)
  if stubs[name] then return function() return stubs[name] end end
  return assert(loadfile("src/rfsuite/" .. name))
end

local rebuilds = 0
local function newPage()
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("src/rfsuite/app/pages/tools/diagnostics/fblstatus/page.lua"))()
  return assert(loadfile("bin/settings_core/page_host.lua"))()(page)
end

-- One build: the rows by their label, or nil while the read is shown in their place.
local function rows(page)
  local children, out = {}, {}
  page.build({ children = children, x = 0, y = 0, w = 480, h = 300, requestRebuild = function() rebuilds = rebuilds + 1 end })
  if children.loading then return nil end
  for i = 1, #children - 1 do
    if children[i].type == "label" and children[i + 1].type == "label" then out[children[i].text] = children[i + 1].text end
  end
  return out
end

local function connect()
  msp.link = { up = true, cleaned = true }
  _G.rfsuite.session.fblConnected = true
end

local function le(value, bytes)
  local out = {}
  for i = 1, bytes do out[i] = value % 256; value = math.floor(value / 256) end
  return out
end
local function statusReply(flags, load, cpu)
  local buf = {}
  local function put(value, bytes) for _, b in ipairs(le(value, bytes)) do buf[#buf + 1] = b end end
  put(500, 2) put(125, 2) put(35, 2) put(0, 4) put(0, 1) put(load, 2) put(cpu, 2) put(0, 1) put(26, 1) put(flags, 4)
  put(0, 1) put(0, 1) put(0, 1) put(6, 1) put(0, 1) put(6, 1) put(1, 1) put(4, 1) put(1, 1)
  return buf
end
local function flashReply(free)
  local buf = { 3 }
  for _, value in ipairs({ 1000, 4000000, 4000000 - free }) do for _, b in ipairs(le(value, 4)) do buf[#buf + 1] = b end end
  return buf
end
local function rtcReply(day) return { 234, 7, 12, day, 18, 30, 0, 0, 0 } end

-- Answers what has been asked: `replies` by command, and a request without one has failed after its last try.
local function answer(replies, asked)
  asked = asked or queue.sent
  if asked == queue.sent then queue.sent = {} end
  for _, message in ipairs(asked) do
    local reply = replies[message.command]
    if reply then message:processReply(reply) else message:errorHandler() end
  end
end

local GOOD = { [RTC] = rtcReply(24), [STATUS] = statusReply(0, 312, 145), [FLASH] = flashReply(2000) }
local NONE = {}

local function scenario(name, fn)
  queue.sent, notices, rebuilds = {}, {}, 0
  now = now + 1000
  connect()
  local ok, err = pcall(fn, name)
  if not ok then equal("error: " .. tostring(err), "completed", name) end
end

local function allUnread(shown, name)
  shown = shown or {}
  for _, label in ipairs({ "Date", "Time", "Arming Flags", "Dataflash Free", "Real-time Load", "CPU Load" }) do
    equal(shown[label], "-", name .. ", " .. label)
  end
end

scenario("everything read", function(name)
  local page = newPage()
  equal(rows(page), nil, name .. ": the read is shown first")
  answer(GOOD)
  local shown = rows(page)
  equal(shown["Date"], "2026-12-24", name .. ", Date")
  equal(shown["Time"], "18:30:00", name .. ", Time")
  equal(shown["Arming Flags"], "OK", name .. ", Arming Flags")
  equal(shown["Dataflash Free"], "2.0 KB", name .. ", Dataflash Free")
  equal(shown["Real-time Load"], "31.2%", name .. ", Real-time Load")
  equal(shown["CPU Load"], "14.5%", name .. ", CPU Load")
  equal(#queue.sent, 0, name .. ": asked once")
end)

scenario("something blocks arming", function(name)
  local page = newPage()
  rows(page)
  answer({ [STATUS] = statusReply(0x80, 312, 145) })
  equal(rows(page)["Arming Flags"], "0x00000080", name)
end)

scenario("the flags were not read", function(name)
  local page = newPage()
  rows(page)
  answer({ [RTC] = GOOD[RTC], [FLASH] = GOOD[FLASH] })
  local shown = rows(page)
  equal(shown["Arming Flags"], "-", name)
  equal(shown["CPU Load"], "-", name .. ", CPU Load")
  equal(shown["Date"], "2026-12-24", name .. ": what was read stays")
end)

scenario("Reload fails", function(name)
  local page = newPage()
  rows(page)
  answer(GOOD)
  rows(page)
  page.onReload()
  answer(NONE)
  allUnread(rows(page), name)
end)

scenario("the next visit fails", function(name)
  local page = newPage()
  rows(page)
  answer(GOOD)
  rows(page)
  page.closePage()
  rows(page)
  answer(NONE)
  allUnread(rows(page), name)
end)

scenario("another flight controller while the page is open", function(name)
  local page = newPage()
  rows(page)
  answer(GOOD)
  rows(page)
  -- The link goes: its figures go with it, and nothing is asked of a flight controller that is not there.
  msp.link, _G.rfsuite.session.fblConnected, rebuilds = { up = false }, false, 0
  page.wakeup()
  equal(rebuilds, 1, name .. ": the lost link is drawn")
  allUnread(rows(page), name .. ", link lost")
  equal(#queue.sent, 0, name .. ": nothing asked without a flight controller")
  page.wakeup()
  equal(rebuilds, 1, name .. ": drawn once")
  -- It comes back, and is read by itself.
  msp.link.up, msp.link.cleaned, _G.rfsuite.session.fblConnected = true, true, true
  page.wakeup()
  equal(rebuilds, 2, name .. ": the new link is drawn")
  equal(rows(page), nil, name .. ": read again")
  answer({ [STATUS] = statusReply(0x4, 100, 100) })
  local shown = rows(page)
  equal(shown["Arming Flags"], "0x00000004", name .. ", Arming Flags")
  equal(shown["Date"], "-", name .. ", Date")
end)

scenario("an answer of the former link comes late", function(name)
  local page = newPage()
  rows(page)
  local former = queue.sent
  queue.sent = {}
  connect() -- another link at once
  page.wakeup()
  equal(rows(page), nil, name .. ": read on the new link")
  local asked = queue.sent
  equal(#asked, 3, name .. ": all three asked again")
  answer(GOOD, former)
  equal(rows(page), nil, name .. ": it does not end the new read")
  answer(NONE, { asked[1], asked[2] })
  equal(rows(page), nil, name .. ": nor does it count for one of its answers")
  answer(NONE, { asked[3] })
  allUnread(rows(page), name)
end)

scenario("a status answer that ends before the flags", function(name)
  local page = newPage()
  rows(page)
  local short = {}
  for i = 1, 17 do short[i] = GOOD[STATUS][i] end
  answer({ [RTC] = GOOD[RTC], [STATUS] = short, [FLASH] = GOOD[FLASH] })
  equal(rows(page)["Arming Flags"], "-", name)
end)

scenario("a status answer with further mode bytes", function(name)
  local page = newPage()
  rows(page)
  local other = statusReply(0x4, 312, 145)
  other[16] = 5
  for _ = 1, 5 do table.insert(other, 17, 0) end
  answer({ [RTC] = GOOD[RTC], [STATUS] = other, [FLASH] = GOOD[FLASH] })
  equal(rows(page)["Arming Flags"], "-", name)
end)

scenario("the link is gone and the session does not know yet", function(name)
  local page = newPage()
  rows(page)
  answer(GOOD)
  rows(page)
  msp.link = { up = false }
  page.wakeup()
  allUnread(rows(page), name)
  page.onReload()
  equal(#queue.sent, 0, name .. ": nothing asked, also with Reload")
end)

scenario("Reload without a flight controller", function(name)
  local page = newPage()
  rows(page)
  answer(GOOD)
  rows(page)
  msp.link, _G.rfsuite.session.fblConnected = { up = false }, false
  page.wakeup()
  rows(page)
  page.onReload()
  equal(#queue.sent, 0, name .. ": nothing asked")
  now = now + 13
  page.wakeup()
  allUnread(rows(page), name)
  equal(#notices, 0, name .. ": and nothing said")
  msp.link.up, msp.link.cleaned, _G.rfsuite.session.fblConnected = true, true, true
  page.wakeup()
  equal(rows(page), nil, name .. ": read once there is one")
  equal(#queue.sent, 3, name .. ": all three asked")
end)

scenario("no answer at all", function(name)
  local page = newPage()
  rows(page)
  local asked = #queue.sent
  now = now + 13
  page.wakeup()
  rows(page)
  equal(#notices, 1, name .. ": the reason is shown")
  equal(#queue.sent, asked, name .. ": and not asked again behind it")
  if notices[1] then notices[1].press() end
  allUnread(rows(page), name)
  page.onReload()
  equal(#queue.sent, asked + 3, name .. ": Reload asks again")
end)

print("FBL status: " .. checks .. " checks, " .. failures .. " failures")
os.exit(failures == 0 and 0 or 1)
