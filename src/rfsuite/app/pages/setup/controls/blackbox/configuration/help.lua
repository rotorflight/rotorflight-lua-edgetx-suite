local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

return function(ctx)
  local Common = loadModule("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_blackbox") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  return {
    title = t(i18n, "help_title", "Blackbox Help"),
    message = table.concat({
      t(i18n, "help_device", "Logging device: The onboard flash chip, the SD card, or an external logger on a serial port that is set to Blackbox on Ports. Changing it, the rate or a debug value restarts the flight controller on Save."),
      t(i18n, "help_logging_mode", "Logging mode: Normal logs while armed with the BLACKBOX switch on, Armed while armed, Switch while the BLACKBOX switch is on."),
      t(i18n, "help_logging_rate", "Logging rate: An external device may need a lower one."),
      t(i18n, "help_disarm_grace_period", "Disarm grace period: Continues logging briefly after disarming, useful for crash data; 0 is off."),
      t(i18n, "help_initial_erase", "Initial erase: Free space ensured before recording starts, by erasing old logs; 0 is off."),
      t(i18n, "help_rolling_erase", "Rolling erase: Overwrites old logs when the storage is full."),
      t(i18n, "help_debug_mode", "Debug Mode: Which extra data is logged."),
      t(i18n, "help_debug_selection", "Debug Selection: Which axis is debugged, in some debug modes.")
    }, "\n")
  }
end
