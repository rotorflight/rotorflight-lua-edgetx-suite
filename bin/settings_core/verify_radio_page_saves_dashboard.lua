-- The radio settings of the dashboard pages: one write for each Save, and the notice the pilot reads.
--   lua5.3 bin/settings_core/verify_radio_page_saves_dashboard.lua [--source-root <checkout>]
local _ENV = assert(loadfile("bin/settings_core/save_notice_world.lua"))()

boot()

group("radio preferences", function()
  radioPages({ "settings/dashboard/keys", "settings/dashboard/quick_menu", "settings/dashboard/standby",
    "settings/dashboard/theme", "settings/dashboard/inflight" })
end)

group("quick menu", function()
  -- The default order of the quick menu is stored as no entry, so a saved order has to go away.
  do
    local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(root .. "/src/rfsuite/app/pages/settings/dashboard/quick_menu/page.lua"))())
    local order = assert(loadfile(root .. "/src/rfsuite/widgets/dashboard/quick_menu_order.lua"))()
    local own = { dashboard = { [order.KEY] = order.DEFAULT[1] } }
    local written
    local pageCtx = { preferences = own, reportSave = function() end,
      savePreferences = function() written = tostring(own.dashboard[order.KEY]); return true end }
    page.onReload(pageCtx)
    local editor = find(page.onSave, "ui")
    for i = 1, #order.OFFERED do editor.config[i] = order.DEFAULT[i] or "" end
    page.onSave(pageCtx)
    check(written == "nil", "the default quick menu order replaces a saved one", written)
    check(editor.config[1] == order.DEFAULT[1] and editor.config[#order.DEFAULT] == order.DEFAULT[#order.DEFAULT],
      "the quick menu page shows the default order after the save")
  end
end)

finish()
