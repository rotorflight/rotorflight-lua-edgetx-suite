-- One ESC page as the tool runs it, on a queue the check answers itself: the real page, the real helper of the ESC pages, the
-- real reader and its real rule for taking a reply (bin/settings_core/reader_world.lua). What the page asks for and is not
-- named here comes from src/rfsuite.
--   local newPage = dofile("bin/esc/esc_page_world.lua")
--   local h = newPage("yge", { modules = { ["ui/controls.lua"] = controls }, session = {}, state = {} })
-- h.untilRead() goes on until the page asks for its block, answering what it sends to choose the ESC; h.clock is the time.
-- h.page, h.ui, h.ctx, h.queue.entries (every message, in order), h.state, h.answer(message, bytes), h.pass().
-- `h.write(evidence)` answers whether a write is let through; the real admission is tried in bin/msp/verify_save_board_identity_drive.lua.
local ROOT = "src/rfsuite/"
local BASE = "app/pages/setup/esc_motors/esc_tools/"

return function(family, opts)
  opts = opts or {}
  local h = { rebuilds = 0 }
  local session = opts.session or {}
  session.mcu_id = session.mcu_id or "board"
  _G.rfsuite = { palette = { accent = 0, text = 0 }, session = session, paths = dofile(ROOT .. "lib/paths.lua") }
  _G.SMLSIZE = _G.SMLSIZE or 0
  h.clock = 0
  if opts.clock ~= false then _G.getTime = function() return h.clock end end

  local queue = { entries = {} }
  function queue:add(message)
    -- The real queue keeps the bytes with the message as it hands them over.
    local reply = message.processReply
    if reply then
      message.processReply = function(given, buf, ...)
        given.buf = buf
        return reply(given, buf, ...)
      end
    end
    self.entries[#self.entries + 1] = message
  end
  local state = opts.state or {}
  state.queue, state.lastArmed, state.armedKnown = queue, false, true
  local runtime = { getState = function() return state end, pageGivenUp = function() return false end }
  for name, value in pairs(opts.runtime or {}) do runtime[name] = value end
  dofile("bin/settings_core/reader_world.lua")(runtime)
  runtime.pageIdentity = function()
    return { queueVerifiedPageWrite = function(evidence, message, ownsRecord)
      if evidence.visit ~= state.pageVisit or evidence.link ~= state.link or evidence.id ~= session.mcu_id
        or not ownsRecord() or (h.write and not h.write(evidence)) then return false, "read_required" end
      -- Under way until its answer is taken, as the real one (tasks/msp/page_identity.lua).
      state.pageWrite = message
      for _, name in ipairs({ "processReply", "errorHandler" }) do
        local handler = message[name]
        message[name] = function(...)
          local result = handler(...)
          if state.pageWrite == message then state.pageWrite = nil end
          return result
        end
      end
      queue:add(message)
      return true
    end }
  end
  runtime.pageWrite = function() return state.pageWrite and "asking" or nil end

  local modules = {
    ["app/pages/settings/common.lua"] = { pageT = function() return function(_, _, fallback) return fallback end end },
    ["ui/controls.lua"] = {},
    ["tasks/msp/runtime.lua"] = runtime,
    ["lib/log.lua"] = {},
    [BASE .. "esc_current_limit.lua"] = { captureRead = function() return false end, remember = function() end, forget = function() end },
  }
  for path, module in pairs(opts.modules or {}) do modules[path] = module end
  _G.__rfsuite_msp_runtime_module = runtime
  _G.loadScript = function(path)
    local relative = string.match(path, "RFSUITE/core/(.+)$")
    if modules[relative] then return function() return modules[relative] end end
    return loadfile(ROOT .. relative)
  end

  -- The module loader itself is the real one; what it asks the card for goes through the stand-in above.
  assert(loadfile(ROOT .. "lib/require.lua"))()
  h.page = dofile("bin/settings_core/page_host.lua")(assert(loadfile(ROOT .. BASE .. "escmfg/" .. family .. "/page.lua"))())
  for i = 1, 20 do
    local name, value = debug.getupvalue(h.page.hasUnsavedChanges, i)
    if name == "ui" then h.ui = value end
  end
  assert(h.ui, "page state not found")
  h.ctx = { children = {}, x = 0, y = 0, w = 480, h = 320, requestRebuild = function() h.rebuilds = h.rebuilds + 1 end }
  h.queue, h.state = queue, state
  function h.answer(message, bytes) return message.processReply(message, bytes) end
  function h.pass() h.page.wakeup(h.ctx) end
  local seen = 0
  function h.untilRead()
    for _ = 1, 60 do
      while seen < #queue.entries do
        seen = seen + 1
        local message = queue.entries[seen]
        if message.command == 217 then return message end
        h.answer(message, {})
      end
      h.clock = h.clock + 50
      h.pass()
    end
    error("the page never asked for its block")
  end
  return h
end
