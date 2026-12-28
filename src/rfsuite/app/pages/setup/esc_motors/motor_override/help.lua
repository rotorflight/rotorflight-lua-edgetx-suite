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
  local t = Common and Common.pageT("setup_esc_motors") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  -- One literal, not a concatenation: the precompiler reads the fallback out of the call, and a
  -- `..` chain is not a string it can take. Left joined up, this sheet shipped English into a
  -- German install even though its key is translated (#284).
  local help_p1 = t(i18n, "help_p1_motor_override", "Enable motor override: drives one motor directly, blades off, to check its direction or to teach an ESC its throttle range; not possible while armed. Switching off or leaving the page stops the motor.")
  -- Here and not behind a `?` of each row: the radio's own window, which that opens, stops the tool, and with it the motor.
  local help_motor = t(i18n, "help_motor_override_motor", "Motor: the motor the override drives. Choose it before switching the override on; it stays the same until the override is off.")
  local help_throttle = t(i18n, "help_motor_override_throttle", "Throttle: sets the throttle output of the selected motor, in percent of full throttle. The motor turns as soon as it leaves zero; 0 % stops it. If a window of the radio interrupts the page for about a second, or no answer comes for two seconds, it goes back to 0 %, and the motor starts only when you turn it up again.")

  return {
    title = t(i18n, "help_title_motor_override", "Motor Override Help"),
    message = help_motor .. "\n" .. help_p1 .. "\n" .. help_throttle .. "\n@i18n(app.save.identity_admission_help)@"
  }
end
