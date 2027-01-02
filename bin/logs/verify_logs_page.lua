-- Host checks for the Logs page (app/pages/logs/page.lua) and its engine (graph.lua), mostly in
-- the hosted mode of the tool opened from the dashboard. The checks that are about the
-- instruction limit run a call under a 20 000-instruction ceiling (ceilingCall) or stop it at
-- every instruction (sweep); the others call the page and the engine without a limit.
-- Run from the repository root: lua5.3 bin/logs/verify_logs_page.lua
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail and (": " .. tostring(detail)) or ""))
  end
end

local PAGE = "src/rfsuite/app/pages/logs/page.lua"
local GRAPH = "src/rfsuite/app/pages/logs/graph.lua"
local CEILING = 20000

-- EdgeTX surface the page touches while it lists, reads and builds.
LCD_W, LCD_H, SMLSIZE, MIDSIZE, CENTER = 800, 480, 0, 0, 0
lcd = { sizeText = function(s) return #tostring(s) * 7, 16 end, RGB = function(r, g, b) return r * 65536 + g * 256 + b end }
lvgl = { isFullScreen = function() return true end }
getTime = function() return 0 end

local hosted = true
local modules = {
  ["app/pages/settings/common.lua"] = { pageT = function() return function(_, key) return key end end },
  ["ui/controls.lua"] = {},
  ["ui/loading_overlay.lua"] = { append = function(children, opts) children[#children + 1] = opts end },
  ["lib/env.lua"] = { isWidget = function() return hosted end },
  ["ui/palette.lua"] = {}
}
_G.rfsuite = _G.rfsuite or {}
_G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
loadScript = function(path)
  local key = string.gsub(path, "^/SCRIPTS/RFSUITE/core/", "")
  if key == "app/pages/logs/graph.lua" then return assert(loadfile(GRAPH)) end
  if modules[key] then return function() return modules[key] end end
  error("unexpected module " .. path)
end
-- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
assert(loadfile("src/rfsuite/lib/require.lua"))()

-- A local of the page, reached through the upvalues of its exported functions.
local function find(fn, name, seen)
  seen = seen or {}
  if seen[fn] then return nil end
  seen[fn] = true
  local children = {}
  for i = 1, 255 do
    local n, v = debug.getupvalue(fn, i)
    if not n then break end
    if n == name then return v end
    if type(v) == "function" then children[#children + 1] = v end
  end
  for _, child in ipairs(children) do
    local v = find(child, name, seen)
    if v ~= nil then return v end
  end
  return nil
end

-- One call as the widget makes it: stopped once it has spent the ceiling. Answers whether it
-- finished and how many instructions it spent.
local function ceilingCall(fn, ...)
  local used, res = 0, nil
  -- The hook is set and taken off inside the protected call: a count that ends right behind the call must not raise in this file.
  pcall(function(...)
    debug.sethook(function()
      used = used + 100
      if used >= CEILING then error("instruction ceiling", 0) end
    end, "", 100)
    res = table.pack(pcall(fn, ...))
    debug.sethook()
  end, ...)
  debug.sethook()
  res = res or { false, "instruction ceiling" } -- a call that came to its end keeps its answer
  if not res[1] and res[2] ~= "instruction ceiling" then error(res[2], 0) end
  return res[1], used, res[2]
end

-- An in-memory card for the files a log view reads, through EdgeTX's call forms.
local files = {}
local reads = { bytes = 0 }
io = {
  open = function(path) if files[path] then return { path = path, pos = 0 } end return nil end,
  read = function(h, n)
    local s = string.sub(files[h.path], h.pos + 1, h.pos + n)
    h.pos = h.pos + #s
    reads.bytes = reads.bytes + #s
    if s == "" then return nil end
    return s
  end,
  seek = function(h, off) h.pos = off; return off end,
  close = function() end
}
fstat = function(path) if files[path] then return { size = #files[path] } end return nil end

-- A telemetry log as EdgeTX writes it: ten rows a second, every column moving.
local function makeLog(rows, startSec)
  local out = { "Date,Time,Vbat(V),Curr(A),Hspd(rpm),EscT(C),1RSS(dB),RQly(%),Capa(mAh)" }
  for i = 0, rows - 1 do
    local t = startSec + i / 10
    out[#out + 1] = string.format("2026-10-01,%02d:%02d:%02d.%03d,%.2f,%.2f,%d,%d,%d,%d,%d",
      math.floor(t / 3600), math.floor(t / 60) % 60, math.floor(t) % 60, (i % 10) * 100,
      24 - (i % 100) / 100, 10 + (i % 37) / 10, 1800 + i % 101, 30 + i % 11, -70 + i % 13, 90 + i % 11, i)
  end
  return table.concat(out, string.char(10)) .. string.char(10)
end

local LOG = "/LOGS/Heli-2026-10-01-120000.csv"
files[LOG] = makeLog(3000, 12 * 3600)

-- A page with LOG chosen for its summary, built once as the list's View button leaves it.
local function openSummary(page, isHosted)
  hosted = isHosted
  local st = find(page.wakeup, "state")
  st.selectedFile = "Heli-2026-10-01-120000.csv"
  st.selectedFilePath = LOG
  st.selectedModel = "Heli"
  st.summary = nil
  st.loading = true
  st.reading = false
  local ctx = { children = {}, x = 0, y = 0, w = 800, h = 430, requestRebuild = function() end }
  page.build(ctx)
  return st, ctx
end

local function loadPage()
  return assert(loadfile(PAGE))()
end

-- The list scan: N dated logs directly in /LOGS, names in no particular order, and one more in a
-- model folder with the file name of a log in /LOGS, so two records share a sort key. The names
-- are made before the scan, so building them is not billed to the page.
local function listingStub(count)
  local listings = { ["/LOGS"] = {}, ["/LOGS/Heli"] = { string.format("Model-%04d-10-01-120000.csv", 2000 + 7919 % math.max(count, 1)) } }
  for n = 1, count do
    listings["/LOGS"][n] = string.format("Model-%04d-10-01-120000.csv", 2000 + (n * 7919) % count)
  end
  listings["/LOGS"][count + 1] = "Heli"
  dir = function(path)
    local names, i = listings[path] or {}, 0
    return function() i = i + 1; return names[i] end
  end
end

do
  local page = loadPage()
  local newScan = find(page.build, "newScan")
  local scanForAWhile = find(page.wakeup, "scanForAWhile")
  check(newScan ~= nil and scanForAWhile ~= nil, "sort: page locals found")
  for _, count in ipairs({ 0, 25, 600, 5000 }) do
    listingStub(count)
    local scan = newScan()
    local wakeups, stopped, maxUsed, done = 0, 0, 0, false
    while not done and wakeups < 5000 do
      local ok, used, res = ceilingCall(scanForAWhile, scan, 3)
      wakeups = wakeups + 1
      if used > maxUsed then maxUsed = used end
      if ok then done = res else stopped = stopped + 1 end
    end
    local label = "sort " .. count .. " logs"
    check(done, label .. ": scan finished under the ceiling", wakeups .. " wakeups, " .. stopped .. " stopped")
    check(stopped == 0, label .. ": no wakeup stopped", stopped)
    check(#scan.found == count + 1, label .. ": every log listed once", #scan.found)
    local ordered = true
    for i = 2, #scan.found do
      if scan.found[i - 1].sortKey < scan.found[i].sortKey then ordered = false end
    end
    check(ordered, label .. ": newest first")
    local paths, unique = {}, true
    for i = 1, #scan.found do
      if paths[scan.found[i].path] then unique = false end
      paths[scan.found[i].path] = true
    end
    check(unique, label .. ": no log twice")
    check(scan.keys == nil and scan.sorted == nil, label .. ": sort tables released")
  end

-- The sort's phases stopped once at every instruction they execute, each in a scan of its own:
-- the next calls finish it, and the list is complete, unique and in order.
do
  local scanStep = find(page.wakeup, "scanStep")
  local function walked()
    local scan = newScan()
    while scan.phase ~= "keys" do scanStep(scan, 10) end
    return scan
  end
  local function finish(scan)
    local n = 0
    while not scanStep(scan, 10) do n = n + 1; if n > 100000 then error("scan does not finish") end end
  end
  listingStub(40)
  local total = 0
  local probe = walked()
  debug.sethook(function() total = total + 1 end, "", 1)
  finish(probe)
  debug.sethook()
  local bad, firstBad = 0, nil
  for stopAt = 1, total do
    local scan = walked()
    local n = 0
    local ok, err = pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then debug.sethook(); error("stop", 0) end
      end, "", 1)
      finish(scan)
      debug.sethook()
    end)
    debug.sethook()
    local ok2, err2 = pcall(finish, scan)
    local fine = (ok or err == "stop") and ok2 and #scan.found == 41
    if fine then
      local paths = {}
      for i = 1, #scan.found do
        if paths[scan.found[i].path] then fine = false end
        paths[scan.found[i].path] = true
        if i > 1 and scan.found[i - 1].sortKey < scan.found[i].sortKey then fine = false end
      end
    end
    if not fine then
      bad = bad + 1
      firstBad = firstBad or (stopAt .. ": " .. tostring(err2 or err))
    end
  end
  check(total > 100 and bad == 0, "sort stopped at each of its " .. total .. " instructions: resumes complete", firstBad)
end

  -- A wakeup stopped anywhere in the sort's phases resumes and still lists every log once, in
  -- order: a ceiling of a few hundred instructions stops nearly every call.
  listingStub(300)
  local scan = newScan()
  local calls, done = 0, false
  CEILING = 700
  while not done and calls < 100000 do
    local ok, _, res = ceilingCall(scanForAWhile, scan, 3)
    calls = calls + 1
    if ok then done = res end
  end
  CEILING = 20000
  local paths, unique = {}, true
  for i = 1, #scan.found do
    if paths[scan.found[i].path] then unique = false end
    paths[scan.found[i].path] = true
  end
  local ordered = true
  for i = 2, #scan.found do
    if scan.found[i - 1].sortKey < scan.found[i].sortKey then ordered = false end
  end
  check(done and #scan.found == 301 and unique and ordered, "sort stopped at a low ceiling: complete, unique, ordered",
    tostring(done) .. " " .. #scan.found)
end

-- #962: the summary's loading bar follows the walk. The notice is built before the walk starts
-- and not rebuilt until it ends, so the bar moves only if it reads the engine on every refresh.
for _, isHosted in ipairs({ true, false }) do
  local page = loadPage()
  local st, ctx = openSummary(page, isHosted)
  local notice = ctx.children[1]
  local label = "summary bar " .. (isHosted and "hosted" or "tool")
  check(notice ~= nil and type(notice.progress) == "function", label .. ": the bar reads a function", notice and type(notice.progress))
  for _ = 1, 3 do page.wakeup(ctx) end
  local g = find(page.wakeup, "Graph")
  local shown = notice and type(notice.progress) == "function" and notice.progress() or (notice and notice.progress)
  check(g ~= nil and g.getProgress() > 0, label .. ": the walk has moved")
  check(g ~= nil and shown == g.getProgress() and shown > 0, label .. ": the bar shows the walk's position", shown)
  local n = 0
  while st.loading and n < 10000 do page.wakeup(ctx); n = n + 1 end
  check(st.summary ~= nil, label .. ": summary read")
  page.onClose()
end

-- The engine on LOG, indexed and sized for a plot, the way the graph view leaves it.
local function indexedGraph(path)
  local G = assert(loadfile(GRAPH))()
  check(G.open(path or LOG, { stats = false }), "engine opens " .. tostring(path or LOG))
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  G.setGeometry(0, 0, 760, 200)
  return G
end

local function plot(G, cols)
  local ok = G.applyColumns(cols)
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  return ok
end

-- #963: a column chosen in two slots. Columns 3 and 4 are Vbat and Curr.
do
  local C = indexedGraph()
  check(plot(C, { 3, 4 }), "duplicate control {3,4}: applied")
  check(#C.getCurves() == 2 and not C.isCurveEmpty(1) and not C.isCurveEmpty(2), "duplicate control {3,4}: both curves drawn")
  C.close()
  -- On an engine of its own, so the choice is extracted rather than taken as the plot shown.
  local G = indexedGraph()
  check(plot(G, { 3, 3, 4 }), "duplicate {3,3,4}: applied")
  local curves = G.getCurves()
  check(#curves == 2, "duplicate {3,3,4}: the repeat is plotted once", #curves)
  local drawn = true
  for k = 1, #curves do if G.isCurveEmpty(k) then drawn = false end end
  check(drawn and curves[1].col == 3 and curves[#curves].col == 4, "duplicate {3,3,4}: Vbat and Curr both drawn")
  G.close()
end

-- #961: back from the plot to the summary keeps the index, and Show with the curves already
-- plotted reads nothing. Controls: the first plot and a changed choice do read.
for _, isHosted in ipairs({ true, false }) do
  local page = loadPage()
  local st, ctx = openSummary(page, isHosted)
  local n = 0
  while st.loading and n < 100000 do page.wakeup(ctx); n = n + 1 end
  local label = "reentry " .. (isHosted and "hosted" or "tool")
  local openGraph = find(page.build, "openGraph")
  check(openGraph ~= nil and openGraph(), label .. ": graph opens")
  local G = find(page.wakeup, "Graph")
  check(G ~= nil and not G.isBusy(), label .. ": the summary's index serves the first graph")
  G.setGeometry(0, 0, 760, 200)
  local before = reads.bytes
  check(plot(G, { 3, 4 }), label .. ": plot applied")
  check(reads.bytes > before, label .. ": the first plot reads (control)")
  before = reads.bytes
  check(plot(G, { 3, 4 }) and reads.bytes == before, label .. ": Show unchanged reads nothing", reads.bytes - before)
  G.zoom(1)
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  local w0, w1 = G.getWindow()
  before = reads.bytes
  check(plot(G, { 3, 4 }) and reads.bytes == before, label .. ": Show unchanged after a zoom reads nothing")
  local z0, z1 = G.getWindow()
  check(z0 == w0 and z1 == w1, label .. ": and keeps the zoomed window")
  check(not G.isCurveEmpty(1) and not G.isCurveEmpty(2), label .. ": the plot stays drawn")
  check(plot(G, { 3, 5 }) and reads.bytes > before, label .. ": a changed choice reads (control)")
  page.onBack(ctx)
  check(st.view == nil and find(page.wakeup, "Graph") == G, label .. ": back to the summary keeps the engine")
  check(#G.getCurves() == 0, label .. ": the plot's curves are released")
  before = reads.bytes
  check(openGraph() and find(page.wakeup, "Graph") == G and not G.isBusy() and reads.bytes == before,
    label .. ": graph again reads nothing", reads.bytes - before)
  check(plot(G, { 3, 4 }) and not G.isCurveEmpty(1), label .. ": a plot after re-entry is drawn")
  page.onBack(ctx)
  page.onBack(ctx)
  check(st.selectedFile == nil and find(page.wakeup, "Graph") == nil, label .. ": leaving the file releases the engine")
  page.onClose()
end

-- #961: a change of flight stopped at any of its instructions, then Show with the same curves:
-- the plot shown afterwards is of the flight selected, never the other one's left in place.
do
  local TWO = "/LOGS/Two-2026-10-01-120000.csv"
  local second = makeLog(300, 12 * 3600 + 600)
  files[TWO] = makeLog(300, 12 * 3600) .. string.sub(second, string.find(second, string.char(10), 1, true) + 1)
  local G = indexedGraph(TWO)
  local S = find(G.tick, "S")
  check(#G.getSessions() == 2, "flight change: two flights", #G.getSessions())
  local function settle() local n = 0; while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end end
  local bad, total = 0, 0
  for stopAt = 1, 60 do
    G.selectSession(1); settle()
    plot(G, { 3, 4 })
    local n = 0
    local stopped = not pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then debug.sethook(); error("stop", 0) end
      end, "", 1)
      G.selectSession(2)
      debug.sethook()
    end)
    debug.sethook()
    if stopped then total = total + 1 end
    plot(G, { 3, 4 })
    local s = G.getSessions()[G.getSessionIndex()]
    local w0, w1 = G.getWindow()
    if G.isCurveEmpty(1) or w0 < s.t0 or w1 > s.t1 then bad = bad + 1 end
  end
  check(total > 5 and bad == 0, "flight change stopped at each instruction: Show plots the selected flight", bad .. " of " .. total)
  G.close()
  files[TWO] = nil
end

-- #967: a pan copies the buckets the old window shares with the new one and reads only the
-- edge. An oracle computes every bucket of the shown window from LOG's rows directly: bucket i
-- of an entry holds the rows whose (t - o) * (nb - 1) / span floors to off + i - 1, the last
-- bucket only a row at exactly t1, as a read that stops past t1 leaves it.
local function rowsOf(path, cols)
  local rows = {}
  for line in string.gmatch(files[path], "[^" .. string.char(10) .. "]+") do
    local f = {}
    for v in string.gmatch(line, "[^,]+") do f[#f + 1] = v end
    local h, mi, se, ms = string.match(f[2] or "", "^(%d%d):(%d%d):(%d%d)%.(%d%d%d)$")
    if h then
      local r = { t = ((tonumber(h) * 60 + tonumber(mi)) * 60 + tonumber(se)) * 100 + tonumber(ms) // 10 }
      for k = 1, #cols do r[k] = tonumber(f[cols[k]]) end
      rows[#rows + 1] = r
    end
  end
  return rows
end

local function oracleMismatch(e, rows, ncurves, day)
  local nb, bad = e.nb, 0
  local mn, mx = {}, {}
  for k = 1, ncurves do mn[k], mx[k] = {}, {} end
  for _, r in ipairs(rows) do
    local t = r.t + day * 8640000            -- one date: the day the index gives it
    if t >= e.t0 and t <= e.t1 then
      local i = math.floor((t - (e.o or e.t0)) * (nb - 1) / e.span) - (e.off or 0) + 1
      if i >= 1 and i <= nb then
        for k = 1, ncurves do
          local v = r[k]
          if mn[k][i] == nil or v < mn[k][i] then mn[k][i] = v end
          if mx[k][i] == nil or v > mx[k][i] then mx[k][i] = v end
        end
      end
    end
  end
  for k = 1, ncurves do
    for i = 1, nb do
      local a, b = e.min[k][i], e.max[k][i]
      if a == math.huge then a = nil end
      if b == -math.huge then b = nil end
      if a ~= mn[k][i] or b ~= mx[k][i] then bad = bad + 1 end
    end
  end
  return bad
end

-- A longer flight, so a zoomed window spans many index entries: 2 000 s, 20 000 rows.
local LONG = "/LOGS/Heli-2026-10-01-130000.csv"
files[LONG] = makeLog(20000, 13 * 3600)

do
  local G = indexedGraph(LONG)
  local S = find(G.tick, "S")
  -- A second engine on the same log reads each window the pan arrives at afresh, for the
  -- byte comparison.
  local F = indexedGraph(LONG)
  local FS = find(F.tick, "S")
  local freshRead = find(F.pan, "beginExtract")
  check(plot(F, { 3, 4 }), "pan: fresh engine plotted")
  local rows = rowsOf(LONG, { 3, 4 })
  check(plot(G, { 3, 4 }), "pan: plot applied")
  local function settle() local n = 0; while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end end
  local day = S.index[1].day
  for _ = 1, 3 do G.zoom(1); settle() end
  local e = S.rbSrc
  check(e ~= nil and e.nb == S.nbuckets and e.t0 == S.winT0, "pan: zoom 3 read a window at the display's resolution")
  check(e ~= nil and oracleMismatch(e, rows, 2, day) == 0, "pan: the fresh window matches the oracle (control)", e and oracleMismatch(e, rows, 2, day))
  for _, dir in ipairs({ 1, 1, -1, -1, -1 }) do
    local before = reads.bytes
    local w0 = S.winT0
    G.pan(dir)
    settle()
    local spent = reads.bytes - before
    FS.cache = { FS.cache[1] }                -- the session copy only, too coarse to serve it
    before = reads.bytes
    freshRead(S.winT0, S.winT1)
    local n = 0
    while F.isBusy() and n < 100000 do F.tick(); n = n + 1 end
    local fresh = reads.bytes - before
    e = S.rbSrc
    local label = "pan " .. (dir > 0 and "right" or "left") .. " from " .. string.format("%.1f", w0)
    check(e ~= nil and (S.winT0 - w0) * dir > 0, label .. ": the window moved")
    check(e ~= nil and e.t0 == S.winT0 and e.t1 == S.winT1, label .. ": the window shown is the entry read")
    check(e ~= nil and oracleMismatch(e, rows, 2, day) == 0, label .. ": every bucket matches the oracle", e and oracleMismatch(e, rows, 2, day))
    check(not G.isCurveEmpty(1) and not G.isCurveEmpty(2), label .. ": both curves drawn")
    check(fresh > 0 and spent <= 0.75 * fresh, label .. ": reads at most three quarters of a fresh read",
      spent .. " of " .. fresh .. " bytes")
  end

  -- Pans whose calls are stopped at a low ceiling every other call, at points that move from
  -- round to round: no error but the ceiling's, and a plot that counts as finished matches the
  -- oracle; one that does not is read afresh by the next pan.
  for _, low in ipairs({ 150, 400, 1200, 3500 }) do
    local errors, stops, call = 0, 0, 0
    local function nextCall(fn, ...)
      call = call + 1
      CEILING = (call % 2 == 1) and (low + (call * 37) % low) or 20000
      local ok = ceilingCall(fn, ...)
      CEILING = 20000
      if not ok then stops = stops + 1 end
    end
    for _, dir in ipairs({ 1, -1, 1, 1 }) do
      nextCall(G.pan, dir)
      local n = 0
      while G.isBusy() and n < 200000 do nextCall(G.tick); n = n + 1 end
      if G.isBusy() then errors = errors + 1 end
    end
    local e = S.rbSrc
    local label = "pan stopped at " .. low
    check(errors == 0, label .. ": every pan finished")
    check(stops > 0, label .. ": the ceiling stopped calls", stops)
    check(not S.plotted or (e ~= nil and oracleMismatch(e, rows, 2, day) == 0), label .. ": a finished plot matches the oracle")
    local cachedBad = 0
    for _, c in ipairs(S.cache) do
      if c.nb == S.nbuckets and oracleMismatch(c, rows, 2, day) > 0 then cachedBad = cachedBad + 1 end
    end
    check(cachedBad == 0, label .. ": no window in the cache misses rows", cachedBad)
    G.pan(-1); settle(); G.pan(1); settle()
    e = S.rbSrc
    check(S.plotted and e ~= nil and oracleMismatch(e, rows, 2, day) == 0, label .. ": the next pans match the oracle")
  end
  G.close()
  F.close()
end

-- #966: a name is collected as it is read, so a log costs one unit of the scan, not two.
-- Wakeups as the dashboard drives the scan, three units each, until the sort.
do
  local page = loadPage()
  local newScan = find(page.build, "newScan")
  local scanForAWhile = find(page.wakeup, "scanForAWhile")
  for _, count in ipairs({ 300, 600 }) do
    listingStub(count)
    local scan = newScan()
    local wakeups = 0
    while scan.phase ~= "keys" and scan.phase ~= "sort" and wakeups < 5000 do
      scanForAWhile(scan, 3)
      wakeups = wakeups + 1
    end
    local bound = math.ceil(count / 30) + 4
    check(wakeups <= bound, "scan " .. count .. " logs: one unit per name, " .. bound .. " wakeups at most", wakeups)
  end
end

-- The same logs as before, by the same routes: every search path, a model folder in each, a
-- file reached by two paths, logs without a date in their name, files that are not logs.
local function cardStub()
  local listings = {
    ["/LOGS"] = { ".", "..", "Heli-2026-10-01-120000.csv", "Plane", "rfsuite", "notes.txt", "Old.csv", "Sheet.csv" },
    ["/LOGS/Plane"] = { "Plane-2026-10-02-090000.csv", "x.txt", "flight.csv" },
    ["/LOGS/rfsuite"] = { "telemetry", "Goblin" },
    ["/LOGS/rfsuite/telemetry"] = { "Top-2026-10-03-100000.csv" },
    ["/LOGS/rfsuite/Goblin"] = { "Goblin-2026-10-04-110000.csv", "Goblin-2026-10-05-110000.csv" }
  }
  files["/LOGS/Old.csv"] = "Date,Time,Vbat(V)" .. string.char(10) .. "2026-09-30,08:00:00.000,24.0" .. string.char(10)
  files["/LOGS/Sheet.csv"] = "Name,Value" .. string.char(10) .. "a,1" .. string.char(10)
  -- No date in its name: listed by its header, its model from the folder.
  files["/LOGS/Plane/flight.csv"] = "Date,Time,Vbat(V)" .. string.char(10) .. "2026-10-02,10:00:00.000,24.0" .. string.char(10)
  dir = function(path)
    local names, i = listings[path] or {}, 0
    return function() i = i + 1; return names[i] end
  end
end

local CARD = {
  ["/LOGS/rfsuite/telemetry/Top-2026-10-03-100000.csv"] = "Top",
  ["/LOGS/rfsuite/Goblin/Goblin-2026-10-04-110000.csv"] = "Goblin",
  ["/LOGS/rfsuite/Goblin/Goblin-2026-10-05-110000.csv"] = "Goblin",
  ["/LOGS/Heli-2026-10-01-120000.csv"] = "Heli",
  ["/LOGS/Plane/Plane-2026-10-02-090000.csv"] = "Plane",
  ["/LOGS/Old.csv"] = false,
  ["/LOGS/Plane/flight.csv"] = "Plane"
}

local function cardResult(scan, label)
  local seen, n, ok = {}, 0, true
  for _, info in ipairs(scan.found) do
    local want = CARD[info.path]
    if want == nil or seen[info.path] or (want or nil) ~= info.model then
      ok = false
      print("  unexpected " .. tostring(info.path) .. " model " .. tostring(info.model))
    end
    seen[info.path] = true
    n = n + 1
  end
  check(ok and n == 7, label .. ": the seven logs, each once, with their models", n)
  local ordered = true
  for i = 2, #scan.found do
    if scan.found[i - 1].sortKey < scan.found[i].sortKey then ordered = false end
  end
  check(ordered, label .. ": newest first")
end

do
  local page = loadPage()
  local newScan = find(page.build, "newScan")
  local scanForAWhile = find(page.wakeup, "scanForAWhile")
  cardStub()
  local scan = newScan()
  local n = 0
  while not scanForAWhile(scan, 3) and n < 1000 do n = n + 1 end
  cardResult(scan, "card scan")
  check(scan.read == 17, "card scan: every name counted as read once", scan.read)
  for _, low in ipairs({ 150, 300, 700 }) do
    cardStub()
    scan = newScan()
    local calls, done, stops = 0, false, 0
    while not done and calls < 100000 do
      calls = calls + 1
      CEILING = (calls % 2 == 1) and (low + (calls * 37) % low) or 20000
      local ok, _, res = ceilingCall(scanForAWhile, scan, 3)
      CEILING = 20000
      if ok then done = res else stops = stops + 1 end
    end
    check(done and stops > 0, "card scan stopped at " .. low .. ": finished after stops", stops)
    cardResult(scan, "card scan stopped at " .. low)
  end
end

-- The whole card scan stopped once at every instruction it executes, each in a scan of its own:
-- the next calls finish it, and every log is listed once with its model. A stop between the
-- directory iterator's read and the name being held is among them.
do
  local page = loadPage()
  local newScan = find(page.build, "newScan")
  local scanStep = find(page.wakeup, "scanStep")
  local function finish(scan)
    local n = 0
    while not scanStep(scan, 10) do n = n + 1; if n > 100000 then error("scan does not finish") end end
  end
  cardStub()
  local total = 0
  local probe = newScan()
  debug.sethook(function() total = total + 1 end, "", 1)
  finish(probe)
  debug.sethook()
  local bad, firstBad = 0, nil
  for stopAt = 1, total do
    cardStub()
    local scan = newScan()
    local n = 0
    local ok, err = pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then debug.sethook(); error("stop", 0) end
      end, "", 1)
      finish(scan)
      debug.sethook()
    end)
    debug.sethook()
    local ok2, err2 = pcall(finish, scan)
    local fine = (ok or err == "stop") and ok2 and #scan.found == 7
    if fine then
      local seen = {}
      for _, info in ipairs(scan.found) do
        local want = CARD[info.path]
        if want == nil or seen[info.path] or (want or nil) ~= info.model then fine = false end
        seen[info.path] = true
      end
    end
    if not fine then
      bad = bad + 1
      firstBad = firstBad or (stopAt .. ": " .. tostring(err2 or err) .. " found " .. #scan.found)
    end
  end
  check(total > 500 and bad == 0, "card scan stopped at each of its " .. total .. " instructions: every log once", firstBad)
end

-- #970: the log's clock. Rows as EdgeTX writes them, from (date, seconds) pairs.
local function rowsLog(rows)
  local out = { "Date,Time,Vbat(V),Curr(A)" }
  for i, r in ipairs(rows) do
    local t = r[2]
    out[#out + 1] = string.format("%s,%02d:%02d:%02d.%03d,%.2f,%.2f", r[1],
      math.floor(t / 3600), math.floor(t / 60) % 60, math.floor(t) % 60, math.floor(t * 1000 + 0.5) % 1000,
      (r[3] or 20) + i % 7, 5 + i % 3)
  end
  return table.concat(out, string.char(10)) .. string.char(10)
end

-- 512 rows from `firstStart` and then 512 rows from `secondStart`, ten a second, one date; the
-- first block's voltage is 30 to 36, the second's 10 to 16.
local function twoBlocks(firstStart, secondStart)
  local rows = {}
  for i = 0, 511 do rows[#rows + 1] = { "2026-10-01", firstStart + i / 10, 30 } end
  for i = 0, 511 do rows[#rows + 1] = { "2026-10-01", secondStart + i / 10, 10 } end
  return rowsLog(rows)
end

for _, case in ipairs({ { "clock set back", 12 * 3600 + 600, 12 * 3600 }, { "control: forward", 12 * 3600, 12 * 3600 + 1200 } }) do
  local path = "/LOGS/Clock-2026-10-01-120000.csv"
  files[path] = twoBlocks(case[2], case[3])
  local G = indexedGraph(path)
  check(#G.getSessions() == 2, case[1] .. ": two sessions", #G.getSessions())
  for i = 1, 2 do
    G.selectSession(i)
    plot(G, { 3, 4 })
    check(not G.isCurveEmpty(1) and not G.isCurveEmpty(2), case[1] .. ": session " .. i .. " plotted")
    local lo, hi = G.getCurveRange(1)
    local own
    if i == 1 then own = lo ~= nil and lo > 25 else own = hi ~= nil and hi < 20 end
    check(own, case[1] .. ": session " .. i .. " reads only its own rows",
      tostring(lo) .. ".." .. tostring(hi))
  end
  G.close()
  files[path] = nil
end

-- Across midnight: the summary counts on into the next day. Control: the same ten seconds on one
-- day.
for _, case in ipairs({
  { "midnight", { { "2026-10-01", 86395 }, { "2026-10-02", 5 } } },
  { "control: one day", { { "2026-10-01", 3600 }, { "2026-10-01", 3610 } } }
}) do
  local path = "/LOGS/Night-2026-10-01-235955.csv"
  files[path] = rowsLog(case[2])
  local G = assert(loadfile(GRAPH))()
  check(G.open(path, { stats = true }), case[1] .. ": opens")
  local n = 0
  while G.isBusy() and n < 1000 do G.tick(); n = n + 1 end
  local summary = G.getSummary()
  check(summary ~= nil and summary.durationStr == "00:10 min", case[1] .. ": ten seconds", summary and summary.durationStr)
  G.close()
  files[path] = nil
end

-- #970: a row the chosen columns do not match still ends its session. The session 1 rows read
-- 24, a short row with no voltage sets the clock back, and the session 2 row after it reads 48.
do
  local path = "/LOGS/Short-2026-10-01-120000.csv"
  local nl = string.char(10)
  files[path] = "Date,Time,Vbat(V)" .. nl
    .. "2026-10-01,12:00:00.000,24" .. nl .. "2026-10-01,12:00:10.000,24" .. nl
    .. "2026-10-01,12:00:05.000" .. nl .. "2026-10-01,12:00:10.000,48" .. nl
  local G = indexedGraph(path)
  check(#G.getSessions() == 2, "short rollback row: two sessions", #G.getSessions())
  G.selectSession(1)
  plot(G, { 3 })
  local lo, hi = G.getCurveRange(1)
  check(hi ~= nil and hi < 30, "short rollback row: session 1 reads only its own rows", tostring(lo) .. ".." .. tostring(hi))
  G.close()
  files[path] = nil
end

-- #970: a stop at the change of date counts no day twice: midnight, stopped at every
-- instruction the summary walk runs inside scanLine, never more than the ten seconds. (A stop in
-- the line pump can hand a chunk's rows on twice; that is the pump's, and not judged here.)
do
  local path = "/LOGS/Night-2026-10-01-235955.csv"
  files[path] = rowsLog({ { "2026-10-01", 86395 }, { "2026-10-02", 0 }, { "2026-10-02", 5 } })
  local function walk(G)
    local n = 0
    while G.isBusy() and n < 1000 do G.tick(); n = n + 1 end
  end
  local total = 0
  do
    local G = assert(loadfile(GRAPH))()
    G.open(path, { stats = true })
    debug.sethook(function() total = total + 1 end, "", 1)
    walk(G)
    debug.sethook()
    G.close()
  end
  local bad, firstBad, inside = 0, nil, 0
  for stopAt = 1, total do
    local G = assert(loadfile(GRAPH))()
    G.open(path, { stats = true })
    local scanLine = debug.getinfo(find(G.tick, "scanLine"), "S")
    local n, inScanLine = 0, false
    pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then
          local f = debug.getinfo(2, "Sl")
          inScanLine = f.source == scanLine.source and f.currentline >= scanLine.linedefined
            and f.currentline <= scanLine.lastlinedefined
          debug.sethook()
          error("stop", 0)
        end
      end, "", 1)
      walk(G)
      debug.sethook()
    end)
    debug.sethook()
    walk(G)
    local summary = G.getSummary()
    local text = summary and summary.durationStr
    -- A stop inside the line pump can drop a row, so a shorter duration is possible; a longer
    -- one means a day was counted twice.
    if inScanLine then inside = inside + 1 end
    if inScanLine and text ~= nil and text ~= "00:10 min" and text ~= "00:05 min" and text ~= "00:00 min" then
      bad = bad + 1
      firstBad = firstBad or (stopAt .. ": " .. tostring(text))
    end
    G.close()
  end
  check(inside > 50 and bad == 0, "midnight walk stopped at each of its " .. inside .. " instructions in scanLine: no day counted twice", firstBad)
  files[path] = nil
end

-- #969: the list's Graph button opens the plot without the summary: one index walk, no
-- statistics, and Back returns to the list. Control: View still reads the summary.
local function listPage(isHosted, w)
  hosted = isHosted
  local page = loadPage()
  local st = find(page.wakeup, "state")
  st.logsList = { { file = "Heli-2026-10-01-120000.csv", path = LOG, model = "Heli", date = "2026-10-01",
    time = "12:00:00", sortKey = "2026-10-01_120000_Heli-2026-10-01-120000.csv" } }
  st.scanned = true
  local ctx = { children = {}, x = 0, y = 0, w = w or 800, h = 430, requestRebuild = function() end }
  page.build(ctx)
  -- Hosted, the first build draws the notice and the wakeup fits the rows' names, a few per call;
  -- the list is the build after that.
  local calls = 0
  while st.layoutPending and calls < 100 do page.wakeup(ctx); calls = calls + 1 end
  ctx.children = {}
  page.build(ctx)
  return page, st, ctx
end

local function button(ctx, text)
  for _, c in ipairs(ctx.children) do
    if c.type == "button" and c.text == text then return c end
  end
  return nil
end

for _, w in ipairs({ 320, 480, 800 }) do
  local _, _, ctx = listPage(true, w)
  local view, graph = button(ctx, "btn_view"), button(ctx, "graph_open")
  check(view ~= nil and graph ~= nil, "list row " .. w .. ": View and Graph buttons")
  check(view ~= nil and graph ~= nil and view.x + view.w < graph.x and graph.x + graph.w <= w,
    "list row " .. w .. ": side by side, inside the row")
end

-- A full window of the list, hosted at 480 px: the rows' names are fitted by the wakeup, a few per
-- call, every such call and the build that then draws the 25 rows fit one widget call, and the
-- rows carry the lines the tool's own build makes. Control: the tool's build of the same window,
-- which fits the names itself, spends more than one widget call may.
do
  local function fullWindow()
    local list = {}
    for i = 1, 60 do
      local model = "Logo-XXtreme-" .. (700 + i)
      local date = string.format("2026-10-%02d", 1 + i % 28)
      local file = string.format("%s-%s-12%02d%02d.csv", model, date, i % 60, (i * 7) % 60)
      list[i] = { file = file, path = "/LOGS/" .. file, model = model, date = date, time = "12:00:00",
                  sortKey = date .. "_120000_" .. file }
    end
    return list
  end
  local function rowLabels(ctx)
    local out = {}
    for _, c in ipairs(ctx.children) do
      if c.type == "label" and type(c.text) == "string" and string.find(c.text, "^%[") then out[#out + 1] = c.text end
    end
    return table.concat(out, "|")
  end

  hosted = true
  local page = loadPage()
  local st = find(page.wakeup, "state")
  st.logsList, st.scanned, st.listTop = fullWindow(), true, 0
  -- The build the list waits for is the one the page asks for: count the requests per wakeup.
  local requests = 0
  local ctx = { children = {}, x = 0, y = 0, w = 480, h = 270, requestRebuild = function() requests = requests + 1 end }
  local firstFits, firstUsed = ceilingCall(page.build, ctx)
  check(firstFits and st.layoutPending == true and button(ctx, "btn_view") == nil,
    "full window hosted: the first build draws the notice and leaves the names to the wakeup", firstUsed)
  local function fitNames(label)
    local calls, allFit, worst, askedAt = 0, true, 0, nil
    requests = 0
    while st.layoutPending and calls < 50 do
      local fits, used = ceilingCall(page.wakeup, ctx)
      if not fits then allFit = false end
      if used > worst then worst = used end
      calls = calls + 1
      if requests > 0 and askedAt == nil then askedAt = calls end
    end
    check(allFit and not st.layoutPending and calls > 1,
      label .. ": each wakeup fitting names fits a widget call, over several calls", calls .. " calls, worst " .. worst)
    check(askedAt == calls, label .. ": the wakeup that finishes the window asks for the build, none before it",
      "asked at call " .. tostring(askedAt) .. " of " .. calls)
  end
  fitNames("full window hosted")
  ctx.children = {}
  local listFits, listUsed = ceilingCall(page.build, ctx)
  local rows = 0
  for _, c in ipairs(ctx.children) do if c.type == "button" and c.text == "btn_view" then rows = rows + 1 end end
  check(listFits and rows == 25, "full window hosted: the build of 25 rows fits a widget call",
    listUsed .. " instructions, " .. rows .. " rows")
  local hostedLabels = rowLabels(ctx)

  -- Next: the window after it is fitted the same way, and its rows are the next 25 logs.
  local nextButton = button(ctx, "page_next")
  check(nextButton ~= nil and type(nextButton.press) == "function", "full window hosted: a Next button")
  if nextButton then
    nextButton.press()
    ctx.children = {}
    local fits = ceilingCall(page.build, ctx)
    check(fits and st.layoutPending == true and button(ctx, "btn_view") == nil,
      "full window hosted, Next: the build draws the notice for the next window")
    fitNames("full window hosted, Next")
    ctx.children = {}
    local nextFits = ceilingCall(page.build, ctx)
    local labels = rowLabels(ctx)
    -- Every row of the window, in order: logs 26 to 50 and nothing else.
    local expected, complete = {}, true
    for i = 26, 50 do
      local text = st.logsList[i].labelText
      if type(text) ~= "string" then complete = false else expected[#expected + 1] = text end
    end
    check(nextFits and complete and labels == table.concat(expected, "|"),
      "full window hosted, Next: the build draws logs 26 to 50", string.sub(labels, 1, 80))
  end

  -- The whole open, hosted: the build starts the scan, the wakeups walk it and fit the first window,
  -- and every page build happens only when the page asked for one. Each call fits a widget call,
  -- and the list is drawn.
  do
    listingStub(60)
    local open = loadPage()
    local ost = find(open.wakeup, "state")
    local asked = true
    local octx = { children = {}, x = 0, y = 0, w = 480, h = 270, requestRebuild = function() asked = true end }
    local passes, builds, stopped, drawn = 0, 0, 0, false
    -- Which wakeup ended the scan and which ended the fitting, and whether each asked for a build:
    -- the scan's end leaves the build to the fitting, so only the fitting's end may ask.
    local scanEndAsked, layoutEndAsked = nil, nil
    while passes < 400 and not drawn do
      passes = passes + 1
      if asked then
        asked = false
        octx.children = {}
        local ok = ceilingCall(open.build, octx)
        builds = builds + 1
        if not ok then stopped = stopped + 1 end
        drawn = button(octx, "btn_view") ~= nil
      end
      if not drawn then
        local wasScanned, wasPending = ost.scanned == true, ost.layoutPending == true
        local ok = ceilingCall(open.wakeup, octx)
        if not ok then stopped = stopped + 1 end
        if not wasScanned and ost.scanned == true then scanEndAsked = asked end
        if wasPending and not ost.layoutPending then layoutEndAsked = asked end
      end
    end
    check(drawn and stopped == 0 and ost.scanned == true and not ost.layoutPending,
      "open hosted: scan, fitting and list build, each call within a widget call, the list drawn",
      passes .. " passes, " .. builds .. " builds, " .. stopped .. " stopped")
    check(scanEndAsked == false and layoutEndAsked == true,
      "open hosted: the scan's end asks for no build, the end of the fitting does",
      "scan end " .. tostring(scanEndAsked) .. ", fitting end " .. tostring(layoutEndAsked))
  end

  hosted = false
  local tool = loadPage()
  local tst = find(tool.wakeup, "state")
  tst.logsList, tst.scanned, tst.listTop = fullWindow(), true, 0
  local tctx = { children = {}, x = 0, y = 0, w = 480, h = 270, requestRebuild = function() end }
  local toolFits, toolUsed = ceilingCall(tool.build, tctx)
  check(not toolFits, "control: the tool's build of the same window spends more than a widget call", toolUsed)
  tctx.children = {}
  tool.build(tctx)
  check(hostedLabels ~= "" and hostedLabels == rowLabels(tctx), "full window: hosted rows carry the lines the tool's build makes")
  hosted = true
end

for _, isHosted in ipairs({ true, false }) do
  local label = "graph from the list " .. (isHosted and "hosted" or "tool")
  local page, st, ctx = listPage(isHosted)
  local before = reads.bytes
  button(ctx, "graph_open").press()
  check(st.view == "graph" and st.direct and not st.loading, label .. ": opens the plot view")
  local G = find(page.wakeup, "Graph")
  local wakeups = 0
  while G and G.isBusy() and wakeups < 100000 do page.wakeup(ctx); wakeups = wakeups + 1 end
  check(G ~= nil and not G.isBusy() and #G.getSessions() == 1, label .. ": the log is indexed")
  check(G ~= nil and not G.hasSummary(), label .. ": no summary was read")
  -- The view built on the finished index is the curve chooser, not an error. With the shared
  -- controls stubbed out the chooser says graph_no_columns, which only the chooser says.
  ctx.children = {}
  page.build(ctx)
  local errorShown, chooser = false, false
  for _, c in ipairs(ctx.children) do
    if type(c.text) == "string" and string.find(c.text, "graph_err", 1, true) then errorShown = true end
    if c.text == "graph_no_columns" or c.text == "graph_show" then chooser = true end
  end
  check(chooser and not errorShown, label .. ": the view is the curve chooser")
  check(reads.bytes - before == #files[LOG], label .. ": the file is read once", reads.bytes - before)
  G.setGeometry(0, 0, 760, 200)
  check(plot(G, { 3, 4 }) and not G.isCurveEmpty(1), label .. ": a plot is drawn")
  page.onBack(ctx)
  check(st.selectedFile == nil and st.view == nil and find(page.wakeup, "Graph") == nil,
    label .. ": Back returns to the list and releases the engine")
  -- Control: View reads the summary as before, in more wakeups than the index alone.
  ctx.children = {}
  page.build(ctx)
  button(ctx, "btn_view").press()
  ctx.children = {}
  page.build(ctx)
  local viewWakeups = 0
  while st.loading and viewWakeups < 100000 do page.wakeup(ctx); viewWakeups = viewWakeups + 1 end
  check(st.summary ~= nil, label .. ": View still reads the summary")
  if isHosted then
    check(wakeups < viewWakeups, label .. ": fewer wakeups than the summary walk", wakeups .. " vs " .. viewWakeups)
  end
  page.onClose()
end

-- #969: the tick that finishes the index answers true and the page rebuilds. Where that answer
-- is lost -- the call stopped after the engine went idle -- the next wakeup rebuilds anyway.
do
  local page, st, ctx = listPage(true)
  local rebuilds = 0
  ctx.requestRebuild = function() rebuilds = rebuilds + 1 end
  button(ctx, "graph_open").press()
  ctx.children = {}
  page.build(ctx)
  check(ctx.children[1] and type(ctx.children[1].progress) == "function", "lost completion: the loading notice is up")
  local G = find(page.wakeup, "Graph")
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  rebuilds = 0
  page.wakeup(ctx)
  check(rebuilds == 1, "lost completion: the next wakeup rebuilds once", rebuilds)
  page.wakeup(ctx)
  check(rebuilds == 1, "lost completion: and not again", rebuilds)
  page.onClose()
end

-- Stops at every instruction of a call, each in a fresh setup: `setup()` returns the state to
-- stop in, `call(state)` is stopped once at instruction n, `judge(state, stopped)` answers true
-- when the outcome is acceptable. Answers the number of stops and of bad outcomes.
local function sweep(setup, call, judge, limit)
  local total = 0
  do
    local st = setup()
    pcall(function()
      debug.sethook(function() total = total + 1 end, "", 1)
      call(st)
      debug.sethook()
    end)
    debug.sethook()
  end
  if limit and total > limit then total = limit end
  local bad, firstBad = 0, nil
  for stopAt = 1, total do
    local st = setup()
    local n = 0
    local ok = pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then debug.sethook(); error("stop", 0) end
      end, "", 1)
      call(st)
      debug.sethook()
    end)
    debug.sethook()
    local fine, why = judge(st, not ok)
    if not fine then
      bad = bad + 1
      firstBad = firstBad or (stopAt .. ": " .. tostring(why))
    end
  end
  return total, bad, firstBad
end

local function settleG(G) local n = 0; while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end end

-- #970: an index pass stopped while it reads the row that sets the clock back can miss that
-- session boundary; the extraction of the first flight still ends at the row whose time runs
-- backwards, so the later flight's 48 never joins it.
do
  local path = "/LOGS/Back-2026-10-01-120000.csv"
  local nl = string.char(10)
  files[path] = "Date,Time,Vbat(V)" .. nl
    .. "2026-10-01,12:00:00.000,24" .. nl .. "2026-10-01,12:00:10.000,24" .. nl
    .. "2026-10-01,12:00:05.000,48" .. nl .. "2026-10-01,12:00:15.000,48" .. nl
  local total, bad, firstBad = sweep(function()
    local G = assert(loadfile(GRAPH))()
    G.open(path, { stats = false })
    return { G = G }
  end, function(st) settleG(st.G) end, function(st)
    local G = st.G
    settleG(G)
    if #G.getSessions() == 0 then return true end
    G.setGeometry(0, 0, 760, 200)
    G.selectSession(1)
    plot(G, { 3 })
    local _, hi = G.getCurveRange(1)
    G.close()
    return hi == nil or hi < 30, hi
  end)
  check(total > 100 and bad == 0, "index stopped at each of its " .. total .. " instructions: flight 1 never reads flight 2", firstBad)
  files[path] = nil
end

-- #961: a change of flight stopped at any instruction while the old flight's plot is still being
-- computed: Show with the same curves afterwards plots the flight selected.
do
  local TWO = "/LOGS/Two-2026-10-01-120000.csv"
  local second = makeLog(300, 12 * 3600 + 600)
  files[TWO] = makeLog(300, 12 * 3600) .. string.sub(second, string.find(second, string.char(10), 1, true) + 1)
  local total, bad, firstBad = sweep(function()
    local G = indexedGraph(TWO)
    G.selectSession(1); settleG(G)
    plot(G, { 3, 4 })
    G.selectSession(1)                     -- the old flight's pass, left running
    local n = 0
    while G.getPhase() ~= "pts" and G.isBusy() and n < 10000 do G.tick(); n = n + 1 end
    return { G = G }
  end, function(st) st.G.selectSession(2) end, function(st)
    local G = st.G
    settleG(G)
    plot(G, { 3, 4 })
    local s = G.getSessions()[G.getSessionIndex()]
    local w0, w1 = G.getWindow()
    local fine = not G.isCurveEmpty(1) and w0 >= s.t0 and w1 <= s.t1
    G.close()
    return fine, w0
  end)
  check(total > 5 and bad == 0, "flight change stopped mid-pass at each of " .. total .. " instructions: Show plots the selected flight", firstBad)
  files[TWO] = nil
end

-- #794: a curve change stopped at any instruction shows no reading under a curve it has no
-- points for.
do
  local total, bad, firstBad = sweep(function()
    local G = indexedGraph()
    plot(G, { 3 })
    return { G = G }
  end, function(st) st.G.applyColumns({ 4 }) end, function(st)
    local G = st.G
    local readout = G.getReadout()
    local fine = true
    for k = 1, #readout do
      if G.isCurveEmpty(k) and readout[k].value ~= nil then fine = false end
    end
    G.close()
    return fine, readout[1] and readout[1].name
  end)
  check(total > 20 and bad == 0, "curve change stopped at each of " .. total .. " instructions: no reading without points", firstBad)
end

-- #969: the wakeup that finds the index finished, stopped at any instruction: the next one still
-- asks for the rebuild, and the notice does not stay up.
do
  local total, bad, firstBad = sweep(function()
    local page, st, ctx = listPage(true)
    local counter = { n = 0 }
    ctx.requestRebuild = function() counter.n = counter.n + 1 end
    button(ctx, "graph_open").press()
    ctx.children = {}
    page.build(ctx)
    local G = find(page.wakeup, "Graph")
    local n = 0
    while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
    return { page = page, ctx = ctx, counter = counter }
  end, function(st) st.page.wakeup(st.ctx) end, function(st)
    st.page.wakeup(st.ctx)
    local fine = st.counter.n >= 1
    st.page.onClose()
    return fine, st.counter.n
  end)
  check(total > 5 and bad == 0, "finished-index wakeup stopped at each of " .. total .. " instructions: a rebuild is asked for", firstBad)
end

-- The tick that ends a window read, stopped at each of its instructions: the read's bucket set is
-- handed to the re-bucketing, so a plot of the window is drawn, never an empty one. A stop may
-- cost the row the tick was on (the pump has moved past it), so only an unstopped tick has to
-- draw exactly the uninterrupted read's points.
do
  local function freshExtract()
    local G = assert(loadfile(GRAPH))()
    G.open(LOG, { stats = false })
    settleG(G)
    G.setGeometry(0, 0, 760, 200)
    G.applyColumns({ 3, 4 })
    return G
  end
  local R = freshExtract()
  local lastTick, guard = 0, 0
  while R.isBusy() and guard < 100000 do
    if R.getPhase() == "extract" then lastTick = lastTick + 1 end
    R.tick()
    guard = guard + 1
  end
  check(not R.isBusy(), "end of a window read: the uninterrupted read finishes")
  local refPts = R.getPoints(1)
  local function samePoints(pts)
    if type(pts) ~= "table" or #pts ~= #refPts or #pts == 0 then return false end
    for i = 1, #pts do
      if pts[i][1] ~= refPts[i][1] or pts[i][2] ~= refPts[i][2] then return false end
    end
    return true
  end
  local total, bad, firstBad = sweep(function()
    local G = freshExtract()
    local n, guard = 0, 0
    while G.isBusy() and guard < 100000 do
      if G.getPhase() == "extract" then
        n = n + 1
        if n == lastTick then break end
      end
      G.tick()
      guard = guard + 1
    end
    assert(n == lastTick, "end of a window read: setup did not reach the last extract tick")
    return { G = G }
  end, function(st) st.G.tick() end, function(st, stopped)
    settleG(st.G)
    local pts = st.G.getPoints(1)
    local fine = not st.G.isBusy() and not st.G.isCurveEmpty(1) and #pts == #refPts and (stopped or samePoints(pts))
    st.G.close()
    return fine, #pts .. " points of " .. #refPts
  end)
  check(lastTick > 1 and #refPts > 0 and total > 50 and bad == 0,
    "end of a window read stopped at each of its " .. total .. " instructions: the window's plot is drawn", firstBad)
end

-- The line pump: a walk stopped at any instruction hands no row on twice. Twelve rows of about
-- 900 bytes span three 4 kB chunks, so every chunk change is among the stops. A stop may cost
-- rows (the read from the card has already moved on); it may never count one twice.
do
  local path = "/LOGS/Long-2026-10-01-120000.csv"
  local nl = string.char(10)
  local filler = string.rep("x", 880)
  local out = { "Date,Time,Vbat(V),Note" }
  for i = 0, 11 do
    out[#out + 1] = string.format("2026-10-01,12:00:%02d.000,%d,%s", i, 20 + i % 5, filler)
  end
  files[path] = table.concat(out, nl) .. nl
  local total, bad, firstBad = sweep(function()
    local G = assert(loadfile(GRAPH))()
    G.open(path, { stats = true })
    return { G = G, S = find(G.tick, "S") }
  end, function(st) settleG(st.G) end, function(st)
    settleG(st.G)
    local samples = st.S.stats and st.S.stats.totalSamples or 0
    local lines = st.S.nline or 0
    st.G.close()
    return samples <= 12 and lines <= 12, samples .. " samples, " .. lines .. " index lines"
  end)
  check(total > 500 and bad == 0, "walk stopped at each of its " .. total .. " instructions: no row counted twice", firstBad)
  files[path] = nil
end

-- The plot view reports every read of the card with the loading notice, its bar following the
-- engine, and the plot comes back once the read is done. The view is built only when the page
-- asks for it, as the host does: the index pass, the chosen curves, a zoom to a window not read
-- yet, and a read whose finishing tick lost its answer. Control: a zoom back to the window
-- already read reads nothing and leaves the plot up.
do
  local page, st, ctx = listPage(true)
  local pending = false
  ctx.requestRebuild = function() pending = true end
  local function rebuildView() pending = false; ctx.children = {}; page.build(ctx) end
  local function untilRebuild()
    local k = 0
    pending = false
    while not pending and k < 20000 do page.wakeup(ctx); k = k + 1 end
    return pending
  end
  local function notice()
    for _, c in ipairs(ctx.children) do
      if c.title == "loading_title" then return c end
    end
    return nil
  end
  local G
  local function plotted()
    return notice() == nil and not G.isBusy() and not G.isCurveEmpty(1) and #G.getPoints(1) > 0
  end
  rebuildView()
  button(ctx, "graph_open").press()
  G = find(page.wakeup, "Graph")
  rebuildView()
  local n = notice()
  check(n ~= nil and n.message == "graph_scanning" and type(n.progress) == "function",
    "plot view: the index pass shows the loading notice", n and n.message)
  check(untilRebuild(), "plot view: the page asks for a build once the index is done")
  rebuildView()
  check(notice() == nil and not G.isBusy(), "plot view: the chooser follows the index")
  check(G.applyColumns({ 3, 4 }), "plot view: curves applied")
  st.pickCurves = false
  rebuildView()
  n = notice()
  check(n ~= nil and n.message == "graph_reading", "plot view: reading the chosen curves shows the loading notice", n and n.message)
  local p0 = n and n.progress() or 1
  local k = 0
  while n and G.getReading() == "window" and n.progress() <= p0 and k < 100000 do G.tick(); k = k + 1 end
  check(n ~= nil and G.getReading() == "window" and n.progress() > p0, "plot view: the notice's bar follows the read")
  check(untilRebuild(), "plot view: the page asks for a build once the curves are read")
  rebuildView()
  check(plotted(), "plot view: the plot is drawn once the read is done")
  local zooms = 0
  repeat
    button(ctx, "+").press()
    zooms = zooms + 1
    rebuildView()
    n = notice()
    if n == nil then untilRebuild(); rebuildView() end
  until n ~= nil or zooms >= 6
  check(n ~= nil and n.message == "graph_reading", "plot view: a zoom to a window not read yet shows the notice", zooms)
  check(untilRebuild(), "plot view: the page asks for a build once the zoomed window is read")
  rebuildView()
  check(plotted(), "plot view: the zoomed plot is drawn once its window is read")
  local before = reads.bytes
  button(ctx, "graph_full").press()
  check(pending, "plot view: a zoom back asks for a build")
  rebuildView()
  check(notice() == nil and reads.bytes == before, "plot view: a zoom back to the window already read keeps the plot up")
  untilRebuild()
  rebuildView()
  check(plotted() and reads.bytes == before, "plot view: and draws it without reading", reads.bytes - before)
  -- The tick that finishes a window read answers true; where that answer is lost, the next
  -- wakeup still asks for the build that takes the notice down.
  check(G.applyColumns({ 5 }), "lost window completion: other curves applied")
  rebuildView()
  check(notice() ~= nil, "lost window completion: the notice is up")
  k = 0
  while G.isBusy() and k < 100000 do G.tick(); k = k + 1 end
  check(untilRebuild(), "lost window completion: the next wakeup asks for a build")
  rebuildView()
  check(plotted(), "lost window completion: the plot is drawn")
  page.onClose()
end

-- #607, #469: one log per day. EdgeTX then appends every flight of a day to one file and writes the
-- header only when the file is new, one field per sensor the model logs at that moment. A flight of
-- `seconds` at ten rows a second; `extra` puts the value of a sensor found later before Vbat.
local DAY_HEADER = "Date,Time,1RSS(dB),Vbat(V),Curr(A),Hspd(rpm),Thr(%),ARM,LSW,TxBat(V)"
local function dayFlight(out, startSec, seconds, volts, extra)
  for i = 0, seconds * 10 - 1 do
    local t = startSec + i / 10
    out[#out + 1] = string.format("2026-10-01,%02d:%02d:%02d.%03d,-60,%s%.1f,10.0,1800,50,3,0x0,8.1",
      math.floor(t / 3600), math.floor(t / 60) % 60, math.floor(t) % 60, (i % 10) * 100, extra or "", volts)
  end
end
local function dayFile(fill, header)
  local out = { header or DAY_HEADER }
  fill(out)
  return table.concat(out, string.char(10)) .. string.char(10)
end
local function summarised(path)
  local G = assert(loadfile(GRAPH))()
  G.open(path, { stats = true })
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  return G
end
local DAY = "/LOGS/Heli-2026-10-01.csv"

-- The summary is one flight's, the newest first, and each flight has figures of its own.
do
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 100, 44); dayFlight(o, 43200, 50, 40) end)
  local G = summarised(DAY)
  check(#G.getSessions() == 2 and G.getSessionIndex() == 2, "day file: two flights, the newest selected", G.getSessionIndex())
  local s = G.getSummary()
  check(s.durationStr == "00:49 min" and s.sampleCount == 500, "day file: the newest flight's time and rows",
    s.durationStr .. " " .. s.sampleCount)
  check(s.vStart == 40 and s.vMax == 40, "day file: the newest flight's voltage", s.vStart .. " " .. s.vMax)
  check(math.floor(s.mah) == 136, "day file: the consumption worked out over the flight, not the day", s.mah)
  G.selectSession(1)
  s = G.getSummary()
  check(s.durationStr == "01:39 min" and s.sampleCount == 1000 and s.vEnd == 44, "day file: the first flight's figures",
    s.durationStr .. " " .. s.sampleCount .. " " .. s.vEnd)
  check(s.leftOut == 0, "day file: no row left out", s.leftOut)
  G.close()
end

-- A sensor found between two flights: the later rows count and carry the time, their values stand
-- under no name of the header and are left out of the summary and the plot. Control: flight 1.
do
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 100, 44); dayFlight(o, 43200, 50, 40, "7,") end)
  local G = summarised(DAY)
  local s = G.getSummary()
  check(s.durationStr == "00:49 min" and s.sampleCount == 500 and s.leftOut == 500, "sensor added: rows and time counted, values left out",
    s.durationStr .. " " .. s.sampleCount .. " " .. tostring(s.leftOut))
  check(s.vEnd == nil and s.cPeak == nil and s.mah == nil and s.rMax == nil and s.thrMax == nil,
    "sensor added: no figure is read from another sensor's column", tostring(s.vEnd) .. " " .. tostring(s.cPeak))
  G.setGeometry(0, 0, 760, 200)
  plot(G, { 4, 5 })
  local rows, left = G.getRowsLeftOut()
  check(G.isCurveEmpty(1) and G.isCurveEmpty(2) and rows == 500 and left == 500, "sensor added: the plot draws none of them",
    rows .. " " .. left)
  G.selectSession(1)
  s = G.getSummary()
  check(s == nil or s.vEnd == 44, "sensor added: flight 1 keeps its figures (control)")
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  rows, left = G.getRowsLeftOut()
  check(not G.isCurveEmpty(1) and rows == 1000 and left == 0, "sensor added: flight 1 is plotted (control)", rows .. " " .. left)
  check(G.getSummary().vEnd == 44 and G.getSummary().cPeak == 10, "sensor added: flight 1's figures", G.getSummary().vEnd)
  G.close()
end

-- A sensor deleted between two flights: the rows of the later one are short. The summary and the plot
-- leave them out and count them, also where the curve's column lies past a short row's last field.
do
  files[DAY] = dayFile(function(o)
    dayFlight(o, 36000, 100, 44)
    local from = #o + 1
    dayFlight(o, 43200, 50, 40)
    for i = from, #o do o[i] = string.gsub(o[i], ",%-60,", ",", 1) end
  end)
  local G = summarised(DAY)
  local s = G.getSummary()
  check(s.sampleCount == 500 and s.leftOut == 500 and s.vEnd == nil, "sensor deleted: rows counted, values left out",
    s.sampleCount .. " " .. tostring(s.leftOut) .. " " .. tostring(s.vEnd))
  G.setGeometry(0, 0, 760, 200)
  for _, col in ipairs({ 4, 10 }) do
    plot(G, { col })
    local rows, left = G.getRowsLeftOut()
    check(G.isCurveEmpty(1) and rows == 500 and left == 500, "sensor deleted: column " .. col .. " draws none of them", rows .. " " .. left)
  end
  G.selectSession(1)
  local n = 0
  while G.isBusy() and n < 100000 do G.tick(); n = n + 1 end
  check(not G.isCurveEmpty(1), "sensor deleted: flight 1 is plotted (control)")
  G.close()
end

-- A sensor found while the log runs: the figures come from the rows the header describes.
do
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 20, 44); dayFlight(o, 36020, 30, 40, "99,") end)
  local G = summarised(DAY)
  local s = G.getSummary()
  check(#G.getSessions() == 1 and s.sampleCount == 500 and s.leftOut == 300, "sensor added in flight: 300 of 500 rows left out",
    s.sampleCount .. " " .. tostring(s.leftOut))
  check(s.vMin == 44 and s.vMax == 44 and s.cPeak == 10, "sensor added in flight: the figures of the other 200",
    s.vMin .. " " .. s.vMax .. " " .. s.cPeak)
  check(s.durationStr == "00:49 min", "sensor added in flight: the whole flight's time", s.durationStr)
  G.close()
end

-- No capacity in the log: the consumption is worked out from the current, and not at all where rows were
-- left out. One such row is usually the last one, cut short, and no news: the estimate stands. A capacity
-- reading is the log's own and stands beside rows left out.
do
  local CAPA = "Date,Time,1RSS(dB),Vbat(V),Curr(A),Capa(mAh),Thr(%),ARM,LSW,TxBat(V)"
  for _, case in ipairs({
    { "no row left out (control)", 0, DAY_HEADER, 136 }, { "one row left out", 1, DAY_HEADER, 136 },
    { "two rows left out", 2, DAY_HEADER, nil }, { "two rows left out, a capacity in the log", 2, CAPA, 1800 },
  }) do
    files[DAY] = dayFile(function(o)
      dayFlight(o, 36000, 50, 44)
      for i = #o - case[2] + 1, #o do o[i] = string.sub(o[i], 1, 30) end
    end, case[3])
    local G = summarised(DAY)
    local s = G.getSummary()
    check(s.leftOut == case[2] and s.cAvg == 10 and (s.mah and math.floor(s.mah)) == case[4],
      "consumption, " .. case[1], tostring(s.leftOut) .. " " .. tostring(s.mah))
    G.close()
  end
end

-- Sensors found while the log runs and put behind the others, as EdgeTX does it: a model of eight
-- sensors, then eleven, with the sticks and the rest behind them. The sensors of the header stay in
-- their places and are read to the end; a stick has moved and is left out. A text, a date and a GPS
-- position change with the flight and are no other shape.
do
  local head = "Date,Time,1RSS(dB),FM,Clk,GPS,Vbat(V),Curr(A),Capa(mAh),Hspd(rpm),Vbec(V),Rud,Ele,LSW,CH1(us),TxBat(V)"
  local function rows(o, from, to, extra)
    for i = from, to do
      o[#o + 1] = string.format("2026-10-01,12:%02d:%02d.%d00,-%d,%s,%s,%s,%.2f,%.1f,%d,%d,40.5,%s%d,-1024,0x0000000000000028,1500,8.1",
        i // 600, i // 10 % 60, i % 10, 60 + i % 9, i < 300 and '"ACRO"' or '"ANGLE"',
        i < 100 and "   0-00-00 00:00:00" or "2026-10-01 12:00:01", i < 200 and "" or "25.997300 -97.157200",
        44 - i / 500, i % 50 + 0.5, i * 2, 1800 + i % 7, extra or "", i % 1024)
    end
  end
  files[DAY] = dayFile(function(o) rows(o, 0, 149); rows(o, 150, 999, "6.0,5000,23.70,") end, head)
  local G = summarised(DAY)
  local s = G.getSummary()
  check(#G.getSessions() == 1 and s.sampleCount == 1000 and s.leftOut == 0, "sensors behind the others: no row left out", tostring(s.leftOut))
  check(s.vStart == 44 and s.vEnd == 42 and s.cPeak == 49.5 and s.mah == 1998 and s.rMax == 1806, "sensors behind the others: figures to the end",
    s.vEnd .. " " .. s.cPeak .. " " .. s.mah .. " " .. s.rMax)
  G.setGeometry(0, 0, 760, 200)
  plot(G, { 7, 10 })
  local _, left = G.getRowsLeftOut()
  local lo = G.getCurveRange(1)
  check(left == 0 and lo ~= nil and lo < 42.01, "sensors behind the others: plotted to the end", left .. " " .. tostring(lo))
  plot(G, { 7, 12 })
  _, left = G.getRowsLeftOut()
  check(left == 850, "sensors behind the others: a stick beside them has moved", left)
  -- Rows left out cost no more than rows read: every step of such a read fits a widget call.
  G.applyColumns({ 7, 8, 9, 12 })
  local worst = 0
  while G.isBusy() do
    local used = 0
    debug.sethook(function() used = used + 1 end, "", 1)
    G.tick()
    debug.sethook()
    if used > worst then worst = used end
  end
  check(worst > 5000 and worst < 18000, "sensors behind the others: a step over rows left out", worst)
  G.close()
  -- The last sensor of the header beside a new one of its shape: which is which cannot be told.
  G = summarised(DAY)
  G.setGeometry(0, 0, 760, 200)
  plot(G, { 11 })
  _, left = G.getRowsLeftOut()
  check(left == 850, "sensors behind the others: the last one beside one of its shape is left out", left)
  G.close()
  -- The same three put before Vbat, the place of deleted ones: left out.
  files[DAY] = dayFile(function(o)
    rows(o, 0, 149); rows(o, 150, 999)
    for i = 152, #o do o[i] = string.gsub(o[i], '(,"%u+")', "%1,5000,6.0,23.70", 1) end
  end, head)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 850 and s.vMin == 43.7, "sensors among the others: left out", tostring(s.leftOut) .. " " .. s.vMin)
  G.close()
  -- A sensor of the same shape as its neighbours put among them: in doubt, so left out.
  local ints = "Date,Time,1RSS(dB),2RSS(dB),Hspd(rpm),Capa(mAh),Rud,Ele,LSW,TxBat(V)"
  local function intRow(i, extra)
    return string.format("2026-10-01,12:00:%02d.%d00,-60,-61,%s1800,%d,0,0,0x0000000000000028,8.1", i // 10, i % 10, extra or "", i)
  end
  files[DAY] = dayFile(function(o) for i = 0, 599 do o[#o + 1] = intRow(i, i > 299 and "7," or nil) end end, ints)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 300 and s.mah == 299, "a whole number among whole numbers: left out", tostring(s.leftOut) .. " " .. s.mah)
  G.close()
  -- A sensor deleted in the middle, before and behind the wanted ones.
  files[DAY] = dayFile(function(o)
    rows(o, 0, 149); rows(o, 150, 999)
    for i = 152, #o do o[i] = string.gsub(o[i], ',"%u+"', "", 1) end
  end, head)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 850 and s.vMin == 43.7, "a sensor deleted before the voltage: left out", tostring(s.leftOut) .. " " .. s.vMin)
  G.close()
  -- Two sensors found, one into a gap and one behind all: the row looks right up to the headspeed.
  local gap = "Date,Time,Vbat(V),Curr(A),Capa(mAh),Hspd(rpm),EscT(C),Rud,Ele,LSW,TxBat(V)"
  local function gapRow(i, amid, behind)
    return string.format("2026-10-01,12:00:%02d.%d00,44.00,10.5,%d,%s1800,40,%s0,0,0x0000000000000028,8.1", i // 10, i % 10, i, amid, behind)
  end
  files[DAY] = dayFile(function(o) for i = 0, 599 do o[#o + 1] = gapRow(i, i > 299 and "7777," or "", i > 299 and "6.5," or "") end end, gap)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 300 and s.rMax == 1800 and s.tMax == 40, "one sensor into a gap and one behind all: left out",
    tostring(s.leftOut) .. " " .. s.rMax .. " " .. s.tMax)
  G.close()
  -- Changes on both sides of the headspeed, and a sensor switched off with two new ones behind: every
  -- column still has the shape it had, and only the row of equal shapes behind it gives the doubt.
  local even = "Date,Time,Vbat(V),Curr(A),Capa(mAh),Hspd(rpm),Eth,Fuel,Rud,Ele,LSW,TxBat(V)"
  for _, case in ipairs({ { "two gaps", "5,7777,1800,40,6.5,50" }, { "one gone, two behind", "1800,40,50,7,6.5" } }) do
    files[DAY] = dayFile(function(o)
      for i = 0, 599 do
        o[#o + 1] = string.format("2026-10-01,12:00:%02d.%d00,44.00,10.5,%s,0,0,0x0000000000000028,8.1", i // 10, i % 10,
          i > 299 and case[2] or "5,1800,40,50")
      end
    end, even)
    G = summarised(DAY)
    s = G.getSummary()
    check(s.leftOut == 300 and s.rMax == 1800 and s.mah == 5, "equal shapes, " .. case[1] .. ": left out",
      tostring(s.leftOut) .. " " .. s.rMax .. " " .. s.mah)
    G.close()
  end
  -- A switch the pilot named ARM is not the arming sensor, and does not take wider rows away.
  local armed = string.gsub(head, "Ele,LSW", "Ele,ARM,LSW")
  files[DAY] = dayFile(function(o)
    rows(o, 0, 149); rows(o, 150, 999, "6.0,5000,23.70,")
    for i = 2, #o do o[i] = string.gsub(o[i], ",0x", ",0,0x", 1) end
  end, armed)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 0 and s.rMax == 1806, "a switch named ARM is no sensor", tostring(s.leftOut) .. " " .. s.rMax)
  G.close()
  -- What was right for one flight is asked again for the next: the same number of columns, once with
  -- the new sensor behind the others, once before the voltage with another one gone.
  files[DAY] = dayFile(function(o)
    rows(o, 0, 149)
    for i = 0, 99 do o[#o + 1] = string.format("2026-10-01,14:00:%02d.%d00,-60,\"ACRO\",2026-10-01 12:00:01,,41.00,7.5,5,1700,40.5,6.0,0,0,0x0000000000000028,1500,8.1", i // 10, i % 10) end
    for i = 0, 99 do o[#o + 1] = string.format("2026-10-01,16:00:%02d.%d00,-60,\"ACRO\",2026-10-01 12:00:01,,99,41.00,7.5,5,1700,40.5,0,0,0x0000000000000028,1500,8.1", i // 10, i % 10) end
  end, head)
  G = summarised(DAY)
  local got = {}
  for i = 1, 3 do G.selectSession(i); s = G.getSummary(); got[i] = tostring(s.leftOut) .. " " .. tostring(s.vEnd) end
  check(got[1] == "0 43.7" and got[2] == "0 41.0" and got[3] == "100 nil", "each flight's rows are judged anew", table.concat(got, " | "))
  G.setGeometry(0, 0, 760, 200)
  for i, want in ipairs({ 0, 0, 100 }) do
    G.selectSession(i); plot(G, { 7 })
    while G.isBusy() do G.tick() end
    _, left = G.getRowsLeftOut()
    check(left == want, "each flight's rows are judged anew: plot of flight " .. i, left)
  end
  G.close()
  -- A text with a comma in it moves nothing and is no reason to read one value for another.
  files[DAY] = dayFile(function(o)
    rows(o, 0, 149); rows(o, 150, 999)
    for i = 152, #o do o[i] = string.gsub(o[i], '"%u+"', '"A,B"', 1) end
  end, head)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 850 and s.vMin == 43.7 and s.cPeak == 49.5, "a text with a comma: left out", tostring(s.leftOut) .. " " .. s.vMin .. " " .. s.cPeak)
  G.close()
  -- A file whose first row already differs has no row to compare with.
  files[DAY] = dayFile(function(o) rows(o, 0, 149, "6.0,5000,23.70,"); rows(o, 150, 159); rows(o, 160, 299, "6.0,5000,23.70,") end, head)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.sampleCount == 300 and s.leftOut == 290, "first row of another width: only rows of the header's width are read", tostring(s.leftOut))
  G.close()
  -- Damaged rows: a row that ends inside a value and goes on with the next row, before the voltage,
  -- inside it and behind all figures. The end is that of a good row each time, so all three could
  -- have moved: left out, and never a number put together from two rows.
  for _, case in ipairs({ { "before the voltage", '"ACRO"', 1 }, { "inside the voltage", "44.00", 1 }, { "behind the figures", "-1024", 1 } }) do
    files[DAY] = dayFile(function(o)
      rows(o, 0, 9)
      local at = string.find(o[4], case[2], 1, true)
      o[4] = string.sub(o[4], 1, at + 1) .. o[5]
      table.remove(o, 5)
    end, head)
    G = summarised(DAY)
    s = G.getSummary()
    check(s.sampleCount == 9 and s.leftOut == case[3] and s.vMax == 44 and s.vMin > 43.97 and s.rMax == 1806,
      "a damaged row, cut " .. case[1], tostring(s.leftOut) .. " " .. s.vMin .. ".." .. s.vMax .. " " .. s.rMax)
    G.close()
  end
  -- A damaged row with as many columns as the good rows after it does not speak for them, in the
  -- summary and in the plot. Two in a row do: the answer is kept from there on, for the cost of it.
  for _, case in ipairs({ { "no damaged row (control)", 0, 0 }, { "one damaged row", 1, 1 }, { "two damaged rows", 2, 20 } }) do
    files[DAY] = dayFile(function(o)
      rows(o, 0, 9); rows(o, 10, 29, "6.0,5000,23.70,")
      for i = 12, 11 + case[2] do                -- three fields too many in front, none behind
        o[i] = string.gsub(string.gsub(o[i], ",6.0,5000,23.70,", ",", 1), "^([^,]*,[^,]*),", "%1,7,7,7,")
      end
    end, head)
    G = summarised(DAY)
    s = G.getSummary()
    G.setGeometry(0, 0, 760, 200)
    plot(G, { 7, 10 })
    _, left = G.getRowsLeftOut()
    local want, low = case[2] < 2 and 43.94 or 43.98, G.getCurveRange(1)
    check(s.sampleCount == 30 and s.leftOut == case[3] and left == case[3] and s.vEnd == want and low <= want and low > want - 0.02,
      case[1] .. " before good ones of its width", s.leftOut .. " " .. left .. " " .. s.vEnd .. " " .. low)
    G.close()
  end
  -- Two damaged rows with a short one between them are not two in a row, in the plot either.
  files[DAY] = dayFile(function(o)
    rows(o, 0, 9); rows(o, 10, 29, "6.0,5000,23.70,")
    for _, i in ipairs({ 12, 14 }) do
      o[i] = string.gsub(string.gsub(o[i], ",6.0,5000,23.70,", ",", 1), "^([^,]*,[^,]*),", "%1,7,7,7,")
    end
    o[13] = string.sub(o[13], 1, 30)
  end, head)
  G = summarised(DAY)
  s = G.getSummary()
  G.setGeometry(0, 0, 760, 200)
  plot(G, { 7, 10 })
  _, left = G.getRowsLeftOut()
  check(s.leftOut == 3 and left == 3 and s.vEnd == 43.94, "two damaged rows with a short one between them", s.leftOut .. " " .. left .. " " .. s.vEnd)
  G.close()
  -- One sensor deleted and two added: the last sensor of the header has moved to the front and one of
  -- its shape stands in its place. Left out, never 4.1 V for a battery of 43.9 V.
  files[DAY] = dayFile(function(o)
    o[#o + 1] = "2026-10-01,12:00:00.000,10.0,44.0,0,0,0x0,8.1"
    for i = 1, 3 do o[#o + 1] = "2026-10-01,12:00:00." .. i .. "00,43.9,4.1,1800,0,0,0x0,8.1" end
  end, "Date,Time,Curr(A),Vbat(V),Rud,Ele,LSW,TxBat(V)")
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 3 and s.vEnd == 44 and s.cPeak == 10, "the last sensor moved to the front: left out", s.leftOut .. " " .. s.vEnd .. " " .. s.cPeak)
  G.close()
  -- Rows cut inside a wanted column and behind all of them.
  files[DAY] = dayFile(function(o) rows(o, 0, 9); o[4] = string.sub(o[4], 1, string.find(o[4], "44.00,", 1, true)); o[6] = string.sub(o[6], 1, -20) end, head)
  G = summarised(DAY)
  s = G.getSummary()
  check(s.leftOut == 2 and s.vMin > 43.9, "a row cut inside the voltage and one cut behind all figures are left out", tostring(s.leftOut) .. " " .. s.vMin)
  G.close()
end

-- The row check itself, over the number of columns: a log of 150 columns, a row one field short and
-- one field long, CRLF line ends, and a last row without a line end.
do
  local names, vals = {}, {}
  for i = 1, 147 do names[i] = "S" .. i; vals[i] = tostring(i) end
  local head = "Date,Time," .. table.concat(names, ",") .. ",Vbat(V)"
  local mid = table.concat(vals, ",")
  for _, eol in ipairs({ "\n", "\r\n" }) do
    local function row(ms, v) return "2026-10-01,12:00:00." .. ms .. "," .. mid .. v end
    files[DAY] = head .. eol .. row("000", ",24.0") .. eol .. row("100", "") .. eol .. row("200", ",7,24.0") .. eol .. row("300", ",") .. eol .. row("400", ",22.0")
    local G = summarised(DAY)
    local s = G.getSummary()
    local label = "150 columns, " .. (eol == "\n" and "LF" or "CRLF")
    check(s.sampleCount == 5 and s.leftOut == 2, label .. ": the short and the long row left out", s.sampleCount .. " " .. tostring(s.leftOut))
    check(s.vStart == 24 and s.vEnd == 22 and s.vMin == 22, label .. ": the others read", tostring(s.vStart) .. " " .. tostring(s.vEnd))
    -- The same rows in the plot, with the last column alone, with one before it, and four curves.
    G.setGeometry(0, 0, 760, 200)
    for _, cols in ipairs({ { 150 }, { 3, 150 }, { 3 }, { 3, 60, 100, 149 } }) do
      plot(G, cols)
      local rows, left = G.getRowsLeftOut()
      check(rows == 5 and left == 2, label .. ": plot of " .. #cols .. " curves up to column " .. cols[#cols], rows .. " " .. left)
      for k = 1, #cols do
        local lo, hi = G.getCurveRange(k)
        local from, to = cols[k] - 2, cols[k] - 2
        if cols[k] == 150 then from, to = 22, 24 end
        check(lo ~= nil and lo <= from and hi >= to and hi - lo < 4, label .. ": column " .. cols[k] .. " holds its own value",
          tostring(lo) .. ".." .. tostring(hi))
      end
    end
    G.close()
  end
end

-- A carriage return inside a row ends nothing: the row has one column too many.
do
  local nl = string.char(10)
  files[DAY] = "Date,Time,Vbat(V),Curr(A)" .. nl .. "2026-10-01,12:00:00.000,24,5" .. nl
    .. "2026-10-01,12:00:00.100,99,88" .. string.char(13) .. ",77" .. nl .. "2026-10-01,12:00:00.200,23,6" .. nl
  local G = summarised(DAY)
  local s = G.getSummary()
  check(s.leftOut == 1 and s.vMax == 24 and s.cPeak == 6, "carriage return inside a row: left out",
    tostring(s.leftOut) .. " " .. s.vMax .. " " .. s.cPeak)
  G.close()
end

-- A file that starts with other columns than a date and a time is one flight, whatever stands there.
do
  local nl = string.char(10)
  files[DAY] = "Label,Time,Vbat(V)" .. nl .. "A,12:00:00.000,44" .. nl .. "B,12:00:00.100,40" .. nl
  local G = summarised(DAY)
  local s = G.getSummary()
  check(#G.getSessions() == 0 and s.sampleCount == 2 and s.vStart == 44 and s.vEnd == 40, "no date column: summarised as a whole",
    #G.getSessions() .. " " .. s.sampleCount)
  G.close()
end

-- A card that fails in the middle of a file without flights: Graph reads it again.
do
  files[DAY] = dayFile(function(o)
    for i = 0, 999 do o[#o + 1] = string.format("2026-10-01,12:%02d:%02d,-60,44.0,10.0,1800,50,3,0x0,8.1", i // 60, i % 60) end
  end)
  local realRead, chunks = io.read, 0
  io.read = function(h, n) chunks = chunks + 1; if chunks > 2 then return "" end return realRead(h, n) end
  local G = summarised(DAY)
  io.read = realRead
  G.open(DAY, { stats = true })
  check(G.isBusy(), "a walk cut short by the card is made again")
  while G.isBusy() do G.tick() end
  G.open(DAY, { stats = true })
  check(not G.isBusy() and G.getSummary().sampleCount == 1000, "and kept once it is whole", G.isBusy())
  G.close()
end

-- A file without a time the plot can read has a summary and no flight. Graph after it answers from
-- the walk already made instead of making it again. Control: the walk itself did read the file.
do
  files[DAY] = dayFile(function(o)
    for i = 0, 999 do o[#o + 1] = string.format("2026-10-01,12:%02d:%02d,-60,44.0,10.0,1800,50,3,0x0,8.1", i // 60, i % 60) end
  end)
  reads.bytes = 0
  local G = summarised(DAY)
  check(reads.bytes == #files[DAY] and G.hasSummary() and #G.getSessions() == 0, "no plot time: the summary's walk (control)", reads.bytes)
  reads.bytes = 0
  G.open(DAY, { stats = true })
  check(not G.isBusy() and reads.bytes == 0, "no plot time: Graph does not walk the file again", tostring(G.isBusy()))
  local s = G.getSummary()
  check(s ~= nil and s.durationStr == "16:39 min", "no plot time: the summary's figures", s and s.durationStr)
  G.close()
  G.open(DAY, { stats = true })
  check(G.isBusy(), "no plot time: a closed engine reads again (control)")
  G.close()
end

-- The index walk stopped once at every instruction of the row that starts the second flight: no
-- flight takes a row of the other, and no row is counted twice.
do
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 0.2, 44); dayFlight(o, 43200, 0.2, 40) end)
  local function walk(G) local n = 0; while G.isBusy() and n < 1000 do G.tick(); n = n + 1 end end
  -- An engine whose next tick reads the rows; what comes before is not stopped here.
  local newEngine = assert(loadfile(GRAPH))
  local function atRows()
    local G = newEngine()
    G.open(DAY, { stats = true })
    while G.getPhase() ~= "scan" do G.tick() end
    return G
  end
  local total, bad, firstBad, inside = 0, 0, nil, 0
  do
    local G = atRows()
    debug.sethook(function() total = total + 1 end, "", 1)
    walk(G)
    debug.sethook()
  end
  for stopAt = 1, total do
    local G = atRows()
    local n, stoppedIn = 0, nil
    pcall(function()
      debug.sethook(function()
        n = n + 1
        if n == stopAt then stoppedIn = debug.getinfo(2, "S").linedefined; debug.sethook(); error("stop", 0) end
      end, "", 1)
      walk(G)
      debug.sethook()
    end)
    debug.sethook()
    walk(G)
    local pump = debug.getinfo(find(G.tick, "pumpLines"), "S").linedefined
    if G.getError() == nil and stoppedIn ~= pump then
      inside = inside + 1
      if #G.getSessions() ~= 2 then bad = bad + 1; firstBad = firstBad or (stopAt .. ": " .. #G.getSessions() .. " flights") end
      local rows = 0
      for i = 1, #G.getSessions() do
        G.selectSession(i)
        local s = G.getSummary()
        if s then                            -- nil: stopped before the flight's first row was counted
          rows = rows + s.sampleCount
          if s.vMin ~= s.vMax or s.leftOut ~= 0 then bad = bad + 1; firstBad = firstBad or (stopAt .. ": mixed flights") end
        end
      end
      if rows > 4 then bad = bad + 1; firstBad = firstBad or (stopAt .. ": " .. rows .. " rows") end
    end
    G.close()
  end
  check(inside > 200 and bad == 0, "flight change in the walk, stopped at each of " .. inside .. " instructions", firstBad)
end

-- Other curves chosen, stopped at every instruction, then a zoom step instead of a second Show: what
-- is plotted under a name is that column. Vbat reads 44, Curr 10, Hspd 1800, Thr 50.
do
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 5, 44) end)
  local own = { ["Vbat"] = 44, ["Curr"] = 10, ["Hspd"] = 1800, ["Thr"] = 50 }
  local newEngine = assert(loadfile(GRAPH))
  local bad, stops, firstBad = 0, 0, nil
  for stopAt = 1, 6000 do
    local G = newEngine()
    G.open(DAY, { stats = false })
    while G.isBusy() do G.tick() end
    G.setGeometry(0, 0, 120, 100)
    plot(G, { 4 })
    local n = 0
    local stopped = not pcall(function()
      debug.sethook(function() n = n + 1; if n == stopAt then debug.sethook(); error("stop", 0) end end, "", 1)
      G.applyColumns({ 5, 6, 7 })
      debug.sethook()
    end)
    debug.sethook()
    local ok, err = pcall(function()
      while G.isBusy() do G.tick() end
      G.zoom(-1)
      while G.isBusy() do G.tick() end
    end)
    local curves = G.getCurves()
    for k = 1, #curves do
      local lo, hi = G.getCurveRange(k)
      local want = own[curves[k].name]
      if lo ~= nil and (want < lo or want > hi or hi - lo > want) then ok, err = false, curves[k].name .. " reads " .. lo .. ".." .. hi end
      local _, left = G.getRowsLeftOut()
      if left > 0 then ok, err = false, left .. " rows left out" end
    end
    if not ok then bad = bad + 1; firstBad = firstBad or (stopAt .. ": " .. tostring(err)) end
    G.close()
    if not stopped then
      check(#curves == 3 and not G.isCurveEmpty(3), "curve change: undisturbed, three curves (control)", #curves)
      break
    end
    stops = stops + 1
  end
  check(stops > 100 and bad == 0, "curve change stopped at each of its " .. stops .. " instructions, then a zoom step", firstBad)
end

-- The page: a chooser where the file holds more than one flight, shared by the summary and the
-- plot, and the line that says rows were left out. Control: a file of one flight has neither.
do
  local realControls = modules["ui/controls.lua"]
  _G.rfsuite.clearModule("ui/controls.lua") -- the module loader keeps what it has given out
  modules["ui/controls.lua"] = { appendComboSelect = function(children, _, _, _, label, options, value, onSelect)
    children[#children + 1] = { type = "choice", label = label, options = options, value = value, set = onSelect }
    return 45
  end }
  local function choice(ctx, label)
    for _, c in ipairs(ctx.children) do if c.type == "choice" and c.label == label then return c end end
    return nil
  end
  local function has(ctx, text)
    for _, c in ipairs(ctx.children) do
      if c.type == "label" and type(c.text) == "string" and string.find(c.text, text, 1, true) then return true end
    end
    return false
  end
  local function openView(path)
    local page, st, ctx = listPage(false)
    st.logsList[1].path = path
    ctx.children = {}; page.build(ctx)
    button(ctx, "btn_view").press()
    local n = 0
    while st.loading and n < 100000 do page.wakeup(ctx); n = n + 1 end
    ctx.children = {}; page.build(ctx)
    return page, st, ctx
  end
  files[DAY] = dayFile(function(o) dayFlight(o, 36000, 100, 44); dayFlight(o, 43200, 50, 40, "7,") end)
  local page, st, ctx = openView(DAY)
  local c = choice(ctx, "graph_flight")
  check(c ~= nil and #c.options == 2 and c.value == 2, "day file page: the flight chooser on the newest flight", c and c.value)
  check(has(ctx, "00:49 min"), "day file page: the newest flight's time")
  check(has(ctx, "rows_left_out"), "day file page: the rows left out are said")
  local asked = 0
  ctx.requestRebuild = function() asked = asked + 1 end
  page.wakeup(ctx)
  if c then c.set(1) end
  ctx.children = {}; page.build(ctx)
  check(asked > 0 and has(ctx, "01:39 min") and has(ctx, "44.00V") and not has(ctx, "rows_left_out"),
    "day file page: choosing flight 1 shows its figures", asked)
  button(ctx, "graph_open").press()
  ctx.children = {}; page.build(ctx)
  c = choice(ctx, "graph_flight")
  check(c ~= nil and c.value == 1, "day file page: the plot starts on the flight the summary showed", c and c.value)
  if c then c.set(2) end
  local G = find(page.wakeup, "Graph")
  G.applyColumns({ 4, 5 }); st.pickCurves = false
  local n = 0
  while G.isBusy() and n < 100000 do page.wakeup(ctx); n = n + 1 end
  ctx.children = {}; page.build(ctx)
  check(has(ctx, "rows_left_out"), "day file page: the plot says the rows left out")
  page.onBack(ctx)
  ctx.children = {}; page.build(ctx)
  c = choice(ctx, "graph_flight")
  check(st.view == nil and c ~= nil and c.value == 2 and has(ctx, "00:49 min"),
    "day file page: back on the summary, the flight the plot showed last", c and c.value)
  page.onClose()
  page, st, ctx = openView(LOG)
  check(choice(ctx, "graph_flight") == nil and not has(ctx, "rows_left_out") and has(ctx, "04:59 min"),
    "one flight page: no chooser and no notice (control)")
  page.onClose()
  -- The choice of another flight, stopped at every instruction: the chooser and the figures drawn
  -- afterwards are of one flight.
  local bad, stops, firstBad = 0, 0, nil
  page, st, ctx = openView(DAY)
  for stopAt = 1, 400 do
    find(page.wakeup, "Graph").selectSession(2)
    ctx.children = {}; page.build(ctx)
    local c2 = choice(ctx, "graph_flight")
    if c2 == nil then bad, firstBad = 1, "no chooser"; break end
    local n = 0
    local stopped = not pcall(function()
      debug.sethook(function() n = n + 1; if n == stopAt then debug.sethook(); error("stop", 0) end end, "", 1)
      c2.set(1)
      debug.sethook()
    end)
    debug.sethook()
    ctx.children = {}; page.build(ctx)
    c2 = choice(ctx, "graph_flight")
    if not has(ctx, c2.value == 1 and "01:39 min" or "00:49 min") then
      bad = bad + 1
      firstBad = firstBad or stopAt
    end
    if not stopped then
      check(c2.value == 1, "day file page: an undisturbed choice is taken (control)", c2.value)
      break
    end
    stops = stops + 1
  end
  check(stops > 10 and bad == 0, "day file page: a choice stopped at each of its " .. stops .. " instructions", firstBad)
  page.onClose()
  -- A flight without a counted row (its first one lost to a stopped call) keeps the chooser.
  page, st, ctx = openView(DAY)
  local figures = find(page.wakeup, "Graph").getSessions()[2].stats
  if figures then figures.totalSamples = 0 end
  ctx.children = {}; page.build(ctx)
  check(has(ctx, "parse_failed") and choice(ctx, "graph_flight") ~= nil, "a flight without figures: the others can still be chosen")
  page.onClose()
  modules["ui/controls.lua"] = realControls
  _G.rfsuite.clearModule("ui/controls.lua")
end

-- #469: a file named by its date alone is dated from its first row, also behind a header as long
-- as a telemetry row can be. Control: a short header, and a file that is no telemetry log.
do
  local info = find(loadPage().wakeup, "extractFileInfo")
  for _, len in ipairs({ 40, 511, 512, 740, 1024 }) do
    for _, eol in ipairs({ "\n", "\r\n" }) do
      local head = "Date,Time,Vbat(V),"
      head = head .. string.rep("x", len - #head)
      files[DAY] = head .. eol .. "2026-10-01,12:34:56.700,24,1" .. eol
      local r = info("Heli-2026-10-01.csv", DAY, "")
      check(r ~= nil and r.date == "2026-10-01" and r.time == "12:34:56" and string.find(r.sortKey, "^2026%-10%-01_123456_") ~= nil,
        "day file in the list, header of " .. len .. " bytes, " .. (eol == "\n" and "LF" or "CRLF"), r and r.time)
    end
  end
  files[DAY] = "Date,Time,Vbat(V)" .. string.char(10)
  local r = info("Heli-2026-10-01.csv", DAY, "")
  check(r ~= nil and r.date == "2026-10-01" and r.time == "", "day file without a row: listed by its date", r and r.time)
  files[DAY] = "Name,Value" .. string.char(10) .. "a,1" .. string.char(10)
  check(info("Heli-2026-10-01.csv", DAY, "") == nil, "a file that is no telemetry log is not listed (control)")
  files[DAY] = nil
end

-- #968: a cursor step moves the cursor and the readout row where they stand. The press asks for
-- no build; the cursor's position and the readout labels' texts are read by the firmware on every
-- refresh, so they follow the engine without one. Control: a zoom still asks for a build.
do
  local page, st, ctx = listPage(false)
  local asked = 0
  ctx.requestRebuild = function() asked = asked + 1 end
  local function rebuildView() ctx.children = {}; page.build(ctx) end
  local function untilRebuild()
    local k, n = 0, asked
    while asked == n and k < 20000 do page.wakeup(ctx); k = k + 1 end
  end
  local function value(v) if type(v) == "function" then return v() end return v end
  local function cursor()
    for _, c in ipairs(ctx.children) do
      if c.type == "rectangle" and c.w == 1 and type(c.pos) == "function" then return c end
    end
    return nil
  end
  local function labelTexts()
    local out = {}
    for _, c in ipairs(ctx.children) do
      if c.type == "label" then out[tostring(value(c.text))] = true end
    end
    return out
  end
  -- The readout row's labels, left to right: the time first, then one slot per curve. They are
  -- the labels whose text is read on every refresh; the slots are told apart by where they stand,
  -- so a reading drawn in another curve's slot (or colour) is caught, not only a missing one.
  local function readoutSlots()
    local row = {}
    for _, c in ipairs(ctx.children) do
      if c.type == "label" and type(c.text) == "function" then row[#row + 1] = c end
    end
    table.sort(row, function(a, b) return a.x < b.x end)
    local slots = {}
    for i = 2, #row do slots[#slots + 1] = row[i] end
    return slots, row[1]
  end
  -- Every slot the row has is checked, not only those of the selected curves: a slot past the
  -- last selected curve stays empty, so a reading repeated into it is caught as well.
  local function checkSlots(G, label, readout)
    local slots, timeLabel = readoutSlots()
    check(timeLabel ~= nil and value(timeLabel.text) == G.getCursorTimeText(),
      label .. ": the time stands left of the readings", timeLabel and value(timeLabel.text))
    check(#slots == G.MAX_CURVES, label .. ": a readout slot per possible curve", #slots)
    for k = 1, math.max(#slots, #readout) do
      local r = readout[k]
      local want = ""
      if r ~= nil then
        want = r.value ~= nil and string.format("%s %g%s", r.name, r.value, r.unit or "") or (r.name .. " -")
      end
      local s = slots[k]
      local got = s and value(s.text)
      if r ~= nil then
        check(got == want, label .. ": slot " .. k .. " shows curve " .. k .. "'s reading", tostring(got) .. " vs " .. want)
      else
        check(got == want, label .. ": slot " .. k .. " is empty, no curve " .. k .. " selected", tostring(got))
      end
      check(s ~= nil and s.color == G.getCurveColor(k), label .. ": slot " .. k .. " is drawn in curve " .. k .. "'s colour")
    end
  end
  -- One refresh as the firmware makes it: `visible` first; only a shown object has its `pos`
  -- read, as two non-negative integers, and a shown label its `text`, as a string. Anything else
  -- is an error on the radio that takes the scene down.
  local function refresh(children)
    for i, ch in ipairs(children) do
      local shown = true
      if type(ch.visible) == "function" then
        local okv, v = pcall(ch.visible)
        if not okv then return false, "child " .. i .. " visible() raised: " .. tostring(v) end
        if type(v) ~= "boolean" and math.tointeger(v) == nil then
          return false, "child " .. i .. " visible() gave " .. tostring(v)
        end
        -- The firmware takes a boolean as it is and anything else as an integer, non-zero shown.
        if type(v) == "boolean" then shown = v else shown = math.tointeger(v) ~= 0 end
      end
      if shown and type(ch.pos) == "function" then
        local okp, px, py = pcall(ch.pos)
        if not okp then return false, "child " .. i .. " pos() raised: " .. tostring(px) end
        local ix, iy = math.tointeger(px), math.tointeger(py)
        if ix == nil or iy == nil or ix < 0 or iy < 0 then
          return false, "child " .. i .. " pos() gave " .. tostring(px) .. ", " .. tostring(py)
        end
      end
      if shown and type(ch.text) == "function" then
        local okt, t = pcall(ch.text)
        if not okt then return false, "child " .. i .. " text() raised: " .. tostring(t) end
        if type(t) ~= "string" then return false, "child " .. i .. " text() gave " .. tostring(t) end
      end
    end
    return true
  end
  rebuildView()
  button(ctx, "graph_open").press()
  local G = find(page.wakeup, "Graph")
  rebuildView(); untilRebuild(); rebuildView()
  check(G.applyColumns({ 3, 4 }), "cursor step: curves applied")
  st.pickCurves = false
  rebuildView(); untilRebuild(); rebuildView()
  check(not G.isBusy() and #G.getPoints(1) > 0, "cursor step: plot drawn")
  -- The build fills the row itself, before any step does.
  checkSlots(G, "cursor step: after the build", G.getReadout())
  local c = cursor()
  check(c ~= nil, "cursor step: the cursor's position is a function of the scene")
  for i, dir in ipairs({ 1, 1, 1, -1 }) do
    local x0 = G.getCursorX()
    asked = 0
    button(ctx, dir > 0 and ">" or "<").press()
    local label = "cursor step " .. i .. " (" .. (dir > 0 and ">" or "<") .. ")"
    check(G.getCursorX() ~= x0, label .. ": the engine's cursor moved", x0)
    check(asked == 0, label .. ": no build asked for", asked)
    local okr, why = refresh(ctx.children)
    check(okr, label .. ": the scene refreshes as the firmware reads it", why)
    local x, y
    if c then x, y = c.pos() end
    check(x == G.getCursorX(), label .. ": the cursor stands at the engine's cursor", tostring(x) .. " vs " .. G.getCursorX())
    check(c ~= nil and y == c.y, label .. ": the cursor keeps its height", tostring(y))
    check(c ~= nil and c.visible() == true, label .. ": the cursor is shown")
    local texts = labelTexts()
    check(texts[G.getCursorTimeText()] == true, label .. ": the time follows the cursor", G.getCursorTimeText())
    local readout = G.getReadout()
    check(#readout == 2, label .. ": a reading per curve", #readout)
    for k = 1, #readout do
      local r = readout[k]
      local want = r.value ~= nil and string.format("%s %g%s", r.name, r.value, r.unit or "") or (r.name .. " -")
      check(texts[want] == true, label .. ": the reading of curve " .. k .. " follows the cursor", want)
    end
    checkSlots(G, label, readout)
  end
  -- A plot built while it has no readings yet (its cursor not set: a curve change cut short by the
  -- instruction limit leaves it so) gets them from the first step, without a build.
  do
    local realReadout = G.getReadout
    G.getReadout = function() return {} end
    rebuildView()
    G.getReadout = realReadout
    asked = 0
    button(ctx, ">").press()
    check(asked == 0, "cursor step after a plot without readings: no build asked for", asked)
    local texts = labelTexts()
    local readout = G.getReadout()
    check(#readout == 2, "cursor step after a plot without readings: a reading per curve", #readout)
    for k = 1, #readout do
      local r = readout[k]
      local want = r.value ~= nil and string.format("%s %g%s", r.name, r.value, r.unit or "") or (r.name .. " -")
      check(texts[want] == true, "cursor step after a plot without readings: curve " .. k .. " is shown", want)
    end
    checkSlots(G, "cursor step after a plot without readings", readout)
    rebuildView()
  end
  -- Four curves fill every slot, each with its own reading in its own colour; a curve with no
  -- reading at the cursor shows its name and a dash in its slot, beside curves that have one.
  do
    check(G.applyColumns({ 3, 4, 5, 6 }), "four curves: applied")
    rebuildView(); untilRebuild(); rebuildView()
    check(not G.isBusy() and not G.isCurveEmpty(4), "four curves: plot drawn")
    checkSlots(G, "four curves: after the build", G.getReadout())
    asked = 0
    button(ctx, ">").press()
    check(asked == 0, "four curves: a step asks for no build", asked)
    local readout = G.getReadout()
    check(#readout == 4, "four curves: a reading per curve", #readout)
    for k = 1, #readout do
      check(readout[k].value ~= nil, "four curves: curve " .. k .. " has a reading at the cursor")
    end
    checkSlots(G, "four curves", readout)
    local realReadout = G.getReadout
    G.getReadout = function()
      local out = realReadout()
      if out[2] then out[2] = { name = out[2].name, unit = out[2].unit, value = nil } end
      return out
    end
    asked = 0
    button(ctx, "<").press()
    local partial = G.getReadout()
    G.getReadout = realReadout
    check(asked == 0, "a curve without a reading: a step asks for no build", asked)
    check(partial[1] and partial[1].value ~= nil and partial[2] and partial[2].value == nil,
      "a curve without a reading: curve 2 has none at the cursor, curve 1 has one")
    checkSlots(G, "a curve without a reading", partial)
    -- Back to the two curves the checks below were written for.
    check(G.applyColumns({ 3, 4 }), "four curves: the two curves restored")
    rebuildView(); untilRebuild(); rebuildView()
    check(not G.isBusy() and #G.getCurves() == 2, "four curves: two curves plotted again", #G.getCurves())
  end
  asked = 0
  button(ctx, "+").press()
  check(asked > 0, "cursor step control: a zoom asks for a build", asked)
  -- Back from a plot opened from the list closes the engine; the scene still standing until the
  -- next build is refreshed once more and reaches nothing that is gone.
  local fns = {}
  for _, ch in ipairs(ctx.children) do
    for _, k in ipairs({ "pos", "visible", "text" }) do
      if type(ch[k]) == "function" then fns[#fns + 1] = ch[k] end
    end
  end
  local standing = ctx.children
  page.onBack(ctx)
  check(find(page.wakeup, "Graph") == nil, "cursor step: Back closed the engine")
  local ok, err = pcall(function() for _, f in ipairs(fns) do f() end end)
  check(ok, "cursor step: a refresh after Back raises nothing", err)
  local okb, whyb = refresh(standing)
  check(okb, "cursor step: the scene standing after Back refreshes as the firmware reads it", whyb)
  page.onClose()
  local okc, whyc = refresh(standing)
  check(okc, "cursor step: the scene standing after the page closed refreshes as the firmware reads it", whyc)
end

-- #1069: a zoom, Full or page step the engine refuses asks for no build. Driven through the
-- plot's own buttons; the control of every refused press is the same button on a window it can
-- change.
for _, isHosted in ipairs({ true, false }) do
  local page, st, ctx = listPage(isHosted)
  local asked = 0
  ctx.requestRebuild = function() asked = asked + 1 end
  local function rebuildView() ctx.children = {}; page.build(ctx) end
  local G
  local lost = 0
  local function settle()
    local k = 0
    asked = 0
    while G.isBusy() and k < 100000 do page.wakeup(ctx); k = k + 1 end
    if k > 0 and asked == 0 then lost = lost + 1 end
    rebuildView()
  end
  rebuildView()
  button(ctx, "graph_open").press()
  G = find(page.wakeup, "Graph")
  settle()
  -- What the engine answers, beside what the page does with it.
  local answer
  for _, name in ipairs({ "zoom", "zoomFull", "pan" }) do
    local real = G[name]
    G[name] = function(...) answer = real(...); return answer end
  end
  local tag = "refused step " .. (isHosted and "hosted" or "tool")
  check(G.applyColumns({ 3, 4 }), tag .. ": curves applied")
  st.pickCurves = false
  settle()
  local function press(text, want, label)
    local a0, a1 = G.getWindow()
    asked = 0
    button(ctx, text).press()
    local b0, b1 = G.getWindow()
    local moved = a0 ~= b0 or a1 ~= b1
    check(moved == want, tag .. ": " .. label .. " " .. text .. (want and " moves the window" or " keeps the window"))
    check(answer == want, tag .. ": " .. label .. " " .. text .. " answers " .. tostring(want), answer)
    if want then
      check(asked > 0, tag .. ": " .. label .. " " .. text .. " asks for a build", asked)
    else
      check(asked == 0, tag .. ": " .. label .. " " .. text .. " asks for no build", asked)
    end
  end
  for _, text in ipairs({ "-", "graph_full", "<<", ">>" }) do press(text, false, "whole flight,") end
  check(not G.isBusy(), tag .. ": the whole flight is not read again")
  press("+", true, "whole flight,")
  check(G.isBusy(), tag .. ": the zoomed window is being worked on")
  rebuildView()                             -- the build the press asked for, as the host makes it
  for _, text in ipairs({ "-", "+", "graph_full", "<<", ">>" }) do press(text, false, "busy,") end
  settle()
  press("<<", true, "zoomed,"); settle()
  local w0, _, s0, s1 = G.getWindow()
  for _ = 1, 8 do if G.pan(-1) then settle() end end
  w0 = G.getWindow()
  check(w0 == s0, tag .. ": paged to the flight's start", w0 - s0)
  press("<<", false, "at the start,")
  press(">>", true, "at the start,"); settle()
  for _ = 1, 8 do if G.pan(1) then settle() end end
  local _, w1 = G.getWindow()
  check(w1 == s1, tag .. ": paged to the flight's end", s1 - w1)
  press(">>", false, "at the end,")
  G.setCursorFraction(0.5)
  for _ = 1, 12 do if G.zoom(1) then settle() end end
  local c0, c1 = G.getWindow()
  check(c1 - c0 == 200, tag .. ": the closest zoom is two seconds", c1 - c0)
  press("+", false, "closest zoom,")
  G.moveCursor(20)
  press("+", true, "closest zoom, cursor moved,"); settle()
  press("-", true, "closest zoom,"); settle()
  press("graph_full", true, "zoomed,"); settle()
  -- A plot whose read was stopped is not complete: the same step reads it again. Its points and
  -- the windows held are dropped here, so what is drawn afterwards was read by that step.
  local S = find(G.tick, "S")
  for _, text in ipairs({ "-", "graph_full", "<<", ">>" }) do
    S.plotted, S.points, S.cache, S.rbSrc = false, {}, {}, nil
    asked = 0
    button(ctx, text).press()
    check(answer == true and G.isBusy() and asked > 0, tag .. ": " .. text .. " reads an unfinished plot again", asked)
    settle()
    check(S.plotted and not G.isCurveEmpty(1) and #G.getPoints(1) > 10, tag .. ": and draws it after " .. text, #G.getPoints(1))
  end
  -- A step taken by the engine whose builds were all lost to stopped calls: the screen shows the
  -- window before, and the next press asks for the build although the engine refuses it.
  press("+", true, "whole flight,"); settle()
  G.zoomFull()
  local k = 0
  while G.isBusy() and k < 100000 do G.tick(); k = k + 1 end
  asked = 0
  button(ctx, "graph_full").press()
  check(answer == false and asked > 0, tag .. ": a press draws a window whose builds were lost", asked)
  rebuildView()
  press("graph_full", false, "drawn again,")
  -- The same on an unchanged window: an unfinished plot stands on the screen, the engine finishes
  -- it, and no build of that arrives.
  S.plotted = false
  G.zoomFull()
  k = 0
  while G.isBusy() and k < 100000 do G.tick(); k = k + 1 end
  asked = 0
  button(ctx, "graph_full").press()
  check(S.plotted and answer == false and asked > 0, tag .. ": a press draws a repaired plot whose builds were lost", asked)
  rebuildView()
  press("graph_full", false, "drawn again,")
  -- A step of less than a centisecond is a step; the rounding of a sum is none.
  local r0, r1 = S.winT0, S.winT1
  S.winT0, S.winT1 = s0 + 99.6, s0 + 299.6
  S.winSpan = 200
  local before = S.winT0
  check(G.zoom(1) == true and S.winT0 ~= before, tag .. ": a step of a fraction of a centisecond is taken", S.winT0 - before)
  settle()
  G.zoomFull(); settle()
  check(S.winT0 == r0 and S.winT1 == r1, tag .. ": the whole flight again")
  -- A chart of another size, its change stopped at every instruction: the next call makes it.
  local bad, stops, firstBad = 0, 0, nil
  for stopAt = 1, 400 do
    G.setGeometry(2, 26, 796, 200); settle()
    if not S.plotted then G.zoomFull(); settle() end
    local n = 0
    local stopped = not pcall(function()
      debug.sethook(function() n = n + 1; if n == stopAt then debug.sethook(); error("stop", 0) end end, "", 1)
      G.setGeometry(10, 10, 500, 150)
      debug.sethook()
    end)
    debug.sethook()
    if not stopped then break end
    stops = stops + 1
    G.setGeometry(10, 10, 500, 150)
    while G.isBusy() do G.tick() end
    if not S.plotted or S.nbuckets ~= 125 or #G.getPoints(1) > 250 or G.getPoints(1)[1][1] ~= 10 then
      bad = bad + 1
      firstBad = firstBad or stopAt
    end
  end
  check(stops > 20 and bad == 0, tag .. ": a change of size stopped at each of its " .. stops .. " instructions", firstBad)
  rebuildView(); settle()
  check(lost == 0, tag .. ": the wakeup that finishes a window asks for its build", lost)
  page.onClose()
end

print(string.format("Logs page: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
