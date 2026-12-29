-- This theme's status view, opened by a tap on the governor row or the status row.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/statusview.lua.

return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/statusview.lua",
  _G.rfsuite.loadMode or "bt"))("urban")
