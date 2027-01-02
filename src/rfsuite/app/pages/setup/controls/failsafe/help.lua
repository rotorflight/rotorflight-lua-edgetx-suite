return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_failsafe") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local help_p1 = t(i18n, "help_p1", "How each channel behaves when the RC signal is lost; the ? above each column explains that setting.")

  return {
    title = t(i18n, "help_title", "Failsafe Help"),
    message = help_p1
  }
end
