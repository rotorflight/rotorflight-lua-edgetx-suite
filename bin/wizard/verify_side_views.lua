-- The three side views of the helicopter are shipped as scaled-down copies of pictures of 2000 by
-- 1000 pixels. This holds every shipped copy against its source: each pixel should be close to the
-- mean of the source pixels it covers. A copy that was scaled by reading only a few of them has
-- broken outlines and is far from it.
--
--   lua5.3 bin/wizard/verify_side_views.lua
local SOURCE = "artwork/helicopter_setup/heli/accepted/"
local SHIPPED = "src/rfsuite/app/pages/helicopter_setup/gfx/"
local NAMES = { "heli-level", "heli-remove-blades", "heli-tail-lift" }
local SETS = { { folder = "", w = 220, h = 160 }, { folder = "small/", w = 154, h = 112 } }
-- The mean difference per channel, of 255, in the worst square of 8 by 8 pixels, so that a small
-- detail counts as much as a long outline. Scaled in steps of two the copies are at 7 to 11, scaled
-- in a single step at 25 to 35, and with the "20" at the lifted tail wiped out at 36 or more.
local SQUARE, LIMIT = 8, 16

local byte, sub = string.byte, string.sub

-- Inflate (RFC 1951) of a zlib stream, returned as one string.
local LENGTH, DISTANCE = {}, {}
do
  local base = 3
  for code = 257, 284 do
    local extra = code < 265 and 0 or (code - 261) // 4
    LENGTH[code] = { base, extra }
    base = base + (1 << extra)
  end
  LENGTH[285] = { 258, 0 }
  base = 1
  for code = 0, 29 do
    local extra = code < 4 and 0 or (code - 2) // 2
    DISTANCE[code] = { base, extra }
    base = base + (1 << extra)
  end
end
local ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local function codebook(lengths, last)
  local count, first, book = {}, {}, {}
  for len = 0, 15 do count[len] = 0 end
  for symbol = 0, last do count[lengths[symbol] or 0] = count[lengths[symbol] or 0] + 1 end
  local code = 0
  count[0] = 0
  for len = 1, 15 do
    code = (code + count[len - 1]) << 1
    first[len] = code
  end
  for symbol = 0, last do
    local len = lengths[symbol] or 0
    if len > 0 then
      -- The leading 1 keeps codes of different lengths apart.
      book[(1 << len) | first[len]] = symbol
      first[len] = first[len] + 1
    end
  end
  return book
end

local function inflate(data)
  local at, held, bits = 3, 0, 0
  local function take(n)
    while bits < n do
      held = held | (byte(data, at) << bits)
      at, bits = at + 1, bits + 8
    end
    local value = held & ((1 << n) - 1)
    held, bits = held >> n, bits - n
    return value
  end
  local function symbol(book)
    local code = 1
    for _ = 1, 15 do
      code = (code << 1) | take(1)
      local found = book[code]
      if found then return found end
    end
    error("not a deflate code")
  end

  local out, size = {}, 0
  repeat
    local final, kind = take(1), take(2)
    if kind == 0 then
      held, bits = 0, 0
      local length = byte(data, at) | (byte(data, at + 1) << 8)
      for i = at + 4, at + 3 + length do
        size = size + 1
        out[size] = byte(data, i)
      end
      at = at + 4 + length
    else
      assert(kind < 3, "not a deflate block")
      local literals, distances
      if kind == 1 then
        local lengths = {}
        for i = 0, 287 do lengths[i] = i < 144 and 8 or i < 256 and 9 or i < 280 and 7 or 8 end
        literals = codebook(lengths, 287)
        for i = 0, 29 do lengths[i] = 5 end
        distances = codebook(lengths, 29)
      else
        local nliteral, ndistance, ncode = take(5) + 257, take(5) + 1, take(4) + 4
        local lengths = {}
        for i = 1, ncode do lengths[ORDER[i]] = take(3) end
        local book = codebook(lengths, 18)
        local all, n = {}, 0
        while n < nliteral + ndistance do
          local value, times = symbol(book), 1
          if value == 16 then value, times = all[n - 1], take(2) + 3
          elseif value == 17 then value, times = 0, take(3) + 3
          elseif value == 18 then value, times = 0, take(7) + 11 end
          for _ = 1, times do all[n], n = value, n + 1 end
        end
        literals = codebook(all, nliteral - 1)
        lengths = {}
        for i = 0, ndistance - 1 do lengths[i] = all[nliteral + i] end
        distances = codebook(lengths, ndistance - 1)
      end
      while true do
        local value = symbol(literals)
        if value < 256 then
          size = size + 1
          out[size] = value
        elseif value == 256 then
          break
        else
          local length = LENGTH[value][1] + take(LENGTH[value][2])
          local pair = DISTANCE[symbol(distances)]
          local back = pair[1] + take(pair[2])
          for i = size + 1, size + length do out[i] = out[i - back] end
          size = size + length
        end
      end
    end
  until final == 1
  return out
end

