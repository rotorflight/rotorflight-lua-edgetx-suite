-- The port of the shipped RF Status to what the suite hands a theme, as a pilot's own theme.
local init = {
  name = "RF Status",
  preflight = "preflight.lua",
  inflight = "inflight.lua",
  postflight = "postflight.lua",
  configure = "configure.lua",
  contract = 1,
  standalone = false,
  -- A host that knows this key draws this theme at the full screen size instead of the quick
  -- menu; one that does not know it ignores the key.
  fullscreen = "theme",
  pages = {
    { id = "look", title = "Look", icon = "icons/look.png" },
    { id = "preflight", title = "Before flight", icon = "icons/preflight.png" },
    { id = "inflight", title = "In flight", icon = "icons/inflight.png" },
    { id = "postflight", title = "Statistics", icon = "icons/postflight.png" },
    { id = "bar", title = "Info bar", icon = "icons/bar.png" },
    { id = "keys", title = "Keys", icon = "icons/keys.png" },
  },
}

return init
