-- Manifest for ondisarm tasks (ordered)
--
-- flight_log runs FIRST on purpose. The runner takes the first task in this list that has not
-- finished and stays on it until it reports complete or gives up, and the two tasks behind it put a
-- request on the MSP queue -- so a flight controller that stops answering holds the sequence
-- here for DEFAULT_TASK_TIMEOUT_SECONDS and its retries. `session.flightlog` is dropped the
-- moment the link goes down with the craft disarmed (tasks/events/runtime.lua, publishConnected),
-- so a pilot who unplugs the pack shortly after disarming would lose the record while it waited
-- its turn.
-- This task needs nothing but session memory and writes the card immediately.
--
-- The record of the flight that has just ended is closed before any of them: the event runtime does
-- that itself in the call that sees the disarm, and starts this list in the next one, so the flight
-- log reads a finished flight in `last` (tasks/events/runtime.lua).
--
-- tune_history runs LAST, and only marks the flight's Tune Advisor numbers as owed: it reports
-- itself complete in the call that marks them, so it never holds the sequence either. The
-- capture itself -- three paced reads, the save, the clear -- is driven by the event runtime
-- from five seconds after the disarm, after the reads above have had the link to themselves
-- (tasks/events/tune_capture.lua says why it cannot be a task that waits here).
--
-- flight_log is marked `ownPass`: its first call loads its modules and writes the card, and the
-- runner reports that call (runner.passTaken), so the dashboard leaves its telemetry read for the
-- next call. The two together, with the reactive sweep after them, came to the instruction limit a
-- widget call is stopped at.
return {
  { name = "flight_log", context = "widget", ownPass = true },
  { name = "flight_stats", context = "widget" },
  { name = "dataflash_summary", context = "widget" },
  { name = "tune_history", context = "widget" },
}
