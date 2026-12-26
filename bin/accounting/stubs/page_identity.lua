-- Page-level protocol and control tests use a synchronous admitted board.
-- The actual UID exchanges and link changes are tested by
-- bin/msp/verify_save_board_identity.lua using the real runtime and transport.
return function(runtime)
  local link = {}
  function runtime.capturePageRead()
    return { link = link }
  end
  runtime.captureLiveIdentity = runtime.capturePageRead
  runtime.beginLiveRecord = function() end
  runtime.completeLiveRecord = function() end
  function runtime.pageIdentityCurrent(evidence)
    return evidence and evidence.link == link and runtime.getState().lastConnected ~= false
  end
  function runtime.admitPageIdentity(evidence, ready)
    if not runtime.pageIdentityCurrent(evidence) then return false, "read_required" end
    ready()
    return true
  end
  function runtime.queueVerifiedPageWrite(evidence, message, ownsRecord)
    if not runtime.pageIdentityCurrent(evidence) or not ownsRecord() then return false, "read_required" end
    runtime.getState().queue:add(message)
    return true
  end
  function runtime.queueSessionWrite(evidence, message)
    if not runtime.pageIdentityCurrent(evidence) then return false, "read_required" end
    message.forLink = evidence.link
    runtime.getState().queue:add(message)
    return true
  end
  function runtime.queueSessionRelease(evidence, message)
    message.forLink = evidence.link
    runtime.getState().queue:add(message)
    return true
  end
  runtime.pageIdentity = function() return runtime end
  return runtime
end
