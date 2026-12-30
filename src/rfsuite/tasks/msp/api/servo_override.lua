-- EdgeTX MSP API: SERVO_OVERRIDE (ported)
-- Used by the setup assistant.
-- The write is U8 servo id and U16 action and, only when the caller supplies `timeout`, a U16
-- timeout in ms. Use a timeout only after a firmware capability probe; a timeout that is not a
-- number is refused rather than dropped, because the untimed form is a persistent override.

local Api = {
  command = 192,
  writeCommand = 193
}

local FIELD_SPEC = {
  {"servo_1", "U16"}, {"servo_2", "U16"}, {"servo_3", "U16"}, {"servo_4", "U16"},
  {"servo_5", "U16"}, {"servo_6", "U16"}, {"servo_7", "U16"}, {"servo_8", "U16"}
}

local WRITE_FIELD_SPEC = {
  {"servo_id", "U8"}, {"action", "U16"}
}

local SIM_RESPONSE = {209,7, 209,7, 209,7, 209,7, 209,7, 209,7, 209,7, 209,7}

Api.fields = FIELD_SPEC
Api.simulatorResponse = SIM_RESPONSE

local function read_u16_le(buf, pos)
  local lo = tonumber(buf[pos]) or 0
  local hi = tonumber(buf[pos+1]) or 0
  return lo + hi * 256
end

function Api.parse(buf)
  if type(buf) ~= "table" then return nil end
  local parsed = {}
  local pos = 1
  for i = 1, 8 do
    parsed["servo_" .. i] = read_u16_le(buf, pos)
    pos = pos + 2
  end
  return parsed
end

function Api.buildWritePayload(data)
  local timeout = data and data.timeout
  if timeout ~= nil and type(timeout) ~= "number" then return nil end
  local id = tonumber(data and data.servo_id) or 0
  local action = tonumber(data and data.action) or 0
  local lo = action % 256
  local hi = math.floor(action / 256) % 256
  local p = { id, lo, hi }
  if timeout ~= nil then
    timeout = math.floor(math.max(500, math.min(30000, timeout)))
    p[4], p[5] = timeout % 256, math.floor(timeout / 256) % 256
  end
  return p
end

return Api
