-- What a stand-in for the MSP runtime and its queue owes the reader of the pages (lib/settings_core/record_reader.lua): a link
-- with a flight controller on it, the page's visit, and the marks the real queue puts on a message, so that the reader's one
-- rule for taking a reply is asked in earnest.
--   local readerWorld = dofile("bin/settings_core/reader_world.lua")
--   ["tasks/msp/runtime.lua"] = readerWorld({ getState = function() return state end })
-- `state.queue` is the test's own queue with `add`; what the state has already, it keeps. `env`: the globals of the page under
-- test, where it does not run on the real ones. The third value of a reply's handler, `id`, is the board that answered.
local withRecordRule = dofile("bin/settings_core/page_record_rule.lua")
return function(runtime, env)
  env = env or _G
  local state = runtime.getState()
  local session = env.rfsuite.session
  state.values = state.values or { mcuId = session.mcu_id }
  state.link = state.link or { id = state.values.mcuId }
  if state.link.up == nil then state.link.up, state.link.cleaned = true, true end
  if state.lastConnected == nil then state.lastConnected = true end
  state.pageVisit = state.pageVisit or { link = state.link }
  local queue = state.queue
  if queue and not queue.__marks then
    queue.__marks = true
    local add = queue.add
    queue.add = function(self, message)
      message.__queuedOn, message.__for, message.__pageVisit = message.__queuedOn or state.link, message.__for or state.pageVisit.link, message.__pageVisit or state.pageVisit
      local reply = message.processReply
      if reply and not message.isWrite then
        message.processReply = function(given, ...)
          given.__pageReadId = given.__answeredBy or state.values.mcuId
          return reply(given, ...)
        end
      end
      return add(self, message)
    end
  end
  runtime.completePageRead = runtime.completePageRead or function() end
  return withRecordRule(runtime, env)
end
