local Derived = {}

local requireModule = (_G.rfsuite and _G.rfsuite.require)
if not requireModule then
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local rChunk = loadScript(_G.rfsuite.paths.core .. "/lib/require.lua", mode)
  if rChunk then
    local ok, res = pcall(rChunk)
    if ok and type(res) == "function" then
      requireModule = res
    end
  end
end
requireModule = requireModule or function(path)
  local fullPath = string.sub(path, 1, 1) == "/" and path or (_G.rfsuite.paths.core .. "/" .. path)
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(fullPath, mode)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then return mod end
  end
  return nil
end

local Utils = requireModule("widgets/dashboard/objects/common.lua")

local IMAGE_DIR = "/IMAGES/"
local LOGO_FILE = _G.rfsuite.paths.core .. "/widgets/dashboard/gfx/logo.png"

-- What EdgeTX accepts for a model bitmap on a colour radio (radio/src/sdcard.h,
-- BITMAPS_EXT), with the empty one first so the same lookup also resolves a name that
-- already carries its extension -- which is what model.getInfo().bitmap reports.
--
-- One spelling per extension is enough: FatFs compares long file names case-insensitively
-- (radio/src/thirdparty/FatFs/ff.c, cmp_lfn), so ".PNG" on the card matches ".png" here.
local IMAGE_EXTENSIONS = { "", ".png", ".bmp", ".jpg", ".jpeg" }

-- Does a readable file sit at `path`?
--
-- `fstat` is the radio's own stat and returns nothing at all for a path that is not there
-- (radio/src/lua/api_filesystem.cpp, luaFstat), so it answers the question without opening
-- a handle. It answers for directories too, and the empty extension above can put a
-- directory name in front of it, so the AM_DIR bit is taken back out.
local function fileExists(path)
  if type(fstat) ~= "function" then return false end
  local ok, info = pcall(fstat, path)
  if not ok or type(info) ~= "table" then return false end
  local attrib = tonumber(info.attrib) or 0
  if bit32 and type(bit32.btest) == "function" and bit32.btest(attrib, 0x10) then
    return false
  end
  return true
end

--- The first file under /IMAGES/ that `name` resolves to, or nil.
local function findImage(name)
  if type(name) ~= "string" or name == "" then return nil end
  for i = 1, #IMAGE_EXTENSIONS do
    local path = IMAGE_DIR .. name .. IMAGE_EXTENSIONS[i]
    if fileExists(path) then return path end
  end
  return nil
end

-- The last resolution and the inputs it was made from. The lookup walks the card, so it
-- runs when one of those inputs changes and not once per telemetry read; a single memo
-- rather than a table, because only the current craft can be on screen.
local imageKey, imageFile, imageCaption, imageOwn

--- The model image, its caption and whether the image is the model's own rather than the suite's logo standing
--- in for it: which picture belongs to the craft in front of us.
--
-- The craft name comes from the flight controller and the other three from the radio, so
-- the picture follows the model rather than the radio slot it is flown from. A per-cell
-- variant comes first, which is how one airframe flown on two batteries gets two pictures.
local function resolveModelImage(craftName, edgetxName, edgetxBitmap, cells)
  -- A flight controller with no name answers the read with an empty string rather than
  -- with nothing (tasks/msp/api/name.lua, Api.parse), so "" is the case to step over.
  if type(craftName) ~= "string" then craftName = "" end
  if type(edgetxName) ~= "string" then edgetxName = "" end
  if type(edgetxBitmap) ~= "string" then edgetxBitmap = "" end
  cells = math.floor(tonumber(cells) or 0)

  local key = craftName .. "\0" .. edgetxName .. "\0" .. edgetxBitmap .. "\0" .. cells
  if key == imageKey then return imageFile, imageCaption, imageOwn end

  local file = nil
  if craftName ~= "" then
    if cells > 0 then file = findImage(craftName .. "-" .. cells .. "S") end
    if not file then file = findImage(craftName) end
  end
  if not file then file = findImage(edgetxBitmap) end

  local caption = nil
  if craftName ~= "" then
    caption = craftName
  elseif edgetxName ~= "" then
    caption = edgetxName
  end

  imageKey, imageFile, imageCaption, imageOwn = key, file or LOGO_FILE, caption, file ~= nil
  return imageFile, imageCaption, imageOwn
