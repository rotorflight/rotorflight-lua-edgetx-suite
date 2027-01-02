-- XDFly, OMP and ZTW keep pole pairs, 1 to 30, one below the number in the block. The three pages name the row so, offer that
-- range, and keep a greater number an earlier release may have stored until it is changed. Offline, from the repository root:
--   lua5.3 bin/esc/verify_family_pole_pairs.lua
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local newWorld = dofile("bin/esc/esc_page_world.lua")
local POLES = 35 -- of the block's 44 bytes, counted from 1: two bytes, the low one first

local function open(maker, stored)
  local fields, notice = {}, nil
  local h = newWorld(maker, { modules = {
    ["ui/controls.lua"] = {
      appendStaticSectionHeader = function() end,
      appendEscSubheader = function() return 0 end,
      appendNumberField = function(_, _, _, _, label, options) fields[label] = options return 40 end,
      appendComboSelect = function() return 40 end
    },
    ["ui/loading_overlay.lua"] = { appendNotice = function(_, options) notice = options end },
  } })
  local api = assert(loadfile("src/rfsuite/tasks/msp/api/esc_parameters_" .. maker .. ".lua"))()
  local block = {}
  for i, value in ipairs(api.simulatorResponse) do block[i] = value end
  equal(#block, 44, maker .. ": length of the block")
  block[POLES], block[POLES + 1] = stored, 0
  h.answer(h.untilRead(), block)
  h.ui.currentSection = 3
  h.page.build(h.ctx)
  assert(notice, "the safety notice is missing").press()
  h.page.build(h.ctx)
  function h.save()
    equal(h.page.onSave(h.ctx), true, maker .. ": Save is taken")
    local write
    for _, message in ipairs(h.queue.entries) do if message.command == api.writeCommand and message.isWrite then write = message end end
    return assert(write, "no write").payload, block
  end
  h.row = fields["Motor Pole Pairs"]
  equal(fields["Motor Poles"], nil, maker .. ": no row for the number of poles")
  return h
end

for _, maker in ipairs({ "xdfly", "omp", "ztw" }) do
  local h = open(maker, 4)
  if h.row then
    equal(h.row.get(), 5, maker .. ": pole pairs shown")
    equal(h.row.min, 1, maker .. ": from 1")
    equal(h.row.max, 30, maker .. ": to 30")
    equal(h.row.helpText ~= nil, true, maker .. ": explained behind ?")
    h.row.set(30)
    local written = h.save()
    equal(written[POLES], 29, maker .. ": 30 is stored one below")
  else equal(false, true, maker .. ": there is a row for the pole pairs") end

  h = open(maker, 39)
  if h.row then
    equal(h.row.get(), 40, maker .. ": a greater number is shown as it is")
    equal(h.row.max, 40, maker .. ": and is in range")
    local written, block = h.save()
    local same = 0
    for i = 3, #block do if written[i] == block[i] then same = same + 1 end end
    equal(same, #block - 2, maker .. ": and a Save without a change keeps every setting")
  end
end
print(string.format("pole pairs of XDFly, OMP and ZTW: %d checks, %d failed", checks, failures))
os.exit(failures == 0 and 0 or 1)
