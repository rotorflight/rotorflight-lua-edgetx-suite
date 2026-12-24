-- Servo and mixer overrides that end by themselves: what the setup assistant and the setup pages agree on.
--
-- Firmware with rotorflight-firmware#541 takes a time in the override messages and lets go when it is over, so an override that
-- the radio stops renewing does not outlive it. Without that time an override stays until it is switched off or the flight
-- controller restarts. The API version does not tell the two apart: builds with 12.10 exist without it, and they take a mixer
-- or single-servo write with a time and ignore the time. So the firmware is asked, with an OFF that moves nothing:
--   191 and 193 with one byte of a time: refused where the length is checked, which came with the time itself;
--   196 with a whole time: refused where only the value is known.
-- Where an ON with its time is refused all the same, it is never acknowledged, and the page ends it.
local M = {
  MS = 3000,       -- how long an override holds
  MOST_MS = 9000,  -- and at most, on a slow link
  RENEW = 1 / 3,   -- the part of that after which it is renewed
  PROBES = {
    mixer_override = { payload = { 0, 197, 9, 0 }, refused = true },
    servo_override = { payload = { 0, 209, 7, 0 }, refused = true },
    servo_override_all = { payload = { 209, 7, 244, 1 }, refused = false },
  }
}

--- The time for a link whose answers take `seconds`, sixteen of them: four inputs are renewed one after the other, each in time
--- also where changed values go out between them and one answer is lost. Three seconds up to about 0.2 s for an answer.
function M.holdFor(seconds)
  return math.floor(math.max(M.MS, math.min(M.MOST_MS, seconds * 16000)))
end

--- Does the answer to a probe (`refused`: an error reply) say that the firmware knows the time?
function M.known(api, refused)
  return M.PROBES[api].refused == (refused == true)
end

return M
