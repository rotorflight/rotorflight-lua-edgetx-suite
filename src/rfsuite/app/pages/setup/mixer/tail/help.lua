return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_mixer") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local message = t(i18n, "help_tail", "Tail rotor type, direction, centre trim, gain and limits, where * on a variable-pitch tail holds the yaw input at centre so the trim can be set while watching the tail.")

  return {
    message = message .. "\n@i18n(app.save.identity_admission_help)@"
  }
end