end

-- The size of the model's picture in pixels, `{ w, h }`, for a theme that names `model_image_size` in its `sources`; nil
-- where the radio cannot tell. The radio tells it of a picture it has read as a whole, so it is asked where the picture has changed
-- and only for such a theme.
local sizedFile, size
local function imageSize(file)
  if file == sizedFile then return size end
  local ok, w, h = pcall(function() return Bitmap.getSize(Bitmap.open(file)) end)
  local isStop = _G.rfsuite.isCpuLimitError
  if not ok and isStop and isStop(w) then error(w, 0) end
  local known = ok and type(w) == "number" and type(h) == "number" and w > 0 and h > 0
  sizedFile, size = file, known and { w = w, h = h } or nil
  local Log = _G.rfsuite.Log
  if Log then Log.emitf("rfsuite.widget", "debug", "picture %s read for its size: %s", file, size and w .. "x" .. h or "none") end
  return size
end

-- Builds `state.derived`: one resolved value per source the standing tree reads, so the
-- reactive sweep never probes. Probing (sensors, `model.getInfo`) is legal HERE -- this
-- runs in the widget's own pass, inside its pcall, on the telemetry-read cadence -- and
-- illegal in a reactive closure, which runs per frame on the refresh's leftover budget
-- outside any pcall (see GEMINI.md, "Dashboard reactive closures").
function Derived.build(state, sources)
  if type(state) ~= "table" then return end
  if not (Utils and type(Utils.mapTelemetrySource) == "function") then return end

  local craftName = nil
  if _G.rfsuite and type(_G.rfsuite.session) == "table" then
    craftName = _G.rfsuite.session.modelName
  end
  -- One read of the radio's model per build: each call returns a new table, and the name,
  -- the bitmap and the model_name fallback below all come from the same answer.
  local info = nil
  if model and type(model.getInfo) == "function" then
    info = model.getInfo()
  end

  local snap, sized = {}, false
  -- The speed controller's status is asked for once: its text and its level are two sources of one verdict.
  local verdict, asked = nil, false
  if type(sources) == "table" then
    for i = 1, #sources do
      local source = sources[i]
      -- model_name is set below for every build, so it is not resolved here as well.
      if source == "model_image_size" then
        sized = true
      elseif type(source) == "string" and source ~= "" and source ~= "model_name" then
        local field = Utils.ESC_FIELDS[source]
        if field then
          if not asked then verdict, asked = Utils.escVerdict(state), true end
          snap[source] = verdict and verdict[field]
        else
          snap[source] = Utils.mapTelemetrySource(source, state)
        end
      end
    end
  end

  -- Read by the image and text objects whether or not any box declares them as a source.
  -- The same order as Utils.mapTelemetrySource("model_name"): the craft name, then the
  -- EdgeTX model name, then "--".
  if type(craftName) == "string" and craftName ~= "" then
    snap.model_name = craftName
  elseif info and type(info.name) == "string" and info.name ~= "" then
    snap.model_name = info.name
  else
    snap.model_name = "--"
  end
  if info then
    snap.edgetx_model_name = info.name
    snap.edgetx_model_bitmap = info.bitmap
  end

  snap.model_image, snap.model_image_caption, snap.model_image_own = resolveModelImage(
    craftName, snap.edgetx_model_name, snap.edgetx_model_bitmap, state.batteryCellCount)
  if sized then snap.model_image_size = imageSize(snap.model_image) end

  -- Assigned once, as a fresh table per build: closures hold `state` and read mid-sweep,
  -- so the swap has to be atomic -- a table filled in place would show half a snapshot.
  state.derived = snap
end

return Derived
