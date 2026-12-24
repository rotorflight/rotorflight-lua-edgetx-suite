-- How many cells the flight pack has, for the dashboard (widgets/dashboard/runtime.lua) and for the
-- tool (ui/home.lua), which both hand the count to lib/audio.lua: the low-voltage alert's line and the
-- *Pack Not Full* verdict are the pack voltage divided by it.
--
-- Four sources, the best first:
--
--   "sensor"   the cell count sensor, which is the flight controller's own count;
--   "config"   the count configured on the flight controller, which it uses for any pack;
--   "board"    the same count as the sensor's, read over MSP (tasks/events/pack_cells_read.lua) where
--              the flight controller detects the cells itself and the model has no such sensor;
--   "voltage"  the pack voltage divided by the highest cell voltage. That is right for a charged pack
--              only: a 6S pack at 3.90 V per cell comes out as 5, and an alert at 3.50 V per cell then
--              comes at 2.92 V. So it is a stopgap, and `session.boardCellsWanted` asks for the read.
local M = {}

-- The flight controller's `vbatnotpresentcellvoltage` at its default. It takes a voltage for a pack from
-- here up to its highest cell voltage and again above twice this; the 5 V of USB in between are none.
local NO_PACK_VOLTS = 3.0
-- Outside these a count belongs to another pack: no cell has such a voltage.
local CELL_MIN_VOLTS, CELL_MAX_VOLTS = 2.5, 4.5

-- Volts from any encoding the battery configuration is kept in: volts (4.2), decivolts (42),
-- centivolts (420), millivolts (4200).
local function cellVolts(value, fallback)
  local v = tonumber(value)
  if type(v) ~= "number" or v <= 0 then return fallback end
  if v >= 1000 then return v / 1000 end
  if v >= 100 then return v / 100 end
  if v > 10 then return v / 10 end
  return v
end

--- The count a pack voltage suggests, 0 below half a cell: that is no 1S pack but no pack.
function M.guess(voltage, config)
  return math.floor(voltage / cellVolts(config and config.vbatmaxcellvoltage, 4.2) + 0.5)
end

local function packThere(voltage, config)
  return voltage > 2 * NO_PACK_VOLTS
    or voltage >= NO_PACK_VOLTS and voltage <= cellVolts(config and config.vbatmaxcellvoltage, 4.2)
end

--- Whether the flight controller's count can be used for this voltage. It counts 1 where no count's
--- range holds the voltage (a 12S pack charged above its highest cell voltage), and a line for one cell
--- would never be reached. So a count under the guess for the same voltage is refused, and one no cell
--- has the voltage for: an empty 2S pack is 1 for both. One far too
--- high is the last pack's: of the few volts a backup supply leaves on the meter, or of a pack changed
--- while nothing here ran.
function M.plausible(cells, voltage, config)
  return cells > 0 and cells >= M.guess(voltage, config)
    and voltage >= cells * CELL_MIN_VOLTS and voltage <= cells * CELL_MAX_VOLTS
end

--- The count to use now, and its source.
--
-- `sensed` and `voltage` are this pass's readings or nil, `held` and `source` what the last call gave.
-- A count held already is kept while the voltage still fits it. In flight the flight controller's count
-- is kept whatever the voltage does: it does not count again before the disarm either.
function M.resolve(sensed, voltage, held, source, armed)
  local session = _G.rfsuite and _G.rfsuite.session or nil
  if type(sensed) == "number" and sensed > 0 then
    if session then session.boardCellsWanted = nil end
    return math.floor(sensed + 0.5), "sensor"
  end
  if type(voltage) ~= "number" then return held, source end

  local config = session and (session.batteryConfig or session.battery_config) or nil
  local there = packThere(voltage, config)
  if not there and not armed and session then
    -- The pack is off, and the next one may have another count.
    session.boardCells = nil
    session.boardCellsWanted = nil
  end
  if voltage <= 0 then return held, source end

  local configured = tonumber(config and config.batteryCellCount)
  if configured and configured > 0 then
    session.boardCellsWanted = nil
    return math.floor(configured + 0.5), "config"
  end

  local board = session and session.boardCells
  if board then
    if armed or M.plausible(board, voltage, config) then return board, "board" end
    session.boardCells = nil
  end

  local guess = M.guess(voltage, config)
  if guess <= 0 then return held, source end
  -- Only where the flight controller is known to detect the cells itself: without its configuration
  -- there is no line to alert at either, and that read is asked again by itself.
  if configured and session and there then session.boardCellsWanted = true end
  held = tonumber(held)
  if held and held > 0 then
    local perCell = voltage / held
    -- A count of another pack shows as a cell voltage no cell has.
    if perCell >= CELL_MIN_VOLTS and perCell <= CELL_MAX_VOLTS then
      -- The sensor reads nothing for a moment at times; the count it gave stays the sensor's.
      return held, source == "sensor" and source or "voltage"
    end
  end
  return guess, "voltage"
end

return M
