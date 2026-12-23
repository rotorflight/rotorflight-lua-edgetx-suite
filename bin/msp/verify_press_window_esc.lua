-- Between the press of Save and its first write, on an ESC page (bin/msp/press_window_world.lua). All ten hand their write to
-- the same function (tasks/msp/page_identity.lua queueVerifiedPageWrite); AM32 is the one the scripted board can answer for.
--   lua5.3 bin/msp/verify_press_window_esc.lua [--verbose]
assert(loadfile("bin/msp/press_window_world.lua"))("press window, ESC", {
  { "setup_esc_motors_esc_tools_am32_page", writes = 218, release = 244, ways = { "back", "left", "offscreen", "reload", "unanswered" },
    open = function(env)
      env.FC.replies[244], env.FC.replies[218] = env.FC.replies[244] or {}, env.FC.replies[218] or {}
      env.reopenPage("esc_tools_menu", true, true)
      env.run(10)
      -- The tile is there once the ESC has said what it is, which the scripted board does not.
      local menu = env.w.state.menu
      menu.setCondition("fblConnected", true)
      menu.setCondition("escProtoAm32", true)
      assert(menu.openEntry("am32"), "the tile did not open")
      env.w.state.pendingBuildUI = true
      env.run(4)
      env.w.page = assert(env.hidden("getActivePageModule")())
    end,
    ready = function(env, ui)
      assert(env.run(1500, function() return ui.parsedCache ~= nil and not ui.loading end), "the ESC was never read")
      ui.notice = nil
    end,
    set = function() end },
})
