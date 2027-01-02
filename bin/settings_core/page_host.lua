-- What the host makes of a page's answer to Save (runPageSave in src/rfsuite/ui/home.lua), for a check that calls
-- the page itself: the reason a page returns arrives as the notice the pilot reads.
local pilotReads = dofile("bin/settings_core/pilot_reads.lua")

-- A save with a write asks for the flight controller's clock before it (MSP_TX_INFO). A check that keeps the requests in a list
-- is about the page's own ones: the clock's is answered here, as not set, and taken off the list. What the save makes of the
-- clock is checked in bin/msp/verify_restart_before_store.lua.
local CLOCK = 187
local function answerClock(env, run)
  local question = run and run.waitsFor
  if not question or question.command ~= CLOCK then return end
  local queue = env.loadScript(env.rfsuite.paths.core .. "/tasks/msp/runtime.lua")().getState().queue
  local entries = queue.entries
  if not entries or entries[#entries] ~= question then return end
  table.remove(entries)
  question.processReply(question, { 0, 0 })
end

-- `env`: the globals of a check that gives its page an environment of its own.
return function(page, env)
  env = env or _G
  if page.__hosted then return page end
  page.__hosted = true
  local save = page.onSave
  page.onSave = function(ctx)
    local told = false
    local pageCtx = setmetatable({ reportSave = function(outcome)
      told = true
      if ctx and ctx.reportSave then ctx.reportSave(outcome) end
    end }, { __index = ctx })
    local shared = env.rfsuite.tasks and env.rfsuite.tasks.savePipeline
    local before = shared and shared.run
    local result, reason, store, other = save(pageCtx)
    shared = env.rfsuite.tasks and env.rfsuite.tasks.savePipeline
    local running = shared and shared.run
    if running ~= before then answerClock(env, running) end -- only the question of the save that began here
    if reason ~= nil and (shared and shared.outcome or running and not running.background and not running.dismissed) then
      return result, reason, store, other -- the running save's own notice covers the screen
    end
    if reason ~= nil and not told and ctx and ctx.reportSave then
      local outcome = { ok = result ~= false, preferences = result ~= false or store ~= nil, modelStore = store == "model",
        message = reason, reason = store and reason or nil, unconfirmed = store ~= nil and reason == "unconfirmed",
        other = result == false and other or nil }
      if store then outcome.message = pilotReads(outcome) or reason end
      ctx.reportSave(outcome)
    end
    return result, reason, store, other
  end
  -- The host asks for the page's state first and builds only a page that has none.
  if page.getViewState and page.build then
    local build = page.build
    page.build = function(ctx)
      local view, progress, text, press = page.getViewState(ctx.requestRebuild, ctx.i18n, ctx.menu, ctx.preferences, ctx.armed == true)
      if not view then return build(ctx) end
      if view == "failed" then
        ctx.children[#ctx.children + 1] = { type = "label", text = "@i18n(app.read_failed)@", heading = text }
        return
      end
      -- Drawn through the overlay the check has given the page's world.
      local root = env.rfsuite
      local overlay = root.require and root.require("ui/loading_overlay.lua")
        or env.loadScript(root.paths.core .. "/ui/loading_overlay.lua")()
      if view == "notice" or view == "notSaved" then
        if overlay.appendNotice then
          overlay.appendNotice(ctx.children, { x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h or 300, title = progress, message = text, press = press })
        end
      elseif overlay.append then
        overlay.append(ctx.children, { x = ctx.x, y = ctx.y, w = ctx.w, h = ctx.h or 300, title = view == "working" and press
          or view == "saving" and "@i18n(app.saving)@" or "@i18n(app.loading)@", message = text, progress = progress })
      end
    end
  end
  return page
end
