return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("flight_tuning_tune_advisor") or function(_, _, fb) return fb end
  local i18n = ctx and ctx.i18n

  return {
    title = t(i18n, "help_title", "Tune Advisor"),
    message = t(i18n, "help_message")
  }
end
