-- How many cells the flight pack has, for the dashboard (widgets/dashboard/runtime.lua) and for the
-- tool (ui/home.lua), which both hand the count to lib/audio.lua: the low-voltage alert's line and the
-- *Pack Not Full* verdict are the pack voltage divided by it.
--
-- Four sources, the best first:
--
--   "sensor"   the cell count sensor, which is the flight controller's own count, unless no cell can have
--              the voltage it leaves (`possible`, and `resolve` for a count of one);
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
-- The counts the flight controller detects, but for one cell, which it takes for no pack above the highest
-- cell voltage. And the voltage a cell charged above the highest cell voltage
-- may still have: at most so far above it, and never above what a high-voltage cell (4.35 V) reads on a
-- meter that is a little off. These two alone bound what `M.unclear` takes for a charged pack.
local DETECTED_COUNTS = { 2, 3, 4, 5, 6, 7, 8, 10, 12 }
local OVERCHARGE_VOLTS, OVERCHARGED_CELL_VOLTS = 0.20, 4.40
-- How far the flight controller lets the voltage move while it takes it for steady (its
-- VBAT_STABLE_MAX_DELTA), and what a pack at rest does not gain: one that has is another pack.
local SETTLED_CENTIVOLTS, OTHER_PACK_VOLTS = 20, 0.5
-- No pack for this long is a pack taken off, in hundredths of a second: the voltage reads nothing for a moment
-- at times.
local PACK_OFF_TICKS = 200
-- A count has to stand this long before it is told: a new pack's voltage and count do not arrive in one moment.
local COUNT_STANDS_TICKS = 200
-- The cell count sensor reads nothing for a moment at times. Up to this long after the last count it gave for this
-- pack, that says nothing about the pack (`silentForAMoment`).
local SENSOR_SILENT_TICKS = 200
-- The highest count that a pack with a count the flight controller does not know is never taken for when full.
local BELIEVED_CELLS_MAX = 8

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

M.cellVolts = cellVolts

--- Whether the cell count sensor, which reads nothing on this pass, may only be silent for a moment. `resolve`
--- keeps the count then and asks nobody else for it, and `countNow` keeps the line it is about to tell.
local function silentForAMoment(session)
  local at = session.cellsSensedAt
  return at ~= nil and getTime() - at < SENSOR_SILENT_TICKS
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

local function centivolts(volts) return math.floor(volts * 100 + 0.5) end

--- Whether the count the flight controller took is in doubt: the voltage is a little above the range of a
--- lower count, and the pack is a part-used one of `cells` cells or a full one of fewer, charged above the
--- highest cell voltage: 26.1 V is 7S at 3.73 V per cell and 6S at 4.35 V.
---
--- Not whether two of the flight controller's ranges hold the voltage: with the default 3.30 to 4.30 V they
--- do for every charged 6S (25.2 V is 7S at 3.60 V too). For the same reason a count too low for a nearly
--- empty pack stays unnoticed: it reads as a full pack with fewer cells.
function M.unclear(cells, voltage, config)
  local max = cellVolts(config and config.vbatmaxcellvoltage, nil)
  if not max then return false end
  local pack, top = centivolts(voltage), centivolts(max)
  local over = centivolts(math.min(max + OVERCHARGE_VOLTS, OVERCHARGED_CELL_VOLTS))
  for i = 1, #DETECTED_COUNTS do
    local n = DETECTED_COUNTS[i]
    if n >= cells then break end
    -- The pack may have settled into the lower count's range since it was counted.
    if pack > n * top - SETTLED_CENTIVOLTS and pack <= n * over then return true end
  end
  return false
end

