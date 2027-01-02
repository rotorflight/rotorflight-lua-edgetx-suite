return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("flight_tuning_rates_advanced_cyclic_behaviour") or function(_, k) return k end
  local i18n = ctx.i18n

  return {
    title = t(i18n, "help_title"),
    message = t(i18n, "help_intro")
  }
end
