-- Units and choices follow Configurator setup_wizard/{heli,rates,adjust}.js.
local M = {}
function M.round(v) return math.floor(v + 0.5) end
function M.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end
function M.signed(v) if v >= 32768 then return v - 65536 end; return v end
function M.calibrated(rate, measured)
  if measured <= 0 then return nil end
  return (rate < 0 and -1 or 1) * M.round(M.clamp(math.abs(rate) * 9 / measured, 200, 2000))
end
function M.moved(peaks, excluded, minimum)
  local best, second, high = nil, 0, 0
  for i = 1, #peaks do
    if not excluded or not excluded[i] then
      local v = peaks[i]
      if v > high then second, high, best = high, v, i elseif v > second then second = v end
    end
  end
  if high < (minimum or 300) or high < second * 2 then return nil end
  return best
end
function M.switchRange(from, to)
  local half = math.abs(to - from) / 2
  local low, high = M.round((to - half) / 25) * 25, M.round((to + half) / 25) * 25
  if to > 1900 then high = 2100 end
  if to < 1100 then low = 900 end
  return M.clamp(low, 900, 2100), M.clamp(high, 900, 2100)
end
function M.step(v) return M.round((v - 1500) / 5) & 255 end
function M.u16(p, v)
  v = M.round(v) & 65535
  p[#p + 1], p[#p + 2] = v & 255, (v >> 8) & 255
end
function M.adjustPayload(slot, r)
  local p = { slot, r.adjFunction, r.enaChannel, M.step(r.enaRange.start), M.step(r.enaRange["end"]),
    r.adjChannel, M.step(r.adjRange1.start), M.step(r.adjRange1["end"]),
    M.step(r.adjRange2.start), M.step(r.adjRange2["end"]) }
  M.u16(p, r.adjMin); M.u16(p, r.adjMax); p[#p + 1] = r.adjStep
  return p
end
function M.mapped(fn, channel, lo, hi, minimum, maximum)
  return { adjFunction = fn, enaChannel = 255, enaRange = { start = 1500, ["end"] = 1500 },
    adjChannel = channel, adjRange1 = { start = M.clamp(M.round(lo/5)*5,875,2125),
      ["end"] = M.clamp(M.round(hi/5)*5,875,2125) },
    adjRange2 = { start = 1500, ["end"] = 1500 }, adjMin = minimum, adjMax = maximum, adjStep = 0 }
end
function M.gain(fn, channel, buttons)
  if not buttons then return M.mapped(fn, channel, 975, 2025, 50, 150) end
  local r = M.mapped(fn, channel, 1500, 1500, 25, 200)
  local base = fn == 83 and 1 or 3
  local function window(i)
    local v = 1500 + (20 + i * 10) * 5.12
    return { start = M.round((v - 25.6) / 5) * 5, ["end"] = M.round((v + 25.6) / 5) * 5 }
  end
  r.adjRange1, r.adjRange2, r.adjStep = window(base), window(base + 1), 5
  return r
end
function M.collective(t)
  if t.rates_type == 6 then return M.round(t.rcRates_4 * 1.25) / 10 end
  if t.rates_type == 4 then return M.round(math.max(t.rcRates_4, t.rates_4) * 2.5) / 10 end
end
-- Roll, pitch and yaw rate in degrees per second at full stick, then their expo in percent.
function M.rateValues(t)
  if t.rates_type == 6 then return t.rcRates_1 * 5, t.rcRates_2 * 5, t.rcRates_3 * 5, t.rcExpo_1, t.rcExpo_2, t.rcExpo_3 end
  if t.rates_type == 4 then
    -- A centre sensitivity above the maximum raises the full-stick rate, as for the collective.
    return math.max(t.rcRates_1, t.rates_1) * 10, math.max(t.rcRates_2, t.rates_2) * 10,
      math.max(t.rcRates_3, t.rates_3) * 10, t.rcExpo_1, t.rcExpo_2, t.rcExpo_3
  end
end
function M.setCollective(t, degrees)
  if t.rates_type == 6 then t.rcRates_4 = M.round(degrees * 8)
  elseif t.rates_type == 4 then
    t.rates_4 = M.round(degrees * 4); t.rcRates_4 = math.min(t.rcRates_4, t.rates_4)
  else return false end
  return true
end
function M.style(t, index, ratesType)
  local style = ({ {180,270,40,50}, {250,400,40,50}, {400,600,30,40} })[index]
  local collective = M.collective(t) or 12.5
  local before = t.rates_type
  t.rates_type = ratesType or 6
  for i = 1, 3 do
    local rate=style[i == 3 and 2 or 1]
    t["rcRates_" .. i] = M.round(t.rates_type == 6 and rate / 5 or rate * 0.075)
    t["rates_" .. i] = t.rates_type == 6 and 12 or M.round(rate / 10); t["rcExpo_" .. i] = style[i == 3 and 4 or 3]
  end
  -- A style sets the cyclic and the yaw. The collective keeps its expo and shape, and its values
  -- are written only where the rates type changes what they mean.
  if t.rates_type ~= before then
    if t.rates_type == 6 then t.rates_4 = 12 else t.rcRates_4 = M.round(collective * 4) end
    M.setCollective(t, collective)
  end
end
-- A servo's pulse band from its centre. Narrow runs 560-960 us around 760, wide 1120-1920 us around
-- 1520; the limit lies between the two, so a centre nudged to a band's edge stays in that band.
function M.narrowServo(mid) return mid <= 1040 end
function M.isAuxIndex(index)
  return type(index) == "number" and index >= 0 and index < 13
end
function M.modeRangeOf(ranges, id)
  for _, r in ipairs(ranges) do
    if r.id == id and M.isAuxIndex(r.auxChannelIndex) and r.range.start < r.range["end"] then return r end
  end
end
function M.rangeOf(ranges, fn)
  for i,r in ipairs(ranges) do
    -- AUTO is not a value channel; only the enable channel has an Always sentinel.
    if r.adjFunction==fn and M.isAuxIndex(r.adjChannel)
      and (r.enaChannel==255 or M.isAuxIndex(r.enaChannel)) then return r, i end
  end
end
function M.profileMode(ranges)
  local pid,rate=M.rangeOf(ranges,2),M.rangeOf(ranges,1)
  return not pid and 3 or rate and rate.adjChannel==pid.adjChannel and 1 or 2
end
function M.mappedValue(r,v)
  local width,span=r.adjRange1["end"]-r.adjRange1.start,r.adjMax-r.adjMin
  if width<=0 or span<=0 then return r.adjMin end
  local raw=((v-r.adjRange1.start)*span+width/2)/width
  local truncated=raw<0 and math.ceil(raw) or math.floor(raw)
  return M.clamp(r.adjMin+truncated,r.adjMin,r.adjMax)
end
function M.rateProfiles(ranges, active, count)
  local r=M.rangeOf(ranges,1)
  local ids={}
  if M.profileMode(ranges)==1 and r then
    for i=math.max(1,r.adjMin),math.min(count,r.adjMax) do ids[#ids+1]=i-1 end
  end
  if #ids==0 then ids[1]=active end
  return ids
end
function M.matchStyle(t, ratesType)
  if not t or t.rates_type ~= ratesType then return nil end
  for s=1,3 do
    local probe={}; for k,v in pairs(t) do probe[k]=v end
    M.style(probe,s,ratesType)
    local match=true
    for a=1,3 do
      for _,k in ipairs({"rcRates_","rates_","rcExpo_"}) do
        if t[k..a] ~= probe[k..a] then match=false end
      end
    end
    if match then return s end
  end
end
return M
