-- Whether a radio model was deleted since something was kept for its file.
--
-- EdgeTX hands a deleted model's file name to a later one. It does not erase the file it deletes: it copies it to
-- /MODELS/DELETED under the same name, over what stood there, and removes the original (storage/modelslist.cpp,
-- removeModel, 2.11 and 2.12). So whoever keeps something for a model file takes a note of what stands there at that
-- moment, and a file there later that was not says that the model was deleted since. Where one stood there already,
-- another length says the same. Its time alone says it only to those who lose nothing by a mistake (`exact`): it changes
-- too when a card's files are copied to another card.
--
-- No sign, and everything stays as it was: a model removed on a computer, and a card or a radio that does not answer.
--
-- A model can be brought back by hand with its copy left in that folder, and a deletion can fail behind the copy. So
-- where a way back hangs on it, newCompare tells whether the model now is the deleted one.
local M = {}

local MODELS, DELETED = "/MODELS/", "/MODELS/DELETED/"
-- Every note is this long, so that one can be put in another's place in a file that counts its bytes.
local NOTE = "%010d %04d%02d%02d%02d%02d%02d"
local NOTHING = string.rep("-", 25)
local LENGTH = 10 -- the part of a note that is the file's length

-- The parts of a model's file a set-up and its restore write. Not the flight modes: EdgeTX keeps the trims there.
local PARTS = { header = true, mixData = true, logicalSw = true, gvars = true }
local PIECE = 1024

local function log(level, fmt, ...)
  local L = _G.rfsuite and _G.rfsuite.Log
  if type(L) == "table" and type(L.emitf) == "function" then pcall(L.emitf, "rfsuite.inflight", level, fmt, ...) end
end

local function stat(path)
  if type(fstat) ~= "function" then return nil end
  local ok, info = pcall(fstat, path)
  return ok and type(info) == "table" and info or nil
end

--- What stands in the deleted folder under a model's file name, or nil where the card does not say.
function M.note(file)
  if type(file) ~= "string" or file == "" then return nil end
  local info = stat(DELETED .. file)
  if info then
    local t = type(info.time) == "table" and info.time or {}
    local function n(value) return math.floor(tonumber(value) or 0) end
    return string.format(NOTE, n(info.size), n(t.year), n(t.mon), n(t.day), n(t.hour), n(t.min), n(t.sec))
  end
  -- "Nothing there" is believed only from a card that answers for the model itself.
  return stat(MODELS .. file) and NOTHING or nil
end

--- Whether the model of that file was deleted since the note was taken. No note, or no answer now: no.
function M.since(file, noted, exact)
  if type(noted) ~= "string" or noted == "" then return false end
  local now = M.note(file)
  if now == nil or now == NOTHING or now == noted then return false end
  local gone = exact == true or string.sub(now, 1, LENGTH) ~= string.sub(noted, 1, LENGTH)
  if gone then log("debug", "%s was deleted since: noted %s, now %s", file, noted, now) end
  return gone
end

-- What was read so far. A pass can be stopped anywhere by the instruction limit, so a piece makes a new one of these and
-- takes the old one's place in one assignment: stopped before that, the same piece is worked through again.
local function newReader(path)
  local file = io.open(path, "r")
  -- The line break in front lets the first key be found like the others.
  return file and { path = path, file = file, bytes = 0, buffer = "\n", parts = {}, text = "" } or nil
end

local function close(reader)
  local file = reader and reader.file
  if file then
    reader.file = nil
    pcall(io.close, file)
  end
end

-- One piece of the file. The keys at the left edge divide it; what is not asked for is dropped as it comes.
local function readPiece(reader)
  if reader.piece == nil then reader.piece = io.read(reader.file, PIECE) or "" end
  local piece = reader.piece
  local ended = piece == ""
  -- A key of its own ends the last part; the file's own last line break stands in front of it.
  local buffer = ended and reader.buffer .. "end:" or reader.buffer .. piece
  local parts, text, wanted = {}, reader.text, reader.wanted
  for key, value in pairs(reader.parts) do parts[key] = value end
  local at = 1
  while true do
    local edge = string.find(buffer, "\n%a", at)
    if edge == nil then break end
    local key = string.match(buffer, "^(%w+):", edge + 1)
    if key == nil then
      if string.find(buffer, "\n", edge + 1, true) == nil then break end
      at = edge + 1
    else
      if wanted then parts[wanted] = text .. string.sub(buffer, at, edge) end
      text, wanted = "", PARTS[key] and key or nil
      at = edge + 1 + #key
      -- Past the key, on its colon: a part begins behind it.
    end
  end
  -- The last line break may belong to a key whose name is still to come.
  local keep = string.find(buffer, "\n[^\n]*$", at) or #buffer + 1
  if wanted and keep > at then text = text .. string.sub(buffer, at, keep - 1) end
  return {
    path = reader.path, file = reader.file, ended = ended, bytes = reader.bytes + #piece, parts = parts, text = text,
    wanted = wanted, buffer = string.sub(buffer, math.max(at, keep))
  }
end

-- Read to its end: a read that fails looks like the end of the file.
local function isWhole(reader)
  local info = stat(reader.path)
  return info ~= nil and tonumber(info.size) == reader.bytes and reader.parts.mixData ~= nil
end

local function nameOf(reader)
  local header = reader.parts.header
  return header and string.match(header, "\n%s+name:%s*([^\r\n]*)")
end

-- A deletion that fails can leave half a copy, with the model still in its place: one that has what the model has, as
-- far as it goes, proves nothing. A part cut within a line is not there at all, as nothing ends it.
local function isStart(part, of)
  return part == nil or of ~= nil and string.sub(of, 1, #part) == part
end

--- Whether the model of that file is the one in the deleted folder, brought back. Drive it with compareStep.
-- `names`: compare the models' names too, as a new model from the same template has the same lines; `ownName` is the
-- model's own where a craft's name may stand in for it.
function M.newCompare(file, names, ownName)
  return { file = file, names = names, own = ownName, now = newReader(MODELS .. file), gone = newReader(DELETED .. file) }
end

--- One piece of one of the two files. Answers true once `compare.same` stands: true, false, or nil where one of
-- them could not be read whole.
function M.compareStep(compare)
  local now, gone = compare.now, compare.gone
  if now and gone then
    if not now.ended then
      compare.now = readPiece(now)
      return false
    end
    if not gone.ended then
      compare.gone = readPiece(gone)
      return false
    end
    if isWhole(now) and isWhole(gone) then
      local a, b = now.parts, gone.parts
      local same = a.mixData == b.mixData and a.logicalSw == b.logicalSw and a.gvars == b.gvars
      if same and compare.names then
        local name = nameOf(gone)
        same = name == nameOf(now) or compare.own ~= nil and name == '"' .. compare.own .. '"'
      elseif not same and isStart(b.mixData, a.mixData) and isStart(b.logicalSw, a.logicalSw) and isStart(b.gvars, a.gvars) then
        same = nil
      end
      compare.same = same
    end
  end
  close(now)
  close(gone)
  log("debug", "%s against its deleted copy: same %s", tostring(compare.file), tostring(compare.same))
  compare.now, compare.gone = nil, nil
  return true
end

--- A comparison that is not wanted any more.
function M.drop(compare)
  if compare then
    close(compare.now)
    close(compare.gone)
  end
end

return M