--- Whether the pilot is to be told now that the count is unclear (widgets/dashboard/cells_notice.lua).
--
-- The doubt is taken once per connection, on the reading and count *Pack Not Full* was judged on
-- (`memo.packVoltage`, `memo.packCells` of lib/audio.lua): never a guessed count, and nothing where the
-- craft was armed first. A count read without doubt before is believed (`memo.cellsClear`), on the same flight
-- controller and highest cell voltage: a flown 8S reads like a full 7S when the link comes back after the
-- landing. Not 10 and 12, which a full 9S and 11S read as without any doubt showing. It is over for the
-- connection once the craft is armed, a count is configured, or the pack is another one. Without an arm state
-- nothing is said, since nothing would end it in the air.
function M.unclearNow(state, memo)
  -- Not one that the instruction limit stopped in front of its last step: it is judged again, on another reading.
  local judged = memo and memo.packJudged and memo.packVoltage
  if not judged or memo.cellsUnclear == false then return false end
  local session = _G.rfsuite and _G.rfsuite.session or nil
  local config = session and (session.batteryConfig or session.battery_config) or nil
  local volts, cells = tonumber(state.voltage) or 0, memo.packCells
  local automatic = (tonumber(config and config.batteryCellCount) or 0) <= 0
  if memo.cellsUnclear == nil then
    local clear = cells <= BELIEVED_CELLS_MAX and string.format("%d/%s/%s", cells,
      tostring(config and config.vbatmaxcellvoltage), tostring(session and session.mcu_id)) or nil
    memo.cellsUnclear = automatic and (clear == nil or clear ~= memo.cellsClear) and M.unclear(cells, judged, config)
    if automatic and not memo.cellsUnclear then memo.cellsClear = clear end
    local Log = memo.cellsUnclear and _G.rfsuite.Log
    if Log and Log.emitf then
      Log.emitf("rfsuite.tasks.battery", "info", "cell count unclear: %d cells detected at %.2f V", cells, judged)
    end
  end
  memo.packOffAt = volts <= 2 * NO_PACK_VOLTS and (memo.packOffAt or getTime()) or nil
  if state.armed == true or not automatic or state.batteryCellCount ~= cells or volts >= judged + OTHER_PACK_VOLTS
      or memo.packOffAt and getTime() - memo.packOffAt >= PACK_OFF_TICKS then
    memo.cellsUnclear = false
  end
  return memo.cellsUnclear and state.armedSeen == true and state.mainPowerLost ~= true
end

