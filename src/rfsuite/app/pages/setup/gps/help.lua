return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.setup_gps.help_message")
    or "Where the flight controller takes its GPS data from, and how it sets the receiver up; each setting's ? explains it."

  return {
    message = message
  }
end
