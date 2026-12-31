-- EdgeTX's layout "App mode" (since 2.11.0): one widget over the whole screen, and over its top left corner EdgeTX's own
-- menu button until the widget is in full screen (ViewMain::updateTopbarVisibility and HeaderIcon in
-- radio/src/gui/colorlcd). Lua is not told of the button, so its size is EdgeTX's mask_topleft.png of each screen.
local M = {}

--- The width the button takes from a widget's top left corner, 0 where there is none. Asked while the widget is built;
--- a surface drawn in full screen has no button and does not ask.
function M.buttonWidth()
  if type(lvgl) ~= "table" or type(lvgl.isAppMode) ~= "function" or not lvgl.isAppMode() then return 0 end
  return (LCD_W or 480) >= 800 and 62 or 45
end

return M
