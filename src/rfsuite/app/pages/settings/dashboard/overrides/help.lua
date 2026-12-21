return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.settings_dashboard_overrides.help_message")
    or "Every model the card holds settings for, connected or not; tap one to set its own theme and theme settings, which only that model uses."

  return { message = message }
end
