return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_governor") or function(_, k) return k end
  local i18n = ctx and ctx.i18n

  local parts = {
    t(i18n, "help_curves_p1"),
    t(i18n, "help_curves_p2")
  }

  return {
    title = t(i18n, "help_curves_title"),
    message = table.concat(parts, "\n")
  }
end
