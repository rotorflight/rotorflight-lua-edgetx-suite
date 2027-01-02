-- Run from the repository root: lua5.3 bin/diagnostics/verify_elrs_summary_text.lua
-- The ELRS Link page's Rotorflight and ELRS Module rows, and the sync question that quotes them,
-- are written from translated text only: the page's own mode words and the rate and ratio formats
-- of the setup wizard's ELRS card. Drives the real page and the real settings module.
local pageDir = "src/rfsuite/app/pages/tools/diagnostics/elrs_link"
local checks, failures = 0, 0

local function equal(actual, expected, label)
  checks = checks + 1
  if actual ~= expected then
    failures = failures + 1
    print(string.format("FAIL %s: expected %s, got %s", label, tostring(expected), tostring(actual)))
  end
end

local function scenario(label, run)
  local ok, err = pcall(run)
  if not ok then equal(tostring(err), "no error", label .. " scenario error") end
end

local function lookup(bundle, fullKey)
  local node = bundle
  for part in string.gmatch(fullKey, "[^.]+") do
    if type(node) ~= "table" then return nil end
    node = node[part]
  end
  return type(node) == "string" and node or nil
end

-- As the suite's i18n: the text under the whole key, or the key itself.
local function newI18n(bundle)
  return { t = function(key) return lookup(bundle, key) or key end }
end

local english = dofile("src/rfsuite/i18n/en.lua")
local german = dofile("src/rfsuite/i18n/de.lua")

-- Markers in place of every string the two rows may use, so a row shows which key it came from.
local marker = { app = {
  pages = { diagnostics_elrs_link = {
    mode_native = "<NATIVE>", mode_custom = "<CUSTOM>",
    rotorflight = "<RF>", elrs_module = "<MOD>", status_not_probed = "<NOT PROBED>",
  } },
  modules = { helicopter_setup = {
    linkHz = "<HZ %d>", linkRatioValue = "<RATIO %d>", linkModulePair = "<%s|%s>",
  } },
} }

