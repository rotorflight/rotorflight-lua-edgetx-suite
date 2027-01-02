return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("flight_tuning_rates") or function(_, k) return k end
  local i18n = ctx and ctx.i18n

  return {
    title = t(i18n, "rate_table"),
    message = t(i18n, "table_help_p1")
  }
end
