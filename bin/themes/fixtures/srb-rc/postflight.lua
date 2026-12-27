local Theme = {}

Theme.layout = { cols = 3, rows = 3, padding = 1, showstats = false, bgcolor = WHITE }

Theme.boxes = {
  { col = 1, row = 1, colspan = 1, rowspan = 1, type = "time", subtype = "flight", title = "FLIGHT TIME", titlepos = "top", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 1, row = 2, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "smartfuel", stattype = "min", title = "FUEL REMAIN", titlepos = "top", unit = "%", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 1, row = 3, colspan = 1, rowspan = 1, type = "time", subtype = "count", title = "FLIGHTS", titlepos = "top", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  { col = 2, row = 1, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "current", stattype = "max", title = "MAX CURRENT", titlepos = "top", unit = "A", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 2, row = 2, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "esc_temp", stattype = "max", title = "MAX ESC TEMP", titlepos = "top", unit = "°C", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 2, row = 3, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "link", stattype = "min", title = "MIN LINK", titlepos = "top", unit = "%", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },

  { col = 3, row = 1, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "current", stattype = "consumed", title = "CONSUMED", titlepos = "top", unit = "mAh", transform = "floor", titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 3, row = 2, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "voltage", stattype = "last", title = "ENDING VOLTAGE", titlepos = "top", unit = "V", decimals = 2, titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK },
  { col = 3, row = 3, colspan = 1, rowspan = 1, type = "text", subtype = "stats", source = "voltage", stattype = "lastcell", title = "V/CELL", titlepos = "top", unit = "V", decimals = 2, titlefont = SMLSIZE, font = DBLSIZE, textcolor = WHITE, titlecolor = WHITE, bgcolor = BLACK }
}

return Theme
