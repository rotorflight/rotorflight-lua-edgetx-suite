-- The chrome this theme's full screen views share.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/viewkit.lua.

if type(_G) == "table" and type(_G.__rfsuiteThemeGridViewkitModule) == "table" then
  return _G.__rfsuiteThemeGridViewkitModule
end

local K = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/viewkit.lua",
  _G.rfsuite.loadMode or "bt"))("grid")
if K.UD then _G.__rfsuiteThemeGridViewkitModule = K end
return K