--- The count to tell the pilot now (widgets/dashboard/cells_notice.lua), or nil: a table with `cells`,
--- `estimated`, and `till`, the end of its time, which the line sets as it is drawn. The same table as long as the
--- count is the same. `sensed` is the cell count sensor's reading of this pass, or nil.
--
-- With an automatic count only, once per pack, so that the pilot sees a wrong one: a pack is another one after
-- two seconds without a pack voltage, since with a backup supply the link stays up over the change. Arming ends it
-- for the pack, and so does a craft armed on this link before anything was told (`session.armedOnLink`). Not before
-- the start-up is through, which lib/audio.lua notes (`memo.packJudged`, and `memo.packGuessed` for an estimate),
-- nor while an estimate is a stopgap: it stays only where the flight controller has said one cell, by its sensor
-- or in its answer, for a pack that is estimated the same or one off, as the two voltages differ a little
-- (`session.boardCellsWanted` is the answer's).
-- The first and the last reading of the count have to be two seconds apart (`from`, `seen`). A pass on which the sensor
-- is silent for a moment does not end that, and is no reading either: the count held then can be the last pack's.
-- Where the count is in doubt, the notice above says so instead, but that is judged once per connection only.
function M.countNow(state, memo, sensed)
  if not memo then return nil end
  if state.armed == true then
    memo.countLine, memo.countOffAt, memo.countOtherPack = false, nil, nil
    return nil
  end
  local session = _G.rfsuite and _G.rfsuite.session or nil
  local config = session and (session.batteryConfig or session.battery_config) or nil
  local now = getTime()
  if not packThere(tonumber(state.voltage) or 0, config) then
    memo.countOffAt = memo.countOffAt or now
    if now - memo.countOffAt >= PACK_OFF_TICKS then memo.countLine, memo.countOtherPack = nil, true end
  else
    memo.countOffAt = nil
    local configured = tonumber(config and config.batteryCellCount)
    if configured and configured > 0 then
      -- Until the start-up is through this can still be the configuration of the last link.
      if memo.packJudged then memo.countLine = false end
    elseif session and session.armedOnLink and not memo.countOtherPack then
      memo.countLine = false
    elseif configured and memo.countLine ~= false then
      local cells, source = tonumber(state.batteryCellCount) or 0, state.batteryCellSource
      sensed = tonumber(sensed) or 0
      local known
      if source == "voltage" then
        local answered = tonumber(session.boardCellsWanted)
        known = (memo.packJudged or memo.packGuessed)
          and (sensed == 1 or answered ~= nil and math.abs(M.guess(answered, config) - cells) <= 1)
      else
        known = memo.packJudged and (source == "board" or sensed > 0)
      end
      local line, estimated = memo.countLine, source == "voltage"
      local same = line and line.cells == cells and line.estimated == estimated
      if known and same then
        line.seen = now
      elseif known and cells > 0 then
        line = { cells = cells, estimated = estimated, from = now, seen = now }
        memo.countLine = line
        local Log = _G.rfsuite.Log
        if Log and Log.emitf then
          Log.emitf("rfsuite.tasks.battery", "debug", "cell count to tell: %d%s", cells, estimated and ", estimated" or "")
        end
      end
      if line and memo.cellsUnclear then
        line.till = now
      elseif line and not line.till and not known and not (same and sensed <= 0 and silentForAMoment(session)) then
        -- Not told yet, and what it came from is gone: the last pack's.
        memo.countLine = nil
      end
    end
  end
  local line = memo.countLine
  if not line or line.seen - line.from < COUNT_STANDS_TICKS or line.till and now >= line.till
      or state.armedSeen ~= true or state.mainPowerLost == true then
    return nil
  end
  return line
end

-- Notes when the sensor gave a count (`silentForAMoment`), but not one without a pack: that is still the last pack's.
local function noteSensed(session, there)
  session.cellsSensedAt = there and getTime() or nil
end

--- Whether a pack of `cells` cells can have this voltage at all. A count that fails here is another pack's: the
--- count and the voltage do not arrive in one moment.
local function possible(cells, voltage, config)
  return voltage <= cells * math.max(CELL_MAX_VOLTS, cellVolts(config and config.vbatmaxcellvoltage, 0)) + 0.001
end

--- The count to use now, and its source.
--
-- `sensed` and `voltage` are this pass's readings or nil, `held` and `source` what the last call gave.
-- A count held already is kept while the voltage still fits it. In flight the flight controller's count
-- is kept whatever the voltage does: it does not count again before the disarm either.
--
-- One cell from the sensor is a count only at the voltage of one cell. The flight controller reports it as well
-- where no count's range holds the voltage: a 14S, or a 12S at 4.35 V, which would be a cell of 52.2 V, and an
-- alert for one cell never comes. There the count is estimated. Without a pack voltage it says nothing, and in
-- flight it does not replace a higher count while the voltage reads that of one cell or none for a moment.
--
-- `unsure`: true where the arm sensor says disarmed and is not believed yet, false where its reading was taken, nil without
-- one. Nothing is given up on an unsure pass, but where the craft is not known to be armed a pack that is off on it is
-- remembered until a reading is taken: taken off if the craft is disarmed then, a gap in flight if not.
function M.resolve(sensed, voltage, held, source, armed, unsure)
  local session = _G.rfsuite and _G.rfsuite.session or nil
  local config = session and (session.batteryConfig or session.battery_config) or nil
  sensed = type(sensed) == "number" and sensed > 0 and math.floor(sensed + 0.5) or nil
  local measured = type(voltage) == "number"
  local there = not measured or packThere(voltage, config)
  local off = not there
  if unsure then
    if off and not armed and session then session.packOffUnsure = true end
    armed = true
  elseif unsure == false and session and session.packOffUnsure then
    off = true
  end
  if off and not armed and session then
    -- The pack is off, and the next one may have another count. Also where the sensor still gives the last one's.
    -- First, as a pass can be stopped behind it: an answer still out is that pack's (tasks/events/pack_cells_read.lua).
    session.packOffSeen = (session.packOffSeen or 0) + 1
    session.cellsSensedAt = nil
    session.boardCells = nil
    session.boardCellsWanted = nil
  end
  if session and unsure == false then session.packOffUnsure = nil end -- last, as the pass can be stopped before
  if sensed and sensed ~= 1 and (not measured or possible(sensed, voltage, config)) then
    if session then
      session.boardCellsWanted = nil
      noteSensed(session, there)
    end
    return sensed, "sensor"
  end
  if not measured then return held, source end

  if sensed == 1 then
    if session then noteSensed(session, there) end
    if voltage <= 2 * NO_PACK_VOLTS then
      if not there or armed and (tonumber(held) or 0) > 1 then return held, source end
      if session then session.boardCellsWanted = nil end
      return 1, "sensor"
    end
    -- Counted anew since the sensor gave the count held, so that one is the last pack's.
    if source == "sensor" then held = nil end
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
  -- there is no line to alert at either, and that read is asked again by itself. Nor where the sensor has said
  -- what the flight controller counts, or is silent for a moment only.
  if session then
    if sensed then session.boardCellsWanted = nil
    elseif configured and there and not silentForAMoment(session) then session.boardCellsWanted = session.boardCellsWanted or true end
  end
  held = tonumber(held)
  if held and held > 0 then
    local perCell = voltage / held
    -- A count of another pack shows as a cell voltage no cell has.
    if perCell >= CELL_MIN_VOLTS and perCell <= CELL_MAX_VOLTS then
      -- The count the sensor gave stays the sensor's while it is silent, for a moment or for good: with no end to
      -- that, since the flight controller's own count, asked for after the moment, replaces it.
      return held, source == "sensor" and source or "voltage"
    end
  end
  return guess, "voltage"
end

return M
