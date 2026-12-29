-- The chrome this theme's full screen views share.
-- Deck, Grid and Urban draw it alike, so it stands once, in theme_views/viewkit.lua.

if type(_G) == "table" and type(_G.__rfsuiteThemeUrbanViewkitModule) == "table" then
  return _G.__rfsuiteThemeUrbanViewkitModule
end

local K = assert(loadScript(_G.rfsuite.paths.core .. "/widgets/dashboard/theme_views/viewkit.lua",
  _G.rfsuite.loadMode or "bt"))("urban")
if K.UD then _G.__rfsuiteThemeUrbanViewkitModule = K end
return K