local function newPage(session)
  local dialogs = {}
  local task = {
    MODE_PROBE = 0, MODE_ROTORFLIGHT_TO_ELRS = 1, MODE_ELRS_TO_ROTORFLIGHT = 2,
    getMode = function() return 0 end,
    isRunning = function() return false end,
    getStatusText = function() return "idle" end,
    cancel = function() end, start = function() end, wakeup = function() end, reset = function() end, setOwner = function() end,
  }
  local modules = {
    ["lib/armed.lua"] = { isArmed = function() return false end, isUncertain = function() return false end },
    ["app/pages/tools/diagnostics/elrs_link/elrslink_task.lua"] = task,
    ["ui/loading_overlay.lua"] = { append = function() error("unexpected loading overlay") end },
    ["ui/confirm_dialog.lua"] = { show = function(opts) dialogs[#dialogs + 1] = opts; return true end },
    -- No queue: the page's opening read of the board stands down and the session's values stay.
    ["tasks/msp/runtime.lua"] = { getState = function() return nil end },
    ["tasks/msp/api/telemetry_config.lua"] = { command = 73 },
  }
  _G.rfsuite = {
    session = session,
    palette = { text = 1, accent = 2, accentText = 3 },
    Log = { emit = function() end },
  }
  _G.rfsuite.paths = dofile("src/rfsuite/lib/paths.lua")
  loadScript = function(path)
    local relative = assert(string.match(path, "^/SCRIPTS/RFSUITE/core/(.+)$"), path)
    if relative == "app/pages/settings/common.lua" then return loadfile("src/rfsuite/" .. relative) end
    local module = modules[relative]
    assert(module, "unstubbed module: " .. relative)
    return function() return module end
  end
  getTime = function() return 0 end
  SMLSIZE, RIGHT = 0, 0
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("bin/settings_core/page_host.lua"))()(assert(loadfile(pageDir .. "/page.lua"))())
  return page, dialogs
end

-- The two rows' values and the question the RF -> ELRS button asks, built in the given language.
local function render(session, bundle)
  local page, dialogs = newPage(session)
  local children = {}
  page.build({ children = children, x = 0, y = 0, w = 480, h = 280, i18n = newI18n(bundle),
    requestRebuild = function() end })
  local labels, buttons = {}, {}
  for _, child in ipairs(children) do
    if child.type == "label" then labels[#labels + 1] = child.text end
    if child.type == "button" then buttons[#buttons + 1] = child end
  end
  -- Rows are label/value pairs: Status, Rotorflight, ELRS Module, TX Power, Action.
  local out = { rf = labels[4], module = labels[6] }
  if buttons[2] then
    buttons[2].press()
    out.question = dialogs[1] and dialogs[1].message
  end
  page.closePage()
  return out
end

local function newSession(fc, link)
  return { isConnected = true, telemetryType = "crsf", crsfTelemetryConfig = fc, elrsLinkConfig = link }
end

local function noKeyword(text, label)
  for _, word in ipairs({ "mode=", "rate=", "ratio=" }) do
    equal(string.find(text or "", word, 1, true), nil, label .. " carries no '" .. word .. "'")
  end
end

scenario("English, custom mode, numbers only", function()
  local out = render(newSession({ mode = 1, linkRate = 500, linkRatio = 4 },
    { packetRate = 250, telemetryRatio = 8 }), english)
  equal(out.rf, "Custom, 500 Hz  1:4", "Rotorflight row")
  equal(out.module, "250 Hz  1:8", "ELRS Module row")
  noKeyword(out.rf, "Rotorflight row")
  noKeyword(out.module, "ELRS Module row")
  equal(type(out.question), "string", "the sync question was asked")
  equal(string.find(out.question or "", "Rotorflight: Custom, 500 Hz  1:4", 1, true) ~= nil, true,
    "question quotes the Rotorflight row")
  equal(string.find(out.question or "", "ELRS Module: 250 Hz  1:8", 1, true) ~= nil, true,
    "question quotes the ELRS Module row")
  noKeyword(out.question, "sync question")
end)

scenario("German, native mode", function()
  local out = render(newSession({ mode = 0, linkRate = 150, linkRatio = 32 },
    { packetRate = 150, telemetryRatio = 32 }), german)
  equal(out.rf, "Nativ, 150 Hz  1:32", "Rotorflight row")
  equal(out.module, "150 Hz  1:32", "ELRS Module row")
  noKeyword(out.question, "sync question")
end)

scenario("every word comes from a key", function()
  local out = render(newSession({ mode = 0, linkRate = 500, linkRatio = 4 },
    { packetRate = 250, telemetryRatio = 8 }), marker)
  equal(out.rf, "<NATIVE>, <<HZ 500>|<RATIO 4>>", "Rotorflight row, native")
  equal(out.module, "<<HZ 250>|<RATIO 8>>", "ELRS Module row")
  out = render(newSession({ mode = 1, linkRate = 500, linkRatio = 4 }, nil), marker)
  equal(out.rf, "<CUSTOM>, <<HZ 500>|<RATIO 4>>", "Rotorflight row, custom")
  equal(out.module, "<NOT PROBED>", "ELRS Module row before a probe")
  equal(string.find(out.question or "", "<RF>: <CUSTOM>, <<HZ 500>|<RATIO 4>>", 1, true) ~= nil, true,
    "question quotes the translated row")
end)

scenario("the module's own labels win, missing parts read ?", function()
  local out = render(newSession({ mode = 1, linkRate = 0, linkRatio = nil },
    { packetRateLabel = "F1000", packetRate = 1000, telemetryRatioLabel = "1:128", telemetryRatio = 128 }), english)
  equal(out.rf, "Custom, 0  ?", "Rotorflight row keeps a zero and a missing ratio as read")
  equal(out.module, "F1000  1:128", "ELRS Module row shows the module's labels")
  out = render(newSession({ mode = 1, linkRate = 500, linkRatio = 4 },
    { packetRate = 0, telemetryRatio = nil }), english)
  equal(out.module, "?  ?", "ELRS Module row with nothing usable")
end)

print(string.format("ELRS summary text: %d checks, %d failures", checks, failures))
os.exit(failures == 0 and 0 or 1)
