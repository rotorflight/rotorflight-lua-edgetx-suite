-- EdgeTX MSP API: BATTERY_STATE
-- What the flight controller measures of the pack now, beside BATTERY_CONFIG, which is what is set.

local Api = {
  command = 130, -- MSP_BATTERY_STATE
  simulatorResponse = {
    0,       -- state: 0 ok, 1 warning, 2 critical, 3 no battery, 4 not counted yet
    6,       -- cell count in use
    136, 19, -- capacity (mAh)
    0, 0,    -- capacity used (mAh)
    236, 9,  -- voltage (10 mV)
    0, 0,    -- current (10 mA)
    100,     -- charge level (%)
    0,       -- battery profile (from MSP API 12.09)
  },
}

function Api.parse(buf)
  if type(buf) ~= "table" or #buf < 11 then return nil end
  return {
    state = buf[1],
    cellCount = buf[2],
    capacity = buf[3] | (buf[4] << 8),
    capacityUsed = buf[5] | (buf[6] << 8),
    voltage = (buf[7] | (buf[8] << 8)) / 100,
    current = (buf[9] | (buf[10] << 8)) / 100,
    chargeLevel = buf[11],
    batteryProfile = buf[12], -- nil before MSP API 12.09
  }
end

return Api
