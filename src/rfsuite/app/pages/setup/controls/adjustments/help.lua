return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_adjustments") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local help_p1 = t(i18n, "help_p1", "Configure adjustment function ranges and channels; Save writes every changed range, or none while a changed one in use needs a channel.")
  local help_p2 = t(i18n, "help_p2", "Set: takes the channel as the flight controller gets it, 50 us either side, as the range, after asking. While it shows --, there is no value and Set is off.")

  return {
    title = t(i18n, "help_title", "Adjustments Help"),
    message = help_p1 .. "\n" .. help_p2
  }
end
