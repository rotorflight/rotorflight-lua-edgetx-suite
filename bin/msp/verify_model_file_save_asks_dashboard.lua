-- The per-model settings and a theme's settings for the model ask the board before they write its file.
-- Offline, from the repository root:
--   lua5.3 bin/msp/verify_model_file_save_asks_dashboard.lua [--verbose]

local _ENV = assert(loadfile("bin/msp/model_file_save_world.lua"))("model file save asks, dashboard")

-- The rows of the page as the pilot has them, by the label in front of a button.
local function press(label)
  local children = {}
  w.page.build({ children = children, x = 0, y = 0, w = 800, h = 400, preferences = w.state.preferences, menu = w.state.menu,
    requestRebuild = function() end })
  for i, child in ipairs(children) do
    if child.type == "label" and string.find(tostring(child.text), label, 1, true) then
      for j = i + 1, math.min(i + 3, #children) do
        if children[j].type == "button" then children[j].press() return end
      end
    end
  end
  error("no row " .. label)
end
-- The connected model's own page, from the list of models.
local function openModel()
  assert(run(600, function() return ui().rows ~= nil end), "the list of models was not read")
  press("(connected)")
  run(20)
  assert(ui().view == "model", "the connected model did not open")
end
-- The menu has the page once the installed themes are read, so the way goes through Settings > Dashboard > Settings.
local function way(menuId)
  reopenPage("settings_dashboard_theme_page", true)
  local menu = w.state.menu
  assert(menu.openRootEntry("system", "settings") and menu.openEntry("dashboard") and menu.openEntry("dashboard_settings"), "the menu refused the theme settings")
  local function entry()
    for _, item in ipairs((menu.menus[menu.getCurrentMenuId()] or {}).pages or {}) do if item.menuId == menuId then return item.id end end
  end
  assert(run(400, entry), "no tile of the per-model settings")
  w.state.pendingMenuOpen = entry()
  assert(run(200, function() return menu.getCurrentMenuId() == menuId and hidden("getActivePageModule")() end), menuId .. " did not open")
  w.page = hidden("getActivePageModule")()
end
local PAGES = {
  { id = "settings_dashboard_overrides_page", way = way, edit = function()
    openModel()
    ui().config.overrides = not ui().config.overrides
  end },
  -- A theme's settings for that model, one page further on.
  { id = "settings_dashboard_overrides_page", way = way, name = "a theme's settings for the model", edit = function()
    openModel()
    local menu, entry = w.state.menu, nil
    for _, candidate in ipairs(menu.menus[menu.getCurrentMenuId()].pages) do
      if candidate.themePath == "system/default" then entry = candidate end
    end
    w.state.pendingMenuOpen = assert(entry, "no settings of the default theme for the model").id
    assert(run(200, function() return menu.getCurrentMenuId() ~= "settings_dashboard_overrides_page" end), "the theme's settings did not open")
    run(60)
    -- A theme with pages of its own has a menu in between; its first page.
    if not hidden("getActivePageModule")() then
      w.state.pendingMenuOpen = menu.menus[menu.getCurrentMenuId()].pages[1].id
      assert(run(200, function() return hidden("getActivePageModule")() end), "the theme's first page did not open")
      run(60)
    end
    w.page = hidden("getActivePageModule")()
    local module = assert(ui().activeModule, "the theme's settings were not drawn")
    local values = assert(find(module.onSave, "ui"), "no state of the theme's settings").config
    local keys = {}
    for key, value in pairs(values) do if type(value) == "boolean" then keys[#keys + 1] = key end end
    table.sort(keys)
    assert(keys[1], "no switch among the theme's settings")
    values[keys[1]] = not values[keys[1]]
  end },
}

savePages(PAGES)

check(scanPages(DASHBOARD_PAGES) >= 2, "the pages that write the model's file were found")

finish()
