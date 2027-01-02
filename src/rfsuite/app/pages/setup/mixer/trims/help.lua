return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_mixer") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local message = t(i18n, "help_trims", "Swashplate and tail trims for linkages that cannot be adjusted, where * holds the servos at centre and sends every change live until Save stores it.")

  return {
    message = message .. "\n@i18n(app.save.identity_admission_help)@"
  }
end
