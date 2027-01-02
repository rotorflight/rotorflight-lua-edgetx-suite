return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.developer_msp_experiments.help_message")
    or "Shows the flight controller's experimental MSP bytes. Changes made here are not sent."

  return { message = message }
end
