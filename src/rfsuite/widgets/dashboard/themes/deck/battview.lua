-- This theme's battery view, opened by a tap on the charge card or the battery strip.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/battview.lua.

return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/battview.lua",
  _G.rfsuite.loadMode or "bt"))("deck")
