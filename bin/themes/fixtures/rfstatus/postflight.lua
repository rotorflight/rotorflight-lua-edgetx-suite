local Theme = {}

Theme.layout = { cols = 2, rows = 3, padding = 2, bgcolor = WHITE }

Theme.boxes = {
  { col = 1, row = 1, type = "text", subtype = "stats", source = "voltage", stattype = "min", title = "MIN VOLTAGE", unit = "V", decimals = 1, titlepos = "bottom", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK },
  { col = 2, row = 1, type = "text", subtype = "stats", source = "voltage", stattype = "max", title = "MAX VOLTAGE", unit = "V", decimals = 1, titlepos = "bottom", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK },
  { col = 1, row = 2, type = "text", subtype = "stats", source = "current", stattype = "min", title = "MIN CURRENT", unit = "A", titlepos = "bottom", transform = "floor", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK },
  { col = 2, row = 2, type = "text", subtype = "stats", source = "current", stattype = "max", title = "MAX CURRENT", unit = "A", titlepos = "bottom", transform = "floor", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK },
  { col = 1, row = 3, type = "text", subtype = "stats", source = "mcu_temp", stattype = "max", title = "MAX T.MCU", unit = "°C", titlepos = "bottom", transform = "floor", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK },
  { col = 2, row = 3, type = "text", subtype = "stats", source = "esc_temp", stattype = "max", title = "MAX E.MCU", unit = "°C", titlepos = "bottom", transform = "floor", titlecolor = COLOR_THEME_DISABLED, textcolor = WHITE, bgcolor = BLACK }
}

return Theme