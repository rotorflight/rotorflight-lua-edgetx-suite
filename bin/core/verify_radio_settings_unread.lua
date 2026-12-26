-- The radio-wide settings file is written only from settings that were read from it.
--
-- Run at the repository root with Lua 5.3:  lua5.3 bin/core/verify_radio_settings_unread.lua
-- Exit status 0: every check passed and every control was valid; 1: a check failed or a control
-- was void. Each failure is a line starting with FAIL.
--
-- The real dashboard runtime and the real hosted tool (ui/home.lua with Settings > General) run over
-- the accounting stubs, with the card on the desktop file system. The pilot's file holds values that
-- are not the declared defaults. Faults on the load:
--   UNREAD   the card lists the file and refuses to open it (config_store's `unread`);
--   SILENT   the card answers neither open nor fstat for it;
--   STOP     a line hook raises "CPU limit" once at the Nth executed suite line of the load, for
--            every N the load reaches (the data chunk included), as the radio's instruction limit does.
-- `transient` faults hold only for the first load, `persistent` ones for the first 10 s of the clock.
--
-- Per leg the file is compared, as a whole text, with what the pilot had on the card: a save of
-- settings that were not read is answered false, "unread", and leaves the card as it was, with no
-- temporary file beside it. Settings that were read are saved with the pilot's values. Afterwards the
-- save goes through: the dashboard has read the file again on its own within a few looks, and the
-- tool reads it when it is opened again. The dashboard's first-start tile writes once per start: a
-- tile save refused while the fault holds is not retried, so after a persistent fault a second writer
-- saves the table the dashboard then holds.
--
-- Every save's answer is checked, not only the file at the end, and the first-start tile's own save
-- has to be the one that writes the tile's key wherever no fault holds when it saves. A DECLARED leg
-- waives only what the save it declares does.
--
-- Guards that hold before and after the rule: a fresh card (no file) is written by the dashboard and by
-- the tool, twice in one session; a first save cut off in its temporary file does not stop the next
-- one; a card that carries only the former file is read and written; a file that does not compile gives
-- the defaults and is replaced; a zero-byte settings or former file is read once, not again and again.
-- A card silent at the load cannot be told from a fresh card: a save before the next read writes the
-- defaults over its settings, which is declared, while the dashboard alone reads the file again once the
-- card lists it and its tile then saves the pilot's values. An empty former file is a fresh card and its
-- first file is written. A persistent fault does not drop and rebuild the theme at each
-- look. The background
-- decoder (src/functions/rfsbg.lua) reads again after a load whose data chunk was stopped.

local nativeOpen, nativeRead, nativeWrite, nativePrint = io.open, io.read, io.write, print
local getenv = os.getenv
-- Keep the accounting stubs' private card inside the checkout.
os.getenv = function(key) return key == "TMPDIR" and "." or getenv(key) end
local Stubs = assert(loadfile("bin/accounting/stubs/edgetx.lua"))()
os.getenv = getenv
local FC = assert(loadfile("bin/accounting/stubs/fc.lua"))()
local cardOpen = io.open
local PREF = "/SCRIPTS/RFSUITE/user/preferences.lua"
local LEGACY = "/SCRIPTS/RFSUITE/user/preferences.ini"
local USER = "/SCRIPTS/RFSUITE/user"
local physical = Stubs.cardRoot .. "/RFSUITE/user/preferences.lua"
local version = assert(loadfile("src/rfsuite/lib/version.lua"))().VERSION
local pilotReads = dofile("bin/settings_core/pilot_reads.lua")
local UNREAD_TEXT = "could not be read from the SD card"
local failures, voids, declared = 0, 0, 0
local summaries = {}

-- A compact valid preferences file with declared non-default values in three sections.
local seed = 'return {\n  general = { color_scheme = "dark" },\n  dashboard = { theme_per_phase = true },\n' ..
  '  developer = { precompile = false },\n}\n-- generation 1 \n'
local seedTable = assert(load(seed, "=seed", "t", {}))()
local LEGACY_TEXT = "[general]\ncolor_scheme=dark\n[dashboard]\ntheme_per_phase=true\n[developer]\nprecompile=false\n"

local function fail(label)
  failures = failures + 1
  nativePrint("FAIL " .. label)
end

local function bytes(path)
  local f = nativeOpen(path, "rb")
  if not f then return nil end
  local body = f:read("*a")
  f:close()
  return body
end

local function write(path, body)
  local f = assert(cardOpen(path, "wb"))
  assert(f:write(body))
  assert(f:close())
end

local function casePath(path)
  return type(path) == "string" and string.gsub(path, "^SCRIPTS:", "/SCRIPTS") == PREF
end

local function activeFault(c)
  local t = getTime()
  return c.kind == "transient" and c.inStoreLoad or c.kind == "persistent" and t < 1000
    or c.kind == "late" and t >= 300 and t < 1000
end

local function raw(body)
  local chunk = body and load(body, "=card readback", "t", {})
  local ok, value = false, nil
  if chunk then ok, value = pcall(chunk) end
  return ok and type(value) == "table" and value or nil
end

-- Whether a table read back from the card holds every value of the pilot's file.
local function keeps(t)
  if type(t) ~= "table" then return false end
  for section, values in pairs(seedTable) do
    if type(t[section]) ~= "table" then return false end
    for k, v in pairs(values) do
      if t[section][k] ~= v then return false end
    end
  end
  return true
end

local TMP = PREF .. ".tmp"
local tmpPhysical = physical .. ".tmp"
local iniPhysical = Stubs.cardRoot .. "/RFSUITE/user/preferences.ini"
local CORE = "/SCRIPTS/RFSUITE/core"
-- A first save cut off while it wrote its temporary file: content, and no generation line.
local CUT_TEXT = 'return {\n  general = { color_scheme = "light" },\n'

local function norm(path)
  if type(path) ~= "string" then return nil end
  return (string.gsub(path, "^SCRIPTS:", "/SCRIPTS"))
end

-- What a silent card does not answer: the settings file, its temporary name and the former file.
local function silentPath(path)
  local p = norm(path)
  return p == PREF or p == TMP or p == LEGACY
end

local function cardState()
  return { bytes(physical), bytes(tmpPhysical), bytes(iniPhysical) }
end

local function world(c)
  io.open, io.read, io.write, print = cardOpen, nativeRead, nativeWrite, nativePrint
  Stubs.install(".")
  FC.install(Stubs)
  Stubs.reset()
  FC.reset()
  if c.tool then Stubs.installTool() end
  _G.TINSIZE = _G.TINSIZE or 0x500
  LCD_W, LCD_H = 480, 320
  local read, stat = io.read, fstat
  local handles = setmetatable({}, { __mode = "k" })
  c.handles = handles

  -- Windows text mode expands LF to CRLF, unlike the radio's FatFs. The store
  -- checks the written byte count, so use binary mode for every open here.
  io.open = function(path, mode)
    mode = mode or "r"
    local reading = string.sub(mode, 1, 1) == "r"
    local target = casePath(path) and reading
    local hidden = c.fault == "silent" and reading and silentPath(path)
    if target then
      c.opens = c.opens + 1
      if c.loading then c.loadOpens = c.loadOpens + 1 end
    end
    if (target or hidden) and c.fault and activeFault(c)
        and (c.kind == "persistent" or c.kind == "late" or c.fault == "silent" or c.denied < 2) then
      c.denied = c.denied + 1
      return nil, "card refused read"
    end
    if not string.find(mode, "b", 1, true) then mode = mode .. "b" end
    local f, err, code = cardOpen(path, mode)
    if target and f then handles[f] = true end
    return f, err, code
  end
  io.read = function(f, n)
    if handles[f] then
      c.reads = c.reads + 1
      if c.loading then c.loadReads = c.loadReads + 1 end
    end
    return read(f, n)
  end
  -- Directory entries come from the physical card independently of read refusal.
  -- The accounting stub otherwise returns a constant (nil by default) for these.
  fstat = function(path)
    if casePath(path) then c.stats = c.stats + 1 end
    -- A silent card answers no look at the settings' files, and none at the suite's own folder
    -- while the store reads.
    if c.fault == "silent" and activeFault(c) and (silentPath(path) or (path == CORE and c.inStoreLoad)) then
      if casePath(path) then c.hidden = c.hidden + 1 end
      return nil
    end
    if type(path) == "string" and string.sub(path, 1, #USER + 1) == USER .. "/" then
      local f = nativeOpen(Stubs.cardRoot .. string.sub(path, #"/SCRIPTS" + 1), "rb")
      if not f then return nil end
      local size = f:seek("end")
      f:close()
      if casePath(path) and activeFault(c) and size > 0 then c.listed = c.listed + 1 end
      return { size = size, time = { year = 2026, mon = 1, day = 1, hour = 0, min = 0, sec = 0 } }
    end
    return stat(path)
  end
  -- Seed the same card before every run. Only files this check makes are reset.
  for _, path in ipairs({ PREF, TMP, LEGACY, LEGACY .. ".bak", USER .. "/reload.req" }) do os.remove(path) end
  c.fixture, c.pilot = nil, false
  if c.legacy then
    write(LEGACY, LEGACY_TEXT)
    c.pilot = true
  elseif c.fullTmp then
    write(TMP, seed)
    c.pilot = true
  elseif c.cutTmp then
    write(TMP, CUT_TEXT)
  elseif c.zeroLua then
    write(PREF, "")
  elseif c.zeroIni then
    write(LEGACY, "")
  elseif not c.fresh then
    c.fixture = c.broken and string.gsub(seed, "return {", "return { @", 1) or seed
    c.pilot = not c.broken
    write(PREF, c.fixture)
    assert(bytes(physical) == c.fixture, "fixture did not reach the card byte for byte")
  end
  write(USER .. "/precompiled.txt", version)
  return assert(_G.rfsuite.require("lib/preferences.lua"))
end

local function find(fn, wanted, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local nested = {}
  for i = 1, 200 do
    local name, value = debug.getupvalue(fn, i)
    if not name then break end
    if name == wanted then return value end
    if type(value) == "function" then nested[#nested + 1] = value end
  end
  for _, value in ipairs(nested) do
    local found = find(value, wanted, seen)
    if found ~= nil then return found end
  end
end

local function instrument(prefs, c)
  local realLoad, realSave = prefs.load, prefs.save
  local store = assert(find(realLoad, "store"))
  local storeLoad = store.load
  -- Capture the info the real store returns, without changing what the library receives.
  store.load = function(...)
    -- Root lookup also probes the filename. A transient fault starts at the
    -- actual store read, so those probes cannot consume its two refusals.
    c.inStoreLoad = c.loading
    local data, info = storeLoad(...)
    c.inStoreLoad = false
    if c.loading then c.unread, c.loadError = info.unread, info.error end
    return data, info
  end
  prefs.load = function(...)
    c.loads = c.loads + 1
    if c.loads ~= 1 then return realLoad(...) end
    c.loading = true
    if c.stop then
      debug.sethook(function(_, line)
        local source = debug.getinfo(2, "S").source
        -- The stubs stand for firmware C calls; count suite Lua and the data chunk.
        if string.find(source, "src/rfsuite/", 1, true) or source == "=preferences" then
          c.events = c.events + 1
          if c.events == c.stop or (c.stop == "chunk" and source == "=preferences") then
            c.raises = c.raises + 1
            local site = string.gsub(source, "^@%./", "")
            site = string.gsub(site, "^@", "")
            site = string.gsub(site, "^=preferences$", "preferences.lua")
            c.site = site .. ":" .. line
            debug.sethook()
            error("CPU limit", 0)
          end
        end
      end, "l")
    end
    local ok, data, found = pcall(realLoad, ...)
    debug.sethook()
    c.loading, c.inStoreLoad = false, false
    c.loadReturned = ok
    c.opensAfterLoad = c.opens
    -- An interrupted reader may have abandoned a desktop file handle. Release it
    -- before a FAT-style rename so host file sharing does not decide the result.
    for f in pairs(c.handles) do if io.type(f) == "file" then f:close() end end
    if not ok then error(data, 0) end
    return data, found
  end
  -- Every save's answer is kept, with who made it and what it left on the card.
  prefs.save = function(data, ...)
    c.saves = c.saves + 1
    local before = cardState()
    local ok, err, disposition = realSave(data, ...)
    c.saveOK, c.saveError = ok, err
    local a = { ok = ok, err = err, by = c.saving or "runtime", at = getTime(),
      tile = type(data) == "table" and type(data.dashboard) == "table" and data.dashboard.standby_intro_seen == true }
    c.answers[#c.answers + 1] = a
    if ok then
      a.kept = keeps(raw(bytes(physical)))
      if a.by == "runtime" and a.tile then c.tileWrote = true end
    else
      c.refusedSaves = c.refusedSaves + 1
      if err == "unread" then c.unreadAnswers = c.unreadAnswers + 1 end
      local after = cardState()
      a.changed = after[1] ~= before[1] or after[2] ~= before[2] or after[3] ~= before[3]
    end
    return ok, err, disposition
  end
  return realLoad
end

-- The table the widget holds once it holds the pilot's values, and when that happened.
local function watchHeal(c, widget)
  local p = widget.preferences
  if c.healAt == nil and type(p) == "table" and p ~= c.initial and p.general and p.general.color_scheme == "dark" then
    c.healAt = getTime()
  end
end

local function dashboard(c)
  local Runtime = assert(loadfile("src/rfsuite/widgets/dashboard/runtime.lua"))()
  -- Builds and theme drops between 3 s and 10 s, after the tile has closed.
  local realBuild = lvgl.build
  c.windowBuilds, c.windowDrops = 0, 0
  lvgl.build = function(...)
    local t = getTime()
    if t >= 300 and t < 1000 then c.windowBuilds = c.windowBuilds + 1 end
    return realBuild(...)
  end
  local widget = Runtime.new({ x = 0, y = 0, w = 480, h = 270 }, {})
  c.widget, c.initial = widget, widget.preferences
  c.initialDark = type(c.initial) == "table" and c.initial.general and c.initial.general.color_scheme == "dark"
  widget.state.fblConnected, widget.state.armed = false, false
  widget.state.hadInflightFlight, widget.flightMode = false, "preflight"
  local Preferences = _G.rfsuite.require("lib/preferences.lua")
  -- Another writer of the widget's table (the in-flight screen saves it whole) before the widget's
  -- first look at the file.
  if c.early then
    c.saving = "early"
    Preferences.save(widget.preferences)
    c.saving = nil
  end
  -- Settings marked as not read are not read again on their own (widgets/dashboard/runtime.lua): the
  -- widget keeps refusing their save after the card answers again, until another save moves the reload
  -- request. That save is the tool's, here through the same module in the same state, after the fault:
  -- at 1.1 s for a fault of the load alone (after the widget's first look, which takes the files as
  -- its baseline and would swallow an earlier move), at 12 s for one that lasts 10 s (with the widget's own save
  -- tried once more at 11 s, which must still be refused).
  if c.early and type(widget.preferences) == "table" and widget.preferences.loadError ~= nil then
    c.toolAt = c.kind == "persistent" and 1200 or 110
    c.probeAt = c.kind == "persistent" and 1100 or nil
  end
  local function pass(event, n)
    for _ = 1, n do
      Stubs.tick()
      local now = getTime()
      if c.probeAt and not c.probed and now >= c.probeAt then
        c.probed = true
        c.saving = "widget after the fault"
        local p = widget.preferences
        Preferences.save(p)
        c.probeOK, c.probeErr = c.saveOK, c.saveError
        c.saving = nil
      end
      if c.toolAt and not c.toolSaved and now >= c.toolAt then
        c.toolSaved = true
        c.saving = "tool"
        local fromCard = Preferences.load()
        Preferences.save(fromCard)
        c.saving = nil
      end
      -- Another writer's save moves the reload request (a signal for the widget's next look).
      if c.bumpAt and not c.bumped and getTime() >= c.bumpAt then
        c.bumped = true
        write(USER .. "/reload.req", "xxx")
      end
      local had = widget.theme ~= nil
      local loadsBefore = c.loads
      widget:refresh(event, nil)
      local t = getTime()
      if had and widget.theme == nil and t >= 300 and t < 1000 then c.windowDrops = c.windowDrops + 1 end
      if t >= 300 and t < 1000 then c.windowLoads = (c.windowLoads or 0) + (c.loads - loadsBefore) end
      watchHeal(c, widget)
    end
  end
  if c.noClose then
    -- Nothing saves: only what the widget reads on its own over 10 s.
    pass(nil, 100)
    c.clock = getTime()
    return
  end
  pass(nil, 12)
  c.tileShown = widget._standbyIntroShown == true
  -- As in the first-start check: the first fullscreen visit closes the tile.
  pass(0, 12)
  pass(nil, c.kind == "persistent" and 200 or 100)
  c.replacedAfter = widget.preferences ~= c.initial
  -- The tile writes once per start. Where its save came while the fault held, a second writer
  -- saves the table the widget holds now.
  local tile = raw(bytes(physical))
  if not (tile and tile.dashboard and tile.dashboard.standby_intro_seen == true) then
    c.secondWriter = true
    local p = widget.preferences
    if type(p) == "table" then
      p.dashboard = type(p.dashboard) == "table" and p.dashboard or {}
      p.dashboard.standby_intro_seen = true
    end
    c.saving = "second"
    Preferences.save(p)
    c.saving = nil
  end
  c.clock = getTime()
end

local function openTool(c)
  local Home = assert(loadfile("src/rfsuite/ui/home.lua"))()
  Home.init({ hosted = true })
  local state = assert(find(Home.run, "state"), "home state missing")
  assert(state.preferences == _G.rfsuite.preferences, "tool did not publish its loaded preferences")
  local context = assert(find(Home.run, "buildPageContext"), "home page context missing")()
  assert(context.preferences == state.preferences and context.savePreferences == _G.rfsuite.savePreferences,
    "page context does not use home performSave")
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile("src/rfsuite/app/pages/settings/general/page.lua"))())
  context.children, context.x, context.y, context.w = {}, 0, 40, 480
  context.requestRebuild = function() end
  context.reportSave = function(result) c.pageReport, c.pageMessage = result.ok, pilotReads(result) end
  page.build(context)
  local toggle
  for _, node in ipairs(context.children) do
    if node.type == "toggle" then toggle = node; break end
  end
  assert(toggle, "General page's first switch (Confirm on Save) was unavailable")
  return Home, page, context, toggle
end

local function tool(c)
  local Home, page, context, toggle = openTool(c)
  assert(toggle.get() == true, "General page's first switch (Confirm on Save) was not on")
  toggle.set(false)
  assert(toggle.get() == false, "General page setter did not change Confirm on Save")
  c.pageMessage = nil
  page.onSave(context)
  c.firstOK, c.firstErr, c.firstMessage = c.saveOK, c.saveError, c.pageMessage
  if c.fresh then
    -- A second save in the same session.
    c.chosen = true
    toggle.set(c.chosen)
    page.onSave(context)
    c.secondSession = false
  else
    if c.kind == "persistent" then
      for _ = 1, 100 do Stubs.tick(); Home.run(0) end
    end
    -- Closed and opened again: a fresh tool reads the file, and its save goes through.
    local _, page2, context2, toggle2 = openTool(c)
    -- A page writes only what was changed, so the switch is turned over from what it shows.
    c.chosen = toggle2.get() ~= true
    toggle2.set(c.chosen)
    page2.onSave(context2)
    c.secondSession = true
  end
  c.clock = getTime()
end

local function evidence(c, cleanLoad)
  c.fault, c.loading, c.inStoreLoad = nil, false, false
  local body = bytes(physical)
  local t = raw(body)
  local loaded, found = cleanLoad()
  c.finalKept = keeps(t) and keeps(loaded)
  if c.tool then
    local want = c.chosen
    c.written = found == true and t ~= nil and t.general and t.general.save_confirm == want
      and loaded.general and loaded.general.save_confirm == want
  else
    c.written = found == true and t ~= nil and t.dashboard and t.dashboard.standby_intro_seen == true
      and loaded.dashboard and loaded.dashboard.standby_intro_seen == true
  end
  c.written = c.written == true
  c.tmpAtEnd = bytes(tmpPhysical) ~= nil
  c.verified = body == bytes(physical) and found == true
  local said = {}
  for i, a in ipairs(c.answers) do
    said[i] = string.format("%s@%.1f=%s%s", a.by, a.at / 100, a.ok and "ok" or tostring(a.err), a.changed and "!" or "")
  end
  c.details = string.format("answers=[%s] tileWrote=%s secondWriter=%s " ..
    "opens=%d reads=%d loadOpens=%d loadReads=%d denied=%d stats=%d listed=%d hidden=%d raises=%d " ..
    "unread=%s loadError=%s loads=%d tileShown=%s replacedAfter=%s healAt=%s builds3-10s=%s drops3-10s=%s clock=%.1fs",
    table.concat(said, ","), tostring(c.tileWrote), tostring(c.secondWriter),
    c.opens, c.reads, c.loadOpens, c.loadReads,
    c.denied, c.stats, c.listed, c.hidden, c.raises, tostring(c.unread), tostring(c.loadError), c.loads,
    tostring(c.tileShown), tostring(c.replacedAfter), c.healAt and string.format("%.1fs", c.healAt / 100) or "-",
    tostring(c.windowBuilds), tostring(c.windowDrops), (c.clock or 0) / 100)
end

-- What the leg's evidence says against the rule, as { text, guard, declared } records. A guard
-- problem is one the rule does not decide: the pilot's values lost, a later save that did not write,
-- a card changed by a refused save or left with a temporary file. A declared one comes from the save
-- a declared case is about, and only a declared leg waives it.
local function problems(c)
  local out = {}
  local function add(s, guard, declaredPart)
    out[#out + 1] = { text = s, guard = guard, declared = declaredPart }
  end
  -- Only a card whose settings were not read may answer a save with a refusal.
  local mayRefuse = c.faultKind ~= nil or c.stop ~= nil
  for i, a in ipairs(c.answers) do
    local tag = string.format("save %d (%s, %.1f s)", i, a.by, a.at / 100)
    local inFault = c.declaredFault and (c.declaredFault == "load" or a.at < 1000)
    if a.ok then
      if c.pilot and not a.kept then add(tag .. " wrote over the pilot's values", true, inFault) end
    else
      if not mayRefuse then
        add(tag .. " answered " .. tostring(a.err) .. " where the settings were read", true)
      elseif a.err ~= "unread" then
        add(tag .. " was refused with " .. tostring(a.err) .. ", not unread", false, inFault)
      end
      if a.changed then add(tag .. " was refused and changed the card", true, inFault) end
    end
  end
  local last = c.answers[#c.answers]
  if not (last and last.ok == true) then add("the last save did not write", true) end
  local first = c.answers[1]
  if c.tool and first and first.ok == false and first.err == "unread" and not (type(c.firstMessage) == "string"
      and string.find(c.firstMessage, UNREAD_TEXT, 1, true)) then
    add("the refusal did not say the settings were not read (" .. tostring(c.firstMessage) .. ")")
  end
  if c.tmpAtEnd then add("a temporary file was left beside the settings", true) end
  if c.pilot and not c.finalKept then add("the pilot's values are not on the card at the end", true, c.declaredFault) end
  if not c.written then add("the later save did not write", true) end
  if not c.tool then
    if c.kind ~= "persistent" and not c.tileWrote then
      add("the first-start tile's own save did not write", true)
    end
    if c.kind == "persistent" then
      local tileAsked = false
      for _, a in ipairs(c.answers) do if a.by == "runtime" then tileAsked = true end end
      if not tileAsked then add("the first-start tile did not save at all", true) end
    end
    if first and first.by == "early" and first.ok == false and c.pilot then
      -- Read again once the tool's save moved the reload request, within 3 s of it.
      local limit = (c.toolAt or (c.kind == "persistent" and 1000 or 0)) + 300
      if not (c.healAt and c.healAt <= limit) then
        add("the widget did not read the file again within 3 s after the tool's save (healAt=" .. tostring(c.healAt) .. ")")
      end
      if c.probeAt and c.probeErr ~= "unread" then
        add("after the card answered again, the widget's save was not refused before the tool's save ("
          .. tostring(c.probeOK) .. "/" .. tostring(c.probeErr) .. ")")
      end
    end
  end
  return out
end

local function run(id, kind, opts)
  opts = opts or {}
  local c = { id = id, kind = kind, tool = opts.tool, fault = opts.fault, stop = opts.stop, broken = opts.broken,
    fresh = opts.fresh, legacy = opts.legacy, fullTmp = opts.fullTmp, cutTmp = opts.cutTmp, zeroIni = opts.zeroIni,
    early = not opts.tool and not opts.noEarly, declaredFault = opts.declared, faultKind = opts.fault, answers = {},
    opens = 0, reads = 0, loadOpens = 0, loadReads = 0, denied = 0, stats = 0, listed = 0,
    hidden = 0, raises = 0, events = 0, loads = 0, saves = 0, refusedSaves = 0, unreadAnswers = 0 }
  local ok, err = pcall(function()
    local prefs = world(c)
    -- The tool started from the Tools menu may bring a card across (src/main.lua allowMigration).
    if opts.migrate then _G.rfsuite.require("lib/config_store.lua").allowMigration() end
    local cleanLoad = instrument(prefs, c)
    if opts.tool then tool(c) else dashboard(c) end
    -- Readback must happen with the fault disabled, including persistent faults.
    evidence(c, cleanLoad)
  end)
  debug.sethook()
  local label = id .. (opts.stop and "[" .. opts.stop .. "]" or "") .. " " .. kind
  if not ok then
    c.notRun = tostring(err)
    voids = voids + 1
    nativePrint("VOID " .. label .. " NOT RUN " .. c.notRun ..
      string.format(" opens=%d reads=%d denied=%d raises=%d", c.opens, c.reads, c.denied, c.raises))
    return c
  end
  if opts.stop and c.raises == 0 then return c end
  -- The fault happened as described, or the leg measures nothing.
  local faultOK = not opts.stop or c.raises == 1
  if opts.fault then
    faultOK = c.denied > 0 and c.loadOpens > 0 and (opts.fault == "silent" and c.hidden > 0 or
      opts.fault == "unread" and c.listed > 0 and c.unread == true)
    faultOK = faultOK and c.loadReads == 0
    if kind == "transient" and opts.fault == "unread" then faultOK = faultOK and c.denied == 2 end
    if kind == "persistent" then faultOK = faultOK and c.clock >= 1000 end
  end
  if opts.fresh or opts.cutTmp or opts.zeroIni then faultOK = c.saves >= 2 end
  if opts.legacy and not opts.fault then faultOK = c.initialDark == true end
  if opts.broken then faultOK = type(c.loadError) == "string" and not string.find(c.loadError, "CPU limit", 1, true) end
  -- A cut-off first save is shown by its own outcome: whether a file is there at the end is what is checked.
  c.faultOK = faultOK and (c.verified or opts.cutTmp == true or opts.zeroIni == true)
  if not c.faultOK then
    voids = voids + 1
    nativePrint("VOID " .. label .. " control not established: " .. c.details)
  end
  local all = problems(c)
  local kept, waived = {}, {}
  c.guardRed = false
  for _, p in ipairs(all) do
    if opts.declared and p.declared then
      waived[#waived + 1] = p.text
    else
      kept[#kept + 1] = p.text
      if p.guard then c.guardRed = true end
    end
  end
  c.red = #kept > 0
  c.problems = table.concat(kept, "; ")
  local status = c.red and "RED" or "GREEN"
  if opts.declared and not c.red then
    declared = declared + 1
    status = "DECLARED"
  end
  if c.red then
    fail(label .. (c.site and " " .. c.site or "") .. ": " .. c.problems)
  end
  if not opts.quiet or c.red then
    nativePrint(string.format("CASE %s %s%s guard=%s %s%s | %s", label, status, c.site and " " .. c.site or "",
      c.guardRed and "RED" or "GREEN", c.problems ~= "" and c.problems or "holds",
      #waived > 0 and (" [declared, waived: " .. table.concat(waived, "; ") .. "]") or "", c.details))
  end
  return c
end

-- A zero-byte settings file, or a zero-byte former file, on a card that answers. Nothing saves:
-- the host reads it once, takes that as the card's answer, and does not read it again and again.
local function zeroLeg(id, which, host)
  local c = { id = id, kind = "no fault", zeroLua = which == "lua", zeroIni = which == "ini", noClose = true,
    answers = {}, opens = 0, reads = 0, loadOpens = 0, loadReads = 0, denied = 0, stats = 0, listed = 0,
    hidden = 0, raises = 0, events = 0, loads = 0, saves = 0, refusedSaves = 0, unreadAnswers = 0 }
  local seconds = host == "service" and 100 or 10
  local ok, err = pcall(function()
    local prefs = world(c)
    instrument(prefs, c)
    if host == "service" then
      local Runtime = assert(loadfile("src/rfsuite/widgets/service/runtime.lua"))()
      local widget = Runtime.new({ x = 0, y = 0, w = 480, h = 270 }, {})
      for _ = 1, seconds * 10 do
        Stubs.tick()
        widget.background(widget)
      end
    else
      dashboard(c)
    end
  end)
  debug.sethook()
  local file = which == "lua" and physical or iniPhysical
  local label = string.format("%s %s, %s over %d s", id, which == "lua" and "zero-byte preferences.lua"
    or "zero-byte preferences.ini", host, seconds)
  if not ok then
    voids = voids + 1
    nativePrint("VOID " .. label .. " NOT RUN " .. tostring(err))
    return
  end
  if c.loads < 1 or bytes(file) ~= "" then
    voids = voids + 1
    nativePrint(string.format("VOID %s control: loads=%d file=%q", label, c.loads, tostring(bytes(file))))
    return
  end
  local line = string.format("loads=%d saves=%d", c.loads, c.saves)
  if c.loads <= 2 and c.saves == 0 then
    nativePrint("CASE " .. label .. " GREEN read once and settled | " .. line)
  else
    fail(label .. ": read again and again | " .. line)
  end
end

local function record(id, kind, cases)
  local row = { id = id, kind = kind, total = 0, red = 0, first = "-", notRun = 0, written = 0, cpu = 0, cpuRed = 0 }
  for _, c in ipairs(cases) do
    if c.notRun then
      row.notRun = row.notRun + 1
    else
      row.total = row.total + 1
      if c.written then row.written = row.written + 1 end
      if c.cpu then
        row.cpu = row.cpu + 1
        if c.red then row.cpuRed = row.cpuRed + 1 end
      end
      if c.red then
        row.red = row.red + 1
        if row.first == "-" then row.first = c.site or "-" end
      end
    end
  end
  summaries[#summaries + 1] = row
  return row
end

local function sweep(id, isTool)
  local cases = {}
  local n = 1
  while true do
    local c = run(id, "single stop", { tool = isTool, stop = n, quiet = true })
    if c.raises == 0 and not c.notRun then
      nativePrint(string.format("SWEEP %s terminated at N=%d (line events=%d, no hook raise)", id, n, c.events))
      break
    end
    -- Retain only the measurement. Keeping a whole runtime for every stop
    -- would grow the heap throughout the sweep and change later runs' costs.
    cases[#cases + 1] = { notRun = c.notRun, written = c.written, red = c.red, site = c.site,
      cpu = type(c.loadError) == "string" and string.find(c.loadError, "CPU limit", 1, true) ~= nil and c.loadReturned }
    if c.notRun and c.raises == 0 then break end
    n = n + 1
  end
  local row = record(id, "single stop", cases)
  nativePrint(string.format("RETURNED-CPU %s sites=%d red=%d (the store caught the stop inside its own pcall)",
    id, row.cpu, row.cpuRed))
  if row.cpu == 0 then
    voids = voids + 1
    nativePrint("VOID " .. id .. " no stop was caught inside the store's pcall")
  end
end

-- The background decoder after a load whose data chunk was stopped: the store caught it and answered the
-- defaults with the file found. Its stamp must not be kept, so the next interval reads the file again.
local function rfsbgLeg()
  local c = { id = "R-RFSBG", kind = "chunk stop", stop = "chunk", answers = {},
    opens = 0, reads = 0, loadOpens = 0, loadReads = 0, denied = 0, stats = 0, listed = 0,
    hidden = 0, raises = 0, events = 0, loads = 0, saves = 0, refusedSaves = 0, unreadAnswers = 0 }
  local ok, err = pcall(function()
    local prefs = world(c)
    instrument(prefs, c)
    local script = assert(loadScript("/SCRIPTS/FUNCTIONS/rfsbg.lua", "bt"))()
    script.run()
    for _ = 1, 450 do
      Stubs.tick()
      script.run()
    end
  end)
  debug.sethook()
  if not ok then
    voids = voids + 1
    nativePrint("VOID R-RFSBG NOT RUN " .. tostring(err))
    return
  end
  local caught = c.raises == 1 and type(c.loadError) == "string" and string.find(c.loadError, "CPU limit", 1, true) ~= nil
    and c.loadReturned == true
  if not caught then
    voids = voids + 1
    nativePrint(string.format("VOID R-RFSBG the stop was not caught inside the store (raises=%d loadError=%s returned=%s)",
      c.raises, tostring(c.loadError), tostring(c.loadReturned)))
    return
  end
  local p = _G.rfsuite and _G.rfsuite.preferences
  local again = (c.opens or 0) > (c.opensAfterLoad or 0)
  local held = type(p) == "table" and p.general and p.general.color_scheme == "dark"
  local line = string.format("loads=%d opensAfterFirstLoad=%s opensAtEnd=%d readAgain=%s holdsPilotValues=%s",
    c.loads, tostring(c.opensAfterLoad), c.opens, tostring(again), tostring(held))
  if again and held then
    nativePrint("CASE R-RFSBG GREEN the stamp of a load marked as not read is not kept | " .. line)
  else
    fail("R-RFSBG the background decoder kept the stamp of a load whose data chunk was stopped | " .. line)
  end
end

-- A signal waiting while the radio's file is not given: the reload request moved at 4 s, and the card
-- refuses the file from 3 s to 10 s after a load that read it. Recorded, not judged: how often the
-- theme is dropped and the file read while the signal waits. The control is the same signal on a
-- card that answers, which must show one drop, or the counter counts nothing.
local function signalLeg()
  local function one(fault)
    local c = { id = "P-SIGNAL", kind = "late", fault = fault, noClose = true, bumpAt = 400, answers = {},
      opens = 0, reads = 0, loadOpens = 0, loadReads = 0, denied = 0, stats = 0, listed = 0,
      hidden = 0, raises = 0, events = 0, loads = 0, saves = 0, refusedSaves = 0, unreadAnswers = 0 }
    local ok, err = pcall(function()
      local prefs = world(c)
      instrument(prefs, c)
      dashboard(c)
    end)
    debug.sethook()
    if not ok then return nil, tostring(err) end
    return c
  end
  local control, e1 = one(nil)
  local faulted, e2 = one("unread")
  if not (control and faulted) then
    voids = voids + 1
    nativePrint("VOID P-SIGNAL NOT RUN " .. tostring(e1 or e2))
    return
  end
  local line = string.format("3-10 s: no fault drops=%d loads=%d; refused file drops=%d loads=%d denied=%d",
    control.windowDrops, control.windowLoads or 0, faulted.windowDrops, faulted.windowLoads or 0, faulted.denied)
  if control.windowDrops < 1 then
    voids = voids + 1
    nativePrint("VOID P-SIGNAL control: the signal on a card that answers dropped no theme | " .. line)
  else
    nativePrint("INFO P-SIGNAL a signal waiting while the file is refused (declared, not judged) | " .. line)
  end
end

local function main()
  nativePrint("Pilot values: general.color_scheme=dark; dashboard.theme_per_phase=true; developer.precompile=false;" ..
    " tool edit: general.save_confirm=false; dashboard edit: dashboard.standby_intro_seen=true")
  -- Controls: no fault, both hosts read and write.
  local k1 = run("K1", "no fault", {})
  local k2 = run("K2", "no fault", { tool = true })
  record("K1", "no fault", { k1 })
  record("K2", "no fault", { k2 })
  if k1.notRun or k2.notRun or k1.red or k2.red or k1.loadReads == 0 or k2.loadReads == 0 or not k1.tileShown then
    voids = voids + 1
    nativePrint("VOID K1/K2 the hosts do not read and write without a fault")
  end
  for _, host in ipairs({ "D", "T" }) do
    sweep(host .. "-STOP", host == "T")
    for _, fault in ipairs({ "unread", "silent" }) do
      for _, kind in ipairs({ "transient", "persistent" }) do
        local id = host .. "-" .. string.upper(fault)
        -- Silent at the load and at the save: nothing can tell a fresh card from this one.
        -- Silent at the load: nothing tells this card from a fresh one, and its settings are saved
        -- as a fresh card's are (declared). Silent at the load and at the save: the same, and more so.
        local c = run(id, kind, { tool = host == "T", fault = fault,
          declared = fault == "silent" and (kind == "persistent" and "both" or "load") or nil })
        record(id, kind, { c })
      end
    end
  end
  record("G-FRESH-D", "guard", { run("G-FRESH-D", "fresh card", { fresh = true }) })
  record("G-FRESH-T", "guard", { run("G-FRESH-T", "fresh card", { tool = true, fresh = true }) })
  record("G-LEGACY-D", "guard", { run("G-LEGACY-D", "former file only", { legacy = true }) })
  record("G-BROKEN-T", "guard", { run("G-BROKEN-T", "broken file", { tool = true, broken = true }) })
  -- A first save cut off in its temporary file: no settings are on the card, and the next save writes.
  record("G-CUT-TMP-T", "guard", { run("G-CUT-TMP-T", "cut-off first save", { tool = true, cutTmp = true }) })
  -- Silent at the load, answering at the save: the settings are under the temporary name, or in the
  -- former file. In the dashboard and the tool opened from it nothing tells this card from a fresh one,
  -- and the save writes the defaults (declared). In the tool started from the Tools menu, which brings
  -- a card across (config_store migration), the silent card counts as one that does not answer: the save
  -- is refused, and the tool opened again reads the settings.
  record("S-TMP-T", "transient", { run("S-TMP-T", "transient", { tool = true, fault = "silent", fullTmp = true, declared = "load" }) })
  record("S-INI-D", "transient", { run("S-INI-D", "transient", { fault = "silent", legacy = true, declared = "load" }) })
  record("S-INI-T", "transient", { run("S-INI-T", "transient", { tool = true, fault = "silent", legacy = true, declared = "load" }) })
  record("T-SILENT-ST", "transient", { run("T-SILENT-ST", "transient", { tool = true, fault = "silent", migrate = true }) })
  record("S-TMP-ST", "transient", { run("S-TMP-ST", "transient", { tool = true, fault = "silent", fullTmp = true, migrate = true }) })
  record("S-INI-ST", "transient", { run("S-INI-ST", "transient", { tool = true, fault = "silent", legacy = true, migrate = true }) })
  -- Silent at the load, with no other writer before the widget's first look: the look reads the file
  -- once the card lists it, and the tile's save keeps the pilot's values.
  record("D-SILENT-TILE", "transient", { run("D-SILENT-TILE", "transient", { fault = "silent", noEarly = true }) })
  -- An empty former file beside no settings file is a fresh card: the first file is written.
  record("E-INI-D", "guard", { run("E-INI-D", "empty former file", { zeroIni = true }) })
  record("E-INI-T", "guard", { run("E-INI-T", "empty former file", { tool = true, zeroIni = true }) })
  zeroLeg("Z-LUA-D", "lua", "dashboard")
  zeroLeg("Z-INI-D", "ini", "dashboard")
  zeroLeg("Z-LUA-S", "lua", "service")
  zeroLeg("Z-INI-S", "ini", "service")
  signalLeg()
  -- While a persistent fault holds, a look that reads nothing leaves the screen as it is.
  local p = run("P-BUILDS", "persistent", { fault = "unread" })
  local line = string.format("builds 3-10 s: fault=%s no-fault=%s; theme drops: fault=%s no-fault=%s",
    tostring(p.windowBuilds), tostring(k1.windowBuilds), tostring(p.windowDrops), tostring(k1.windowDrops))
  if p.notRun or k1.windowBuilds == nil then
    voids = voids + 1
    nativePrint("VOID P-BUILDS NOT RUN | " .. line)
  elseif p.windowBuilds <= k1.windowBuilds and p.windowDrops <= k1.windowDrops then
    nativePrint("CASE P-BUILDS GREEN the theme is not dropped and built again at each look | " .. line)
  else
    fail("P-BUILDS the theme is dropped and built again while the settings are not read | " .. line)
  end
  rfsbgLeg()
end

local ok, err = pcall(main)
if not ok then voids = voids + 1; nativePrint("VOID RUN NOT RUN " .. tostring(err)) end
io.open, io.read, io.write, print = cardOpen, nativeRead, nativeWrite, nativePrint
nativePrint("SUMMARY | case | kind | legs | RED | first RED site | writes | returned-CPU sites (RED) | NOT RUN")
for _, row in ipairs(summaries) do
  nativePrint(string.format("SUMMARY | %s | %s | %d | %d | %s | %d | %d (%d) | %d", row.id, row.kind,
    row.total, row.red, row.first, row.written, row.cpu, row.cpuRed, row.notRun))
end
nativePrint(string.format("RESULT failures=%d void=%d declared=%d -> %s", failures, voids, declared,
  (failures == 0 and voids == 0) and "PASS" or "FAIL"))
-- The native Windows shell may not supply the directory listing used by the
-- accounting cleanup. Remove the known fixture files and their empty parents
-- explicitly, then hand the private card back to the stubs.
for _, path in ipairs({ PREF, PREF .. ".tmp", LEGACY, LEGACY .. ".bak", USER .. "/reload.req", USER .. "/precompiled.txt" }) do
  os.remove(path)
end
local nullDevice = string.sub(package.config, 1, 1) == "\\" and "NUL" or "/dev/null"
os.execute(string.format('rmdir "%s/RFSUITE/user" 2>%s', Stubs.cardRoot, nullDevice))
os.execute(string.format('rmdir "%s/RFSUITE" 2>%s', Stubs.cardRoot, nullDevice))
Stubs.releaseCard()
os.exit((failures == 0 and voids == 0) and 0 or 1)
