return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_servos") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local message = t(i18n, "help_bus", "Centre, travel, speed and direction of one bus servo output, where * holds the servos so Center can be set live; the other settings are locked meanwhile.")

  return {
    message = message .. "\n@i18n(app.save.identity_admission_help)@"
  }
end
