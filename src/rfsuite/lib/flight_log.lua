-- Flight log data core.
--
-- Two files under the user directory, both meant to be readable and editable off the radio:
--
--   flights.csv    append-only, one line per flight. The header is written when the file is
--                  created and never again, so a line appended to an existing file carries no
--                  header of its own. A line is
--                    date,time,model,battery_id,flight_s[,<statistics columns>]
--                  and the statistics columns are optional: a five-column line is valid, and is
--                  what this suite writes for a flight that recorded no statistics at all.
--   batteries.cfg  the pilot's own battery registry, one pack per line,
--                    id=<unique>;name=<label>;cap=<mAh>;cells=<n>;models=<name,name|*>;
--                    profile=<1-6>;cycles=<n>;last=<YYYY-MM-DD>
--                  `#` starts a comment line, `models` empty or `*` means every model, and a
--                  duplicate id is resolved in favour of the first line carrying it.
--                  A `# retired-id=<id>` comment reserves a removed or renamed pack's id.
--
-- Every write to the registry is line surgery, never a regeneration: only the edited line
-- changes and comments, unknown fields and the file's own line endings survive byte for byte.
-- The replace is atomic (write `.new`, verify its size, park the original as `.bak`, rename),
-- because this is a file the pilot maintains by hand and a truncating in-place rewrite that is
-- interrupted loses all of it. A replace cut short between its two renames leaves the registry
-- only as `batteries.cfg.bak`; every reader here reads it from there, and the next edit writes it
-- back under the name.
--
-- io.write answers the file handle on success and nil plus a message on a short write, so a
-- failing write is not silent. Every write here is verified through fstat all the same, by the
-- number of bytes the file grew: that is the stricter check and it is independent of what the
-- call reported, since the size is what the card actually holds afterwards.

local M = {}

local USER_ROOT = _G.rfsuite.paths.user
local DATA_DIR = USER_ROOT .. "/flightlog"

-- The registry is read whole, so it needs a ceiling: a file above this is refused rather than
-- read short, because a truncated read written back would be the file the pilot loses.
local READ_CAP = 65536
local READ_CHUNK = 4096
-- The most of a row the log reader holds while it waits for the row's line end. A flight's line
-- is a few hundred bytes; this guards against a damaged file, it is not a limit of the format.
local MAX_LINE_LEN = 1024

M.READ_CAP = READ_CAP

-- The columns that may follow flight_s, as one ordered list so the writer, the header and the
-- parser cannot drift apart. They are filled from the flight record the event runtimes keep; a
-- column that record took no value for is written empty.
M.STAT_KEYS = {
  "mah",
  "vcel_min", "vcel_max",
  "hs1_min", "hs1_max", "hs2_min", "hs2_max", "hs3_min", "hs3_max",
  "curr_min", "curr_max", "tesc_min", "tesc_max",
  "vbec_min", "vbec_max", "sags", "sag_min"
}

local STAT_FORMAT = {
  mah = "%d",
  vcel_min = "%.2f", vcel_max = "%.2f",
  hs1_min = "%.0f", hs1_max = "%.0f",
  hs2_min = "%.0f", hs2_max = "%.0f",
  hs3_min = "%.0f", hs3_max = "%.0f",
  curr_min = "%.1f", curr_max = "%.1f",
  tesc_min = "%.0f", tesc_max = "%.0f",
  vbec_min = "%.2f", vbec_max = "%.2f",
  sags = "%d", sag_min = "%.2f"
}

local CSV_HEADER = "date,time,model,battery_id,flight_s," .. table.concat(M.STAT_KEYS, ",") .. "\n"

M.CSV_HEADER = CSV_HEADER

local function trim(s)
  return string.match(tostring(s or ""), "^%s*(.-)%s*$")
end

local RETIRED_PREFIX = "# retired-id="

