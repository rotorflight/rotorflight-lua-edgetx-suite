-- The log, developer and alerts setup pages and the live override ask the module loader for what they load (bin/core/page_load_stops.lua).
--   lua5.3 bin/developer/verify_log_and_developer_pages_loads.lua
local check = assert(loadfile("bin/core/page_load_stops.lua"))()

-- Which of the page's modules it has once it was asked for them all.
local function has(find, names)
  local got = {}
  for i = 1, #names do got[names[i]] = find(names[i]) and true or false end
  return got
end

check({
  { file = "app/pages/logs/page.lua", ask = function(_, find)
    find("ensureDeps")()
    find("state").selectedFilePath = "/LOGS/none.csv"
    local opened = find("openGraph")(true)
    return { opened, has(find, { "Palette", "Common", "Controls", "LoadingOverlay", "Env", "Graph" }) }
  end },
  { file = "app/pages/developer/developer_settings/page.lua", ask = function(page, find)
    return { page.getHeaderActions(), has(find, { "Common", "Controls", "Log" }) }
  end },
  -- The scan for the list of messages reads each file past the tool's cache, so that none of them stays.
  { file = "app/pages/developer/api_tester/page.lua", own = 1, ask = function(page, find)
    -- An ordinary message, then one of a speed controller, which loads a second file. The state's queue takes them and sends nothing.
    local sent = {}
    find("ensureMspDeps")()
    find("MspRuntime").getState().queue = { add = function(_, message) sent[#sent + 1] = message.command end }
    local answer = page.getHeaderActions()
    local read = { find("enqueueApiRead")("pid_profile"), find("enqueueApiRead")("esc_parameters_yge") }
    return { answer, read, sent, has(find, { "Palette", "Log", "Common", "Controls", "MspRuntime", "AsyncLoadUi" }) }
  end },
  { file = "app/pages/developer/msp_speed/page.lua", ask = function(page, find)
    return { page.getHeaderActions(), has(find, { "Palette", "Common", "Controls", "MspRuntime", "ApiVersionApi", "FcVersionApi", "UidApi" }) }
  end },
  { file = "app/pages/developer/msp_experiments/page.lua", ask = function(page, find)
    return { page.getHeaderActions(), has(find, { "Palette", "Common", "Controls", "MspRuntime", "ExperimentalApi", "AsyncLoadUi" }) }
  end },
  { file = "app/pages/alerts_setup/page.lua", with = "app/pages/wizards/card_flow.lua", ask = function(page, find)
    find("ensureDeps")()
    local step = find("def").openStep(1, { preferences = _G.rfsuite.preferences })
    local children = {}
    local function nothing() end
    page.build({ children = children, x = 0, y = 0, w = 800, h = 480, preferences = _G.rfsuite.preferences, requestRebuild = nothing,
      requestClose = nothing })
    return { step, #children, has(find, { "Common", "Frame", "palette" }) }
  end },
  { file = "app/pages/lib/live_override.lua", ask = function(module)
    local override, shown = module.new({ api = "mixer_override", on = 1, off = 0 }), nil
    _G.lvgl.confirm = function(dialog) shown = dialog.message end
    override:confirm({ title = "a title", message = "a message", uncertainText = "a doubt", onConfirm = function() end })
    return { override, shown }
  end },
})
