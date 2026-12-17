return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.setup_power_alerts.help_message")
    or "A flight timer callout and a BEC or receiver voltage alert, kept on the radio for each flight controller."

  return {
    message = message
  }
end