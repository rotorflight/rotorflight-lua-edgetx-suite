return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_governor") or function(_, k) return k end
  local i18n = ctx and ctx.i18n

  return {
    title = t(i18n, "help_time_title"),
    message = t(i18n, "help_time_message")
  }
end
