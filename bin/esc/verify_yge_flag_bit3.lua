-- Run the real YGE page with recorded MSP requests and edited simulator replies.
-- Invoke from the repository root: lua bin/esc/verify_yge_flag_bit3.lua
local checks, failures = 0, 0
local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print("FAIL " .. label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
  end
end

local newWorld = dofile("bin/esc/esc_page_world.lua")
local function newPage()
  local fields, combos, notice = {}, {}, nil
  local h = newWorld("yge", { modules = {
    ["ui/controls.lua"] = {
      appendStaticSectionHeader = function() end,
      appendEscSubheader = function() return 0 end,
      appendNumberField = function(_, _, _, _, label, options)
        fields[label] = options
        return 40
      end,
      appendComboSelect = function(_, _, _, _, label, _, value, set)
        combos[label] = { value = value, set = set }
        return 40
      end
    },
    ["ui/loading_overlay.lua"] = {
      appendNotice = function(_, options) notice = options end
    },
  } })
  h.api = assert(loadfile("src/rfsuite/tasks/msp/api/esc_parameters_yge.lua"))()
  h.fields, h.combos = fields, combos
  h.pass()
  function h.build()
    h.page.build(h.ctx)
    assert(notice, "initial safety notice missing").press()
    h.page.build(h.ctx)
  end
  return h
end

local scenarios = {
  { name = "bit 3 set, BEC lowered", flags = 0xAA, initialVoltage = 120, voltage = 84,
    controls = 0x05, escType = 5712, maxVoltage = 120 },
  { name = "bit 3 clear, BEC raised to 12 V", flags = 0x55, initialVoltage = 84, voltage = 120,
    controls = 0x02, escType = 5712, maxVoltage = 120 },
  { name = "8.4 V model, bit 3 set", flags = 0xAE, initialVoltage = 55, voltage = 84,
    controls = 0x01, escType = 848, maxVoltage = 84 },
  { name = "8.4 V model, bit 3 clear", flags = 0x51, initialVoltage = 55, voltage = 84,
    controls = 0x06, escType = 848, maxVoltage = 84 }
}

for _, scenario in ipairs(scenarios) do
  local function eq(actual, expected, label)
    equal(actual, expected, scenario.name .. ": " .. label)
  end
  local ok, err = pcall(function()
    local h = newPage()
    local reply = {}
    for i, value in ipairs(h.api.simulatorResponse) do reply[i] = value end
    -- One-based offsets in the 66-byte block, including its two-byte MSP header.
    reply[7], reply[8] = scenario.initialVoltage, 0
    reply[25], reply[26] = scenario.escType & 0xFF, (scenario.escType >> 8) & 0xFF
    reply[55] = scenario.flags
    eq(#reply, 66, "fixture length")
    local read = assert(h.queue.entries[1], "initial read missing")
    eq(read.command, h.api.command, "initial read command")
    read.processReply(read, reply)
    h.build()

    local bec = assert(h.fields["BEC Voltage"], "BEC Voltage field missing")
    eq(bec.get(), scenario.initialVoltage, "BEC voltage read from reply")
    eq(bec.min, 55, "BEC minimum unchanged")
    eq(bec.max, scenario.maxVoltage, "BEC maximum follows model, not bit 3")
    eq(bec.step, 1, "BEC step unchanged")
    eq(scenario.voltage >= bec.min and scenario.voltage <= bec.max, true, "edit is within range")
    bec.set(scenario.voltage)
    eq(bec.get(), scenario.voltage, "BEC setter updates voltage")
    eq(h.page.hasUnsavedChanges(), true, "BEC setter marks page dirty")

    -- Exercise each real control callback, with all three bits changed in both directions.
    for bit, label in ipairs({ "Direction", "F3C Auto", "Keep mAh" }) do
      local control = assert(h.combos[label], label .. " control missing")
      eq(control.value, (scenario.flags >> (bit - 1)) & 1, label .. " read from flags")
      control.set((scenario.controls >> (bit - 1)) & 1)
    end
    eq(h.page.onSave(h.ctx), true, "save accepted after read")
    eq(#h.queue.entries, 2, "one write queued after initial read")
    local write = assert(h.queue.entries[2], "write missing")
    eq(write.command, h.api.writeCommand, "save command")
    eq(write.isWrite, true, "save classified as write")
    eq(#write.payload, #reply, "write keeps block length")
    eq(write.payload[7] | (write.payload[8] << 8), scenario.voltage, "written BEC voltage")
    local flags = assert(write.payload[55], "written flags byte missing")
    eq((flags >> 3) & 1, (scenario.flags >> 3) & 1, "bit 3 preserved")
    eq(flags & 0xF0, scenario.flags & 0xF0, "bits 4..7 preserved")
    for bit = 0, 2 do
      eq((flags >> bit) & 1, (scenario.controls >> bit) & 1, "bit " .. bit .. " follows control")
    end
    eq(flags, (scenario.flags & 0xF8) | scenario.controls, "complete flags byte")
  end)
  if not ok then
    failures = failures + 1
    print("FAIL " .. scenario.name .. ": " .. tostring(err))
  end
end

if failures > 0 then
  print("YGE flags bit 3: " .. failures .. " failures, " .. checks .. " assertions checked")
  os.exit(1)
end
print("YGE flags bit 3: " .. checks .. " assertions passed")
