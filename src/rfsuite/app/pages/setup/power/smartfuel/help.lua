return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.setup_power_smartfuel.help_message")
    or "How the remaining fuel of the pack is estimated, by the flight controller or by the radio, from voltage, current or both; each setting's ? explains it."

  return {
    message = message
  }
end
