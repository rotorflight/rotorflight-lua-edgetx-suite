-- EdgeTX's layout "App mode" (since 2.11.0): one widget over the whole screen, and over its top left corner EdgeTX's own
-- menu button until the widget is in full screen (ViewMain::updateTopbarVisibility and HeaderIcon in
-- radio/src/gui/colorlcd). Lua is not told of the button, so its size is that of the picture EdgeTX draws it from
-- (ICON_TOPLEFT_BG) in radio/src/bitmaps: 45 x 45 in 480x272, which a 480x320 radio as the TX15 uses as well, and 62 x 62
-- in 800x480 (45 x 1.375, rounded). 2.12.6 calls it mask_topleft.png, EdgeTX's main branch mask_ui_bg_topbar_left.png.
local M = {}

--- The width the button takes from a widget's top left corner, 0 where there is none. Asked while the widget is built;
--- a surface drawn in full screen has no button and does not ask.
function M.buttonWidth()
  if type(lvgl) ~= "table" or type(lvgl.isAppMode) ~= "function" or not lvgl.isAppMode() then return 0 end
  return (LCD_W or 480) >= 800 and 62 or 45
end

return M
