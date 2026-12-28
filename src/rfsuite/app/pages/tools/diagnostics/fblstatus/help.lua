return function(ctx)
  local i18n = ctx and ctx.i18n or nil
  local message = i18n and i18n.t and i18n.t("app.pages.diagnostics_fblstatus.help_message")
    or "Read when the page opens and on Reload. A dash stands for what could not be read.\nDate: the flight controller's clock, which the suite sets from the radio's clock on connecting.\nTime: the same clock; also a dash where it has no time.\nArming Flags: OK where nothing blocks arming; otherwise all the reasons as one hex number.\nDataflash Free: room left for logs in the onboard flash; 0 B where there is none.\nReal-time Load: the largest share of its cycle that time-critical work took lately.\nCPU Load: how busy the processor is on average. The model does not arm while either load is above 75 %."

  return { message = message }
end
