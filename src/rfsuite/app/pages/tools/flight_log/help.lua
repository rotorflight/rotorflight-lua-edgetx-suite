-- Key and fallback are both written out as literals in every call below. Their precompiler
-- rewrites a translated call only in that shape, and a fallback handed in through a variable
-- would stay English in every language with nothing anywhere reporting it.
return function(ctx)
  local Common = _G.rfsuite.require("app/pages/settings/common.lua")
  local t = Common and Common.pageT("tools_flight_log") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  -- One sentence for the page: every switch and number on it carries its own ? with the specifics.
  local message = t(i18n, "help_message",
    "Lists the flights logged on the card, their totals per model and the battery registry; every switch and number has its own ?.")

  return {
    title = t(i18n, "help_title", "Flight Log Help"),
    message = message
  }
end
