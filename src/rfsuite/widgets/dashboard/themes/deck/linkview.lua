-- This theme's link view, opened by a tap on the header's link cluster or by its switch.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/linkview.lua.

return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/linkview.lua",
  _G.rfsuite.loadMode or "bt"))("deck")
