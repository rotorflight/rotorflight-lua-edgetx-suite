-- This theme's telemetry view, opened by a tap on a value tile.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/telemview.lua.

return assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/telemview.lua",
  _G.rfsuite.loadMode or "bt"))("grid")