-- An 8-bit RGBA picture as rows of bytes; anything else is refused.
local function readPicture(path)
  local f = assert(io.open(path, "rb"), "missing picture " .. path)
  local data = f:read("a")
  f:close()
  assert(sub(data, 1, 8) == "\137PNG\r\n\26\n", path .. " is not a PNG")
  local w, h, depth, color, _, _, interlaced = string.unpack(">I4I4BBBBB", data, 17)
  assert(depth == 8 and color == 6 and interlaced == 0, path .. " is not a plain RGBA picture")
  assert(sub(data, -8, -5) == "IEND", path .. " is cut off")
  local parts, at = {}, 9
  while at < #data do
    local length = string.unpack(">I4", data, at)
    if sub(data, at + 4, at + 7) == "IDAT" then parts[#parts + 1] = sub(data, at + 8, at + 7 + length) end
    at = at + 12 + length
  end
  local raw = inflate(table.concat(parts))
  local stride, rows, above = w * 4, {}, {}
  for i = 1, stride do above[i] = 0 end
  for y = 0, h - 1 do
    local from = y * (stride + 1) + 1
    local filter, row = raw[from], {}
    for i = 1, stride do
      local value = raw[from + i]
      local left, up = row[i - 4] or 0, above[i]
      if filter == 1 then value = value + left
      elseif filter == 2 then value = value + up
      elseif filter == 3 then value = value + (left + up) // 2
      elseif filter == 4 then
        local corner = i > 4 and above[i - 4] or 0
        local dl, du, dc = math.abs(up - corner), math.abs(left - corner), math.abs(left + up - 2 * corner)
        value = value + (dl <= du and dl <= dc and left or du <= dc and up or corner)
      else
        assert(filter == 0, path .. " is damaged")
      end
      row[i] = value & 255
    end
    rows[y], above = row, row
  end
  return { w = w, h = h, rows = rows }
end

-- The source as the shipped frame shows it: as wide as the frame, 25 of 160 units from the top.
-- Colour counts by its opacity, so that what is behind a transparent pixel does not matter.
local function expected(source, w, h)
  local scale, top = source.w / w, 25 * h / 160
  local sums = {}
  for i = 1, w * h * 4 do sums[i] = 0 end
  for sy = 0, source.h - 1 do
    local y = math.floor((sy + 0.5) / scale + top)
    local row = source.rows[sy]
    for sx = 0, source.w - 1 do
      local alpha = row[sx * 4 + 4]
      if alpha > 0 then
        local to = (y * w + math.floor((sx + 0.5) / scale)) * 4
        for c = 1, 3 do sums[to + c] = sums[to + c] + row[sx * 4 + c] * alpha / 255 end
        sums[to + 4] = sums[to + 4] + alpha
      end
    end
  end
  for i = 1, #sums do sums[i] = sums[i] / (scale * scale) end
  return sums
end

local function difference(picture, wanted)
  local worst = 0
  for top = 0, picture.h - 1, SQUARE do
    for left = 0, picture.w - 1, SQUARE do
      local bottom, right = math.min(top + SQUARE, picture.h) - 1, math.min(left + SQUARE, picture.w) - 1
      local sum = 0
      for y = top, bottom do
        local row = picture.rows[y]
        for x = left, right do
          local to, alpha = (y * picture.w + x) * 4, row[x * 4 + 4]
          for c = 1, 3 do sum = sum + math.abs(row[x * 4 + c] * alpha / 255 - wanted[to + c]) end
          sum = sum + math.abs(alpha - wanted[to + 4])
        end
      end
      worst = math.max(worst, sum / ((bottom - top + 1) * (right - left + 1) * 4))
    end
  end
  return worst
end

-- What a single coarse step does: one source pixel for each written one.
local function nearest(source, w, h)
  local scale, top, rows = source.w / w, 25 * h / 160, {}
  for y = 0, h - 1 do
    local from, row = source.rows[math.floor((y + 0.5 - top) * scale)], {}
    for x = 0, w - 1 do
      local sx = math.floor((x + 0.5) * scale)
      for c = 1, 4 do row[x * 4 + c] = from and from[sx * 4 + c] or 0 end
    end
    rows[y] = row
  end
  return { w = w, h = h, rows = rows }
end

local failures = 0
local function check(ok, label)
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end

for _, name in ipairs(NAMES) do
  local source = readPicture(SOURCE .. name .. ".png")
  for _, set in ipairs(SETS) do
    local label = "gfx/" .. set.folder .. name .. ".png"
    local picture = readPicture(SHIPPED .. set.folder .. name .. ".png")
    check(picture.w == set.w and picture.h == set.h, label .. " is " .. picture.w .. "x" .. picture.h)
    if picture.w == set.w and picture.h == set.h then
      local wanted = expected(source, set.w, set.h)
      local off, control = difference(picture, wanted), difference(nearest(source, set.w, set.h), wanted)
      check(off < LIMIT, string.format("%s differs from its source by %.1f, allowed is %d", label, off, LIMIT))
      check(control > LIMIT, string.format("control: a coarse copy of %s passes with %.1f", label, control))
      print(string.format("%s: %.1f (coarse copy %.1f)", label, off, control))
    end
  end
end
print(failures == 0 and "The side views keep their outlines" or failures .. " failures")
os.exit(failures == 0 and 0 or 1)
