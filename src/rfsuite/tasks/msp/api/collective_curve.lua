-- EdgeTX MSP API: MSP2_GET_COLLECTIVE_CURVE / MSP2_SET_COLLECTIVE_CURVE
-- The collective curve of the active rate profile (firmware pg/rates.h
-- collective_curve): nine S8 points, -100..100 %, evenly spaced from full negative
-- to full positive stick, both ways. The firmware refuses a write of any other
-- length; a firmware without the message answers the read with an error reply.
local Api = {
  command = 0x5F18,
  writeCommand = 0x5F19,
  POINT_COUNT = 9,
  -- Firmware default, a straight line: -100, -75, -50, -25, 0, 25, 50, 75, 100.
  simulatorResponse = { 156, 181, 206, 231, 0, 25, 50, 75, 100 }
}

-- A list of nine points. A reply of another length is not decoded: the page
-- writes back what it read.
function Api.parse(buf)
  if type(buf) ~= "table" or #buf ~= Api.POINT_COUNT then return nil end
  local curve = {}
  for i = 1, Api.POINT_COUNT do
    local value = (tonumber(buf[i]) or 0) & 0xFF
    if value >= 0x80 then value = value - 0x100 end
    curve[i] = value
  end
  return curve
end

function Api.buildWritePayload(curve)
  local payload = {}
  for i = 1, Api.POINT_COUNT do
    payload[i] = math.floor(tonumber(curve[i]) or 0) & 0xFF
  end
  return payload
end

return Api
