return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_esc_motors") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  local help_p1 = t(i18n, "help_p1_rpm", "Configure motor RPM sensor sources, gear ratios, and pole counts.")

  return {
    title = t(i18n, "help_title_rpm", "RPM Help"),
    message = help_p1
  }
end