local function retiredId(line)
  if string.sub(line, 1, #RETIRED_PREFIX) ~= RETIRED_PREFIX then return nil end
  local id = string.sub(line, #RETIRED_PREFIX + 1)
  if id ~= "" and id == trim(id) then return id end
end

-- Match the whole id and line: retiring 1 must not hide pack 10 or text in a name.
local function isRetired(data, id)
  if not data then return false end
  local needle = RETIRED_PREFIX .. id
  local pos = 1
  while true do
    local first, last = string.find(data, needle, pos, true)
    if not first then return false end
    local before = string.sub(data, first - 1, first - 1)
    local after = string.sub(data, last + 1, last + 1)
    if (first == 1 or before == "\n" or before == "\r")
      and (after == "" or after == "\r" or after == "\n") then return true end
    pos = last + 1
  end
end

local function isLoggedId(alsoUsed, id)
  if not alsoUsed then return false end
  if alsoUsed[id] then return true end
  local n = tonumber(id)
  return n ~= nil and tostring(n) == id and not not alsoUsed[n]
end

-- mkdir is a bare global of the firmware's filesystem library, like dir, fstat, del and
-- rename; there is no os table in this interpreter. It creates one level at a time and
-- returns an FRESULT where 8 means the directory is already there, so nothing here has to
-- tell success from "exists". Same shape as lib/log_sink.lua.
local function makeDir(path)
  if type(mkdir) ~= "function" then return end
  if type(path) ~= "string" or path == "" then return end
  pcall(mkdir, path)
end

local function ensureDir()
  makeDir(USER_ROOT)
  makeDir(DATA_DIR)
end

M.ensureDir = ensureDir

function M.dataPath()
  return DATA_DIR
end

function M.csvPath()
  return DATA_DIR .. "/flights.csv"
end

function M.registryPath()
  return DATA_DIR .. "/batteries.cfg"
end

local function fileSize(path)
  if type(fstat) ~= "function" then return nil end
  local ok, st = pcall(fstat, path)
  if not ok or type(st) ~= "table" then return nil end
  return tonumber(st.size)
end

-- Reads a whole file in chunks, up to `cap`. io.read hands back at most what is asked for and
-- answers nil OR "" once the file is exhausted, so both have to end the loop.
local function readAll(path, cap)
  local f = io.open(path, "r")
  if not f then return nil end
  local parts = {}
  local total = 0
  while total < cap do
    local chunk = io.read(f, READ_CHUNK)
    if chunk == nil or chunk == "" then break end
    parts[#parts + 1] = chunk
    total = total + #chunk
  end
  io.close(f)
  if #parts == 0 then return nil end
  return table.concat(parts)
end

-- lib/atomic_file.lua, loaded on first use: the registry is replaced through it, and read through
-- it as well, since it knows where a replace cut short left the registry.
local AtomicFile = nil

local function atomicFile()
  if AtomicFile == nil then
    local req = _G.rfsuite and _G.rfsuite.require
    if type(req) == "function" then
      AtomicFile = req("lib/atomic_file.lua") or false
    else
      local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/atomic_file.lua", (_G.rfsuite and _G.rfsuite.loadMode) or "bt")
      local ok, mod = pcall(chunk)
      AtomicFile = (ok and type(mod) == "table") and mod or false
    end
  end
  return AtomicFile
end

-- The file the registry is read from. A replace cut short between its two renames leaves no
-- batteries.cfg, only batteries.cfg.bak, which holds the registry as it stood before that edit:
-- that is read instead, rather than an empty registry that the next new pack would start a file
-- of one line from and the edit after it would then park over the `.bak`.
local function readPathFor(path)
  local AF = atomicFile()
  if AF and type(AF.readablePath) == "function" then return AF.readablePath(path) end
  return path
end

function M.formatDate(dt)
  if type(dt) ~= "table" then return "" end
  return string.format("%04d-%02d-%02d", dt.year or 0, dt.mon or 0, dt.day or 0)
end

function M.formatTime(dt)
  if type(dt) ~= "table" then return "" end
  return string.format("%02d:%02d:%02d", dt.hour or 0, dt.min or 0, dt.sec or 0)
end

-- ---------------------------------------------------------------------------
-- Registry
-- ---------------------------------------------------------------------------

-- One registry line as a pack: { id, name, cap, cells, models (lower case), profile, cycles, last },
-- or nil for a comment and for a line with no `key=value` in it.
local function parseRegistryLine(line)
  if string.match(line, "^%s*#") ~= nil or string.find(line, "=", 1, true) == nil then return nil end
  local entry = {}
  -- The loop variables of a generic for are constants, so the key and the value are
  -- normalised into locals of their own rather than reassigned.
  for rawKey, rawValue in string.gmatch(line, "([%w_]+)%s*=%s*([^;]*)") do
    local key = string.lower(rawKey)
    local value = trim(rawValue)
    if key == "id" then
      entry.id = value
    elseif key == "name" then
      entry.name = value
    elseif key == "cap" then
      entry.cap = tonumber(value)
    elseif key == "cells" then
      entry.cells = tonumber(value)
    elseif key == "models" then
      local models = {}
      for name in string.gmatch(value, "[^,]+") do
        local normalized = string.lower(trim(name))
        if normalized ~= "" then models[#models + 1] = normalized end
      end
      entry.models = models
    elseif key == "profile" then
      entry.profile = tonumber(value)
    elseif key == "cycles" then
      entry.cycles = tonumber(value) or 0
    elseif key == "last" then
      entry.last = value
    end
  end
  return entry
end

--- A read of the registry that can be taken one line at a time (registryNext).
--
-- The file is read here, whole and once, under the same cap as every other registry read. The
-- reader keeps that text, a position and the ids already seen, and no file handle, so a reader
-- dropped part-way leaves nothing open.
function M.newRegistryReader(includeRetired)
  local data = readAll(readPathFor(M.registryPath()), READ_CAP) or ""
  return { data = data, pos = 1, seen = {}, ended = string.find(data, "[^\r\n]") == nil,
    hasRetired = string.find(data, RETIRED_PREFIX, 1, true) ~= nil,
    retiredIds = includeRetired and {} or nil }
end

--- The next line of a registry read: the pack it adds, `false` for a line that adds none (a
--- comment, a line without an id, an id an earlier line already had), or nil once the whole
--- registry has been read. The text is let go with the last line.
--
-- Duplicate ids: the first line wins, because the format declares the id unique and keeping
-- both would show two packs of which only one is ever stamped.
function M.registryNext(reader)
  if reader.ended then return nil end
  local data = reader.data
  local first, last = string.find(data, "[^\r\n]+", reader.pos)
  if first == nil then
    reader.ended, reader.data = true, nil
    return nil
  end
  reader.pos = last + 1
  if string.find(data, "[^\r\n]", reader.pos) == nil then
    reader.ended, reader.data = true, nil
  end
  local line = string.sub(data, first, last)
  if reader.retiredIds then
    local id = retiredId(line)
    if id then reader.retiredIds[id] = true; return false end
  end
  local entry = parseRegistryLine(line)
  if entry == nil or entry.id == nil or entry.id == "" or reader.seen[entry.id] then return false end
  if reader.hasRetired and isRetired(data, entry.id) then return false end
  reader.seen[entry.id] = true
  return entry
end

-- Returns the registry as an array of packs (parseRegistryLine), in file order. A missing file
-- is an empty registry, not an error; one a replace cut short left only as `.bak` is read from
-- there (readPathFor).
function M.loadRegistry()
  local list = {}
  local reader = M.newRegistryReader(true)
  while true do
    local entry = M.registryNext(reader)
    if entry == nil then break end
    if entry then list[#list + 1] = entry end
  end
  if next(reader.retiredIds) then list.retiredIds = reader.retiredIds end
  return list
end

--- A craft's name in the form isForModel compares it in: trimmed and lower case.
function M.modelKey(modelName)
  return string.lower(trim(modelName))
end

--- Whether a pack is offered for the craft whose modelKey is `want`: its model list holds that
--- name, holds "*", or is empty -- an empty list means every model.
function M.isForModel(entry, want)
  local models = entry.models
  if models == nil or #models == 0 then return true end
  for j = 1, #models do
    if models[j] == "*" or (want ~= "" and models[j] == want) then return true end
  end
  return false
end

-- The packs offered for one craft (isForModel); the name is matched case-insensitively.
function M.forModel(registry, modelName)
  local want = M.modelKey(modelName)
  local out = {}
  for i = 1, #(registry or {}) do
    local entry = registry[i]
    if M.isForModel(entry, want) then out[#out + 1] = entry end
  end
  return out
end

function M.findById(registry, id)
  local want = trim(id)
  if want == "" then return nil end
  for i = 1, #(registry or {}) do
    if trim(registry[i].id) == want then return registry[i] end
  end
  return nil
end

-- The smallest free positive integer, which is the style a hand-maintained registry is
-- numbered in. Retired and optional logged ids stay reserved after their pack is deleted.
function M.freeId(registry, alsoUsed)
  local used = {}
  for i = 1, #(registry or {}) do
    used[trim(registry[i].id)] = true
  end
  for id in pairs((registry and registry.retiredIds) or {}) do used[id] = true end
  for id, count in pairs(alsoUsed or {}) do
    if count then used[trim(id)] = true end
  end
  local n = 1
  while used[tostring(n)] do n = n + 1 end
  return tostring(n)
end

-- The pack chosen for one model, out of that model's own preference store.
--
-- The store is Lua data and keeps a string as a string, but a store still in the older INI form
-- is read once by a reader that turns anything that looks like a number into one, so a pack whose
-- id is "1" can come back as the NUMBER 1 and a plain string test on it is false. The conversion
-- is undone here rather than at each caller: an all-digit id with a leading zero does not survive
-- that round trip, which is why the ids this file hands out are plain integers.
function M.storedBatteryId(modelPreferences)
  local section = type(modelPreferences) == "table" and modelPreferences.flightlog or nil
  local value = type(section) == "table" and section.battery or nil
  if type(value) == "number" then value = string.format("%s", value) end
  if type(value) ~= "string" then return nil end
  value = trim(value)
  if value == "" then return nil end
  return value
end

-- ---------------------------------------------------------------------------
-- Flight lines
-- ---------------------------------------------------------------------------

-- An integer column is rounded down here rather than at whichever source filled it: the format
-- table is what declares the column integral, so this is the one place that knows. "%d" raises
-- for a number with no integer representation, and the capacity a pilot's own sensor
-- configuration publishes with decimals is exactly that -- two of the shipped dashboard themes
-- already floor the same source. A value too large to be an integer leaves the column empty
-- rather than costing the line it stands in.
local function statField(stats, key)
  local value = stats and stats[key]
  if type(value) ~= "number" then return "" end
  local format = STAT_FORMAT[key] or "%s"
  if format == "%d" then
    value = math.tointeger(math.floor(value))
    if value == nil then return "" end
  end
  return string.format(format, value)
end

-- Whether the file's last byte is anything but "\n". `size` is the file's size, already measured.
-- io.seek takes an absolute offset. A file that cannot be read back answers false, which appends
-- as before: a "\n" written on a guess would leave an empty line in a log that ends correctly.
local function endsMidLine(path, size)
  local f = io.open(path, "r")
  if not f then return false end
  local ok, last = pcall(function()
    io.seek(f, size - 1)
    return io.read(f, 1)
  end)
  io.close(f)
  return ok and type(last) == "string" and last ~= "" and last ~= "\n"
end

-- Appends one flight. `dt` is the getDateTime() table taken when the craft armed, so the line
-- carries the flight's start rather than its end. `stats` may be nil, and then the line is the
-- five-column form.
--
-- The whole line is built before the file is opened, and nothing between the open and the close
-- may raise: a raise there leaves the handle unclosed and, on a new file, a header with no line
-- under it, and the caller has closed the flight record by then so nothing tries again.
--
-- Returns true only when the file grew by exactly the bytes written, which is the check that
-- holds whatever io.write answered, since the size is what the card actually took. A size that
-- could not be established is a refusal and not a pass: the second return names the step that
-- refused, so a caller can say which of them it was.
function M.appendFlight(dt, modelName, batteryId, seconds, stats)
  -- A comma in free text would open a column that is not there.
  local model = string.gsub(tostring(modelName or ""), ",", " ")
  local battery = string.gsub(tostring(batteryId or ""), ",", " ")
  local line = string.format("%s,%s,%s,%s,%d",
    M.formatDate(dt), M.formatTime(dt), model, battery, math.floor(tonumber(seconds) or 0))
  if stats ~= nil then
    for i = 1, #M.STAT_KEYS do
      line = line .. "," .. statField(stats, M.STAT_KEYS[i])
    end
  end
  line = line .. "\n"

  ensureDir()
  local path = M.csvPath()

  -- fstat answers nil for a file that is not there and for a file it could not measure, and the
  -- two want opposite responses: the first is every pilot's first flight, the second must refuse,
  -- because a header appended into the middle of an existing log is a line the parser drops and
  -- a write that cannot be measured afterwards cannot be verified either. Opening for append
  -- creates the file, so a second look at a file that now certainly exists tells them apart.
  local before = fileSize(path)
  if before == nil then
    local created = io.open(path, "a")
    if not created then return false, "open" end
    io.close(created)
    before = fileSize(path)
    if before == nil then return false, "unmeasurable" end
  end

  -- A line the card took only part of -- the refusal below, or power lost in the middle of a
  -- write -- leaves the file ending without its "\n". Appended as it stands, the next line would
  -- run on from that fragment and the reader would see one line holding both, which parses as
  -- neither flight. The fragment is not repaired, only ended, so that it stays a line of its own.
  if before > 0 and endsMidLine(path, before) then
    line = "\n" .. line
  end

  local f = io.open(path, "a")
  if not f then return false, "open" end

  local expected = before
  if before == 0 then
    io.write(f, CSV_HEADER)
    expected = expected + #CSV_HEADER
  end
  io.write(f, line)
  io.close(f)

  local after = fileSize(path)
  if after == nil or after ~= expected + #line then return false, "unverified" end
  return true
end

-- One CSV line into its fields. The header line fails this on purpose: `flight_s` is matched as
-- digits, and the header carries the word there.
function M.parseRow(line)
  local date, time, model, battery, seconds, rest =
    string.match(line, "^([^,]*),([^,]*),([^,]*),([^,]*),(%d+),?(.*)$")
  if date == nil then return nil end
  return {
    date = date,
    time = time,
    model = model,
    battery = battery,
    seconds = tonumber(seconds) or 0,
    stats = (rest ~= nil and rest ~= "") and rest or nil
  }
end

-- The statistics columns of one row, in STAT_KEYS order, as { key = number }. An empty field is
-- a value that was not recorded and stays absent. nil when the row carries nothing usable.
function M.parseStats(rest)
  if type(rest) ~= "string" or rest == "" then return nil end
  local out = {}
  local index = 1
  local any = false
  for field in string.gmatch(rest .. ",", "([^,]*),") do
    local key = M.STAT_KEYS[index]
    if key == nil then break end
    local value = (field ~= "") and tonumber(field) or nil
    if value ~= nil then
      out[key] = value
      any = true
    end
    index = index + 1
  end
  if not any then return nil end
  return out
end

-- ---------------------------------------------------------------------------
-- Chunked reading, for a page that may not stall the tool
-- ---------------------------------------------------------------------------

-- The log is walked a bounded number of lines per call so that reading it never costs more than
-- one wakeup's worth of work, however long the file has grown. The reader owns the handle; the
-- caller keeps calling readerStep until it reports that it is done, and closes on any exit.
function M.newReader(path)
  local ok, handle = pcall(io.open, path or M.csvPath(), "r")
  if not ok or not handle then return nil end
  return { handle = handle, buffer = "", eof = false, done = false, bytes = 0 }
end

function M.readerClose(reader)
  if type(reader) ~= "table" then return end
  if reader.handle then
    pcall(io.close, reader.handle)
    reader.handle = nil
  end
  reader.done = true
  reader.buffer = ""
end

-- One line through the suite's logger, reached through the global it publishes so that this
-- file keeps no dependency of its own. Debug, because the line is written once per dropped row:
-- a level that always reaches the log ring would let one damaged file push everything else out
-- of it, and at debug nothing is formatted unless the level is switched on.
local function logDroppedRow(offset)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.flight_log", "debug",
      "flight log: no line end within %d bytes at offset %d, skipped to the next line",
      MAX_LINE_LEN, offset)
  end
end

-- Parses at most `maxLines` lines and hands each parsed row to `onRow`. Returns true once the
-- file is exhausted. A chunk read counts against the same budget as a line, so one call reads at
-- most `maxLines` chunks whatever the file holds; on a file of short rows that costs a line per
-- chunk, which keeps the number of passes close to what the line count alone would give.
--
-- A row still waiting for its line end is not collected without a limit: once more than
-- MAX_LINE_LEN bytes (and a carriage return) of it are held and the next read brings more of the
-- file, the row is dropped and everything up to the next line end is skipped, so its tail can
-- never be read as a row of its own. A line whose line end is already in the buffer is parsed
-- whatever its length, and so is the row held when a read finds the end of the file or fails, so
-- a last line without a line end is dropped only if a read before that one still brought more of
-- it.
function M.readerStep(reader, maxLines, onRow)
  if type(reader) ~= "table" or reader.done then return true end
  local buffer = reader.buffer
  local pos = 1
  local steps = 0

  while steps < maxLines do
    local line = nil
    local nl = string.find(buffer, "\n", pos, true)
    if nl ~= nil then
      line = string.sub(buffer, pos, nl - 1)
      pos = nl + 1
    elseif not reader.eof then
      steps = steps + 1
      local pending = #buffer - pos + 1
      local ok, data = pcall(io.read, reader.handle, READ_CHUNK)
      if not ok or data == nil or data == "" then
        reader.eof = true
      else
        if not reader.skipping and pending > MAX_LINE_LEN + 1 then
          logDroppedRow(reader.bytes - pending)
          reader.skipping = true
        end
        reader.bytes = reader.bytes + #data
        if reader.skipping then
          buffer, pos = "", 1
          local skipEnd = string.find(data, "\n", 1, true)
          if skipEnd ~= nil then
            buffer, pos = data, skipEnd + 1
            reader.skipping = false
          end
        else
          buffer = string.sub(buffer, pos) .. data
          pos = 1
        end
      end
    elseif pos <= #buffer then
      line = string.sub(buffer, pos)
      pos = #buffer + 1
    else
      break
    end

    if line ~= nil then
      if string.sub(line, -1) == "\r" then line = string.sub(line, 1, -2) end
      local row = M.parseRow(line)
      if row ~= nil and type(onRow) == "function" then onRow(row) end
      steps = steps + 1
    end
  end

  reader.buffer = string.sub(buffer, pos)
  if reader.eof and reader.buffer == "" then
    M.readerClose(reader)
    return true
  end
  return false
end

-- ---------------------------------------------------------------------------
-- Registry writes
-- ---------------------------------------------------------------------------

-- Writes `content` over `path` without ever leaving the original truncated: lib/atomic_file.lua
-- writes `.new`, verifies its size, parks the original as `.bak` and renames. Every failure exit
-- leaves the original where it was.
--
-- `allowCreate` lets a missing original through: the file is then created with its first line
-- rather than the write being refused. A registry read from the `.bak` (readPathFor) is
-- written back under the name the same way, whichever edit comes first: no file stands under the
-- name to be replaced, and the content was built on the pilot's whole registry.
local function atomicReplace(path, content, allowCreate)
  local AF = atomicFile()
  if not AF then return false end
  if not allowCreate and type(AF.readablePath) == "function" then
    allowCreate = AF.readablePath(path) ~= path
  end
  ensureDir()
  return AF.replace(path, content, allowCreate)
end

-- Reads the registry for a rewrite. The second return is the distinct refusal a caller has to
-- be able to explain: a file above the cap is read short, and a short read written back is the
-- rest of the pilot's registry deleted.
--
-- The size is not always there to be checked, and then the read itself answers: readAll stops at
-- the cap and nowhere else, so a result shorter than the cap ended at the end of the file and is
-- whole. Only a read that filled the cap with no size to hold it against is refused, which is
-- the narrowest refusal that closes the loss -- a registry of the size a pilot keeps stays
-- editable on a card whose fstat has stopped answering. Where the size is there, the read has to
-- match it, as in readRegistry: a file that stands but does not open, or a read that ended early
-- on a card error (this interpreter returns the same empty string for that as for the end of
-- the file), answers "unreadable" instead of a short registry that the edit would be written
-- over. Without a size, such a read is not told apart from a whole one.
local function guardedRead(path)
  path = readPathFor(path)
  local size = fileSize(path)
  if size ~= nil and size > READ_CAP then return nil, "toobig" end
  local data = readAll(path, READ_CAP)
  if size == nil and data ~= nil and #data >= READ_CAP then return nil, "toobig" end
  if size ~= nil and ((data == nil and size > 0) or (data ~= nil and #data ~= size)) then
    return nil, "unreadable"
  end
  return data, nil
end

-- Walks the file by byte offset and answers where the first non-comment line carrying `want` as
-- its id begins, where its content ends (without the terminator) and where the line ends (with
-- it). Offsets rather than strings, so that splicing around them keeps the file's own line
-- endings exactly as they were.
local function findLine(data, want)
  local pos = 1
  while pos <= #data do
    local nl = string.find(data, "\n", pos, true)
    local lineEnd = nl ~= nil and nl or #data
    local contentEnd = nl ~= nil and nl - 1 or #data
    if contentEnd >= pos and string.sub(data, contentEnd, contentEnd) == "\r" then
      contentEnd = contentEnd - 1
    end
    local line = string.sub(data, pos, contentEnd)
    if string.match(line, "^%s*#") == nil then
      -- The id key is anchored to the line start or to a ";", so a value that merely contains
      -- the text "id=" can never be read as the key.
      local id = string.match(line, "^%s*[iI][dD]%s*=%s*([^;]*)")
        or string.match(line, ";%s*[iI][dD]%s*=%s*([^;]*)")
      if id ~= nil and trim(id) == want then return pos, contentEnd, lineEnd end
    end
    if nl == nil then break end
    pos = nl + 1
  end
  return nil
end

-- Reads registry text with the rewrite size cap; a known size must match the bytes read.
-- A failed or incomplete read of a non-empty file answers "unreadable".
function M.readRegistry()
  local path = readPathFor(M.registryPath())
  local size = fileSize(path)
  if size ~= nil and size > READ_CAP then return nil, "toobig" end
  local data = readAll(path, READ_CAP)
  if size == nil and data ~= nil and #data >= READ_CAP then return nil, "toobig" end
  if size ~= nil and ((data == nil and size > 0) or (data ~= nil and #data ~= size)) then
    return nil, "unreadable"
  end
  return data, nil
end

-- The same line lookup markUsed makes, without parsing the registry into pack tables.
function M.hasBattery(data, id)
  if data == nil or data == "" then return false end
  local want = trim(id)
  return want ~= "" and not isRetired(data, want) and findLine(data, want) ~= nil
end

-- A ";" would end the field and a line break the line, so neither may reach a value.
local function cleanValue(value)
  if type(value) == "number" then return string.format("%d", math.floor(value)) end
  return string.gsub(tostring(value or ""), "[;\r\n]", "")
end

-- The known keys, in the order a new line serialises them.
local KNOWN_KEYS = { "id", "name", "cap", "cells", "models", "profile", "cycles", "last" }

-- Rewrites one line's content. `fields` maps a lower-case known key to a value to write, to
-- false to remove the key, or leaves it absent to keep the field's exact bytes -- spacing and
-- case included. The line is split on ";" and a value can never contain one, so unlike a
-- pattern search this cannot mistake text inside a value for a key. Unknown keys and the line's
-- own key order survive; a known key that is new is appended.
local function editLine(line, fields)
  local segments = {}
  local done = {}
  local pos = 1
  while true do
    local sep = string.find(line, ";", pos, true)
    local segment = string.sub(line, pos, sep ~= nil and sep - 1 or #line)
    local key = string.match(segment, "^%s*([%w_]+)%s*=")
    if key ~= nil then key = string.lower(key) end
    if key ~= nil and not done[key] and fields[key] ~= nil then
      done[key] = true
      if fields[key] ~= false then
        segments[#segments + 1] = key .. "=" .. cleanValue(fields[key])
      end
    else
      segments[#segments + 1] = segment
    end
    if sep == nil then break end
    pos = sep + 1
  end
  for i = 1, #KNOWN_KEYS do
    local key = KNOWN_KEYS[i]
    if fields[key] ~= nil and fields[key] ~= false and not done[key] then
      segments[#segments + 1] = key .. "=" .. cleanValue(fields[key])
    end
  end
  return table.concat(segments, ";")
end

local function serializeEntry(entry)
  local line = "id=" .. cleanValue(entry.id) .. ";name=" .. cleanValue(entry.name)
  if type(entry.cap) == "number" and entry.cap > 0 then
    line = line .. ";cap=" .. cleanValue(entry.cap)
  end
  if type(entry.cells) == "number" and entry.cells >= 1 then
    line = line .. ";cells=" .. cleanValue(entry.cells)
  end
  if entry.models ~= nil and entry.models ~= false and cleanValue(entry.models) ~= "" then
    line = line .. ";models=" .. cleanValue(entry.models)
  end
  if type(entry.profile) == "number" and entry.profile >= 1 then
    line = line .. ";profile=" .. cleanValue(entry.profile)
  end
  line = line .. ";cycles=" .. cleanValue(type(entry.cycles) == "number" and entry.cycles or 0)
  return line
end

-- Counts one use of a pack: cycles+1 and last=<date>, with every other byte of the file left
-- as it was. A missing cycles or last field is appended rather than the line being rebuilt.
--
-- Returns false rather than raising when there is nothing to stamp: the count is a convenience
-- and losing one must never cost the flight line that was just written.
-- Optional `data` is the complete text from readRegistry; nil reads it here instead. A missing
-- or empty registry answers "noregistry", and an id without a line answers "notfound".
function M.markUsed(batteryId, dt, data)
  local path = M.registryPath()
  -- The same guarded read the editing calls use: a rewrite may never be built on a read that
  -- could have been cut short, and there is no reason for this one to guard itself differently.
  if data == nil then
    local err
    data, err = guardedRead(path)
    if err ~= nil then return false, err end
  end
  if data == nil or data == "" then return false, "noregistry" end
  local want = trim(batteryId)
  if want == "" then return false end
  if isRetired(data, want) then return false, "notfound" end

  local start, contentEnd = findLine(data, want)
  if start == nil then return false, "notfound" end

  local line = string.sub(data, start, contentEnd)
  -- The two fields that are rewritten are anchored by a frontier, so the match may only begin
  -- where a word character does not precede it. Unanchored, the stamp reaches inside the
  -- pilot's own fields: a field spelled "recycles" is counted up as if it were the cycle count.
  local CYCLES = "%f[%w_][cC][yY][cC][lL][eE][sS]%s*="
  local LAST = "%f[%w_][lL][aA][sS][tT]%s*="

  local cycles = tonumber(string.match(line, CYCLES .. "%s*(%d+)")) or 0
  if string.match(line, CYCLES) ~= nil then
    line = string.gsub(line, CYCLES .. "%s*%d*", "cycles=" .. (cycles + 1), 1)
  else
    line = line .. ";cycles=" .. (cycles + 1)
  end

  local date = M.formatDate(dt)
  if string.match(line, LAST) ~= nil then
    line = string.gsub(line, LAST .. "%s*[^;]*", "last=" .. date, 1)
  else
    line = line .. ";last=" .. date
  end

  local out = string.sub(data, 1, start - 1) .. line .. string.sub(data, contentEnd + 1)
  return atomicReplace(path, out)
end

-- Appends a pack at the end of the file. A missing file is not an error: it is created with
-- this first pack. `entry.models` is the serialised comma list, or nil for "every model".
function M.createBattery(entry, alsoUsed)
  local path = M.registryPath()
  local data, err = guardedRead(path)
  if err ~= nil then return err end
  local id = trim(entry ~= nil and entry.id or "")
  if id == "" or M.sanitizeId(id) ~= id then return false end
  if data ~= nil and findLine(data, id) ~= nil then return "collision" end
  if isRetired(data, id) or isLoggedId(alsoUsed, id) then return "retired" end

  local line = serializeEntry(entry)
  local out
  if data == nil then
    out = line .. "\n"
  else
    out = data .. (string.sub(data, -1) == "\n" and "" or "\n") .. line .. "\n"
  end
  if #out > READ_CAP then return "toobig" end
  return atomicReplace(path, out, true)
end

-- Line surgery on the pack whose id is `oldId`. `fields` follows editLine's contract: a value
-- is written, false removes the key and an absent key keeps the field verbatim. Changing the id
-- is refused with "collision" when the new one already belongs to another line.
function M.updateBattery(oldId, fields, alsoUsed)
  local path = M.registryPath()
  local data, err = guardedRead(path)
  if err ~= nil then return err end
  if data == nil then return "notfound" end
  local want = trim(oldId)
  if want == "" then return "notfound" end
  if type(fields) ~= "table" then return false end

  local newId = (fields.id ~= nil and fields.id ~= false) and trim(fields.id) or nil
  if fields.id == false or (newId ~= nil and newId ~= want and (newId == "" or M.sanitizeId(newId) ~= newId)) then
    return false
  end
  if newId ~= nil and newId ~= want and findLine(data, newId) ~= nil then
    return "collision"
  end
  if isRetired(data, want) then return "retired" end
  if newId ~= nil and newId ~= want and (isRetired(data, newId) or isLoggedId(alsoUsed, newId)) then
    return "retired"
  end

  local start, contentEnd = findLine(data, want)
  if start == nil then return "notfound" end
  local out = string.sub(data, 1, start - 1)
    .. editLine(string.sub(data, start, contentEnd), fields)
    .. string.sub(data, contentEnd + 1)
  if newId ~= nil and newId ~= want then
    out = out .. (string.sub(out, -1) == "\n" and "" or "\n") .. RETIRED_PREFIX .. want .. "\n"
  end
  if #out > READ_CAP then return "toobig" end
  return atomicReplace(path, out)
end

-- Replace the pack's line with its retirement marker in the same atomic edit.
-- The original terminator and every unrelated byte are preserved.
function M.deleteBattery(id)
  local path = M.registryPath()
  local data, err = guardedRead(path)
  if err ~= nil then return err end
  if data == nil then return "notfound" end
  local want = trim(id)
  if want == "" then return "notfound" end
  local start, contentEnd = findLine(data, want)
  if start == nil then return "notfound" end
  local out = string.sub(data, 1, start - 1) .. RETIRED_PREFIX .. want .. string.sub(data, contentEnd + 1)
  if #out > READ_CAP then return "toobig" end
  return atomicReplace(path, out)
end

-- ---------------------------------------------------------------------------
-- Field sanitising, shared by the editor and by anything writing a line
-- ---------------------------------------------------------------------------

function M.sanitizeId(value)
  return string.sub(string.gsub(tostring(value or ""), "[^A-Za-z0-9_%-]", ""), 1, 24)
end

function M.sanitizeName(value)
  local cleaned = string.gsub(tostring(value or ""), "[;%c]", "")
  return string.sub(trim(cleaned), 1, 24)
end

-- The `models` field of a pack is a LIST, so the two characters that carry its meaning survive:
-- "," separates the names and "*" stands for every model. Only ";", which separates the fields of
-- a registry line, and control characters are removed. Each name is trimmed on its own, so
-- "a, b" and "a,b" are the same list, and an empty one is dropped rather than kept as a name that
-- nothing can ever match. The joined list is kept whole, however many models it names.
function M.sanitizeModelList(value)
  local cleaned = string.gsub(tostring(value or ""), "[;%c]", "")
  local names = {}
  local from = 1
  while true do
    local at = string.find(cleaned, ",", from, true)
    local name = trim(at and string.sub(cleaned, from, at - 1) or string.sub(cleaned, from))
    if name ~= "" then names[#names + 1] = name end
    if at == nil then break end
    from = at + 1
  end
  return table.concat(names, ",")
end

M.trim = trim

return M
