-- This theme's own menu, opened by a tap on the profile row of the status panel.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/toolsview.lua.

return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/toolsview.lua",
  _G.rfsuite.loadMode or "bt"))("urban")
