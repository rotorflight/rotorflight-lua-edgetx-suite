-- Run from the repository root: lua5.3 bin/diagnostics/verify_system_status_fields.lua
--
-- Drives the real System Status page (app/pages/tools/diagnostics/system_status/page.lua) with System Config
-- words and reads its rows for the flight mode and for what blocks the arming, in English and in German.
-- Stand-ins: the radio's sensor calls and the clock.
--
-- Checked:
--   * every arming block number shows the name of the flag one bit below it, as the dashboard has it;
--     a number without a name shows as the number;
--   * every flight mode by its name;
--   * two zeros from the start: neither "Acro" nor "Nothing" is claimed, the firmware may not send them;
--   * any other value in either field settles both, and a zero behind it is told as what it is;
--   * the word gone, in either way, and there again with zeros: not settled any more;
--   * neither behind a pause of the page's reads, in which it can have missed that, nor behind a Reload.
-- Exit status: 0 green, 1 a FAIL line was printed.
local checks, failures = 0, 0
local function check(ok, label)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label)
  end
end
local function eq(actual, expected, label)
  check(actual == expected, label .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end

SMLSIZE, RIGHT = 0, 0
local CORE = "/SCRIPTS/RFSUITE/core/"

local function newPage(language)
  local bundle = assert(loadfile("src/rfsuite/i18n/" .. language .. ".lua"))()
  local w = { now = 1000, live = true, logged = 0 }
  local function text(key)
    local node = bundle
    for part in string.gmatch(key, "[^.]+") do node = type(node) == "table" and node[part] or nil end
    return node
  end
  w.name = text
  local i18n = { t = function(key, fallback) return text(key) or fallback end }
  _G.rfsuite = { paths = { core = "/SCRIPTS/RFSUITE/core", user = "/SCRIPTS/RFSUITE/user" }, palette = { accent = 1, text = 2 },
    Log = { emit = function() w.logged = w.logged + 1 end } }
  getTime = function() return w.now end
  getFieldInfo = function(name) return name == "SCFG" and { id = 1, name = name } or nil end
  _G.getSourceValue = function(name) if name == "SCFG" then return w.word, w.live end end
  getValue = function() return 0 end
  loadScript = function(path)
    return loadfile("src/rfsuite/" .. assert(string.match(path, "^" .. CORE .. "(.+)$"), "unexpected path: " .. tostring(path)))
  end
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("src/rfsuite/app/pages/tools/diagnostics/system_status/page.lua"))()
  local children, owed = {}, true
  -- Lets the page read `word`, and answers its rows for the flight mode and the arming block.
  function w:read(word, live)
    self.word, self.live = word, live ~= false
    for _ = 1, 10 do
      self.now = self.now + 10
      if owed then
        owed, children = false, {}
        page.build({ i18n = i18n, children = children, x = 0, y = 0, w = 460, requestRebuild = function() owed = true end })
      end
      page.wakeup()
    end
    local function row(key)
      local label = assert(text("app.pages.diagnostics_system_status." .. key), "no text for " .. key)
      for index, child in ipairs(children) do
        if child.text == label then return children[index + 1].text() end
      end
    end
    return row("flight_mode"), row("arming_block")
  end
  function w:reload() page.onReload() end
  return w
end

local PROFILES = 1 | (1 << 3) | (1 << 6)
local function word(mode, block) return PROFILES | (mode << 9) | (block << 26) end

-- What the page has to show, from the language's own bundle; a text missing there is an error here.
local function texts(w)
  local function own(key) return assert(w.name("app.pages.diagnostics_system_status." .. key), "no text for " .. key) end
  return {
    modes = { [0] = own("flight_mode_acro"), own("flight_mode_angle"), own("flight_mode_horizon"), own("flight_mode_trainer") },
    none = own("arming_block_none"), openMode = own("flight_mode_unproven"), openBlock = own("arming_block_unproven"),
  }
end

for _, language in ipairs({ "en", "de" }) do
  local w = newPage(language)
  local expected = texts(w)
  check(expected.openMode ~= expected.modes[0] and expected.openBlock ~= expected.none, language .. ": two texts for two cases")
  local mode, block = w:read(word(0, 0))
  eq(mode, expected.openMode, language .. ": two zeros, the flight mode")
  eq(block, expected.openBlock, language .. ": two zeros, the arming block")
  eq(w.logged, 0, language .. ": nothing settled, nothing logged")

  for flag = 0, 26 do
    mode, block = w:read(word(0, flag + 1))
    eq(block, assert(w.name("app.modules.fblstatus.arming_disable_flag_" .. flag)), language .. ": arming block " .. flag + 1)
    eq(mode, expected.modes[0], language .. ": the arming block settles the flight mode as well")
  end
  for number = 28, 31 do
    _, block = w:read(word(0, number))
    eq(block, tostring(number), language .. ": a number without a name")
  end
  _, block = w:read(word(0, 0))
  eq(block, expected.none, language .. ": the last reason gone")
  eq(w.logged, 1, language .. ": settled once, logged once")

  -- Not arriving any more, held at its last value; then another flight controller with zeros.
  w:read(word(0, 8), false)
  mode, block = w:read(word(0, 0))
  eq(mode, expected.openMode, language .. ": behind a held word, the flight mode")
  eq(block, expected.openBlock, language .. ": behind a held word, the arming block")
  for value = 1, 3 do
    mode, block = w:read(word(value, 0))
    eq(mode, expected.modes[value], language .. ": flight mode " .. value)
    eq(block, expected.none, language .. ": the flight mode settles the arming block as well")
  end
  w:read(nil)
  mode = w:read(word(0, 0))
  eq(mode, expected.openMode, language .. ": behind a word that was gone")

  w:read(word(1, 0))
  mode = w:read(word(0, 0))
  eq(mode, expected.modes[0], language .. ": settled again")
  w.now = w.now + 3000
  mode = w:read(word(0, 0))
  eq(mode, expected.openMode, language .. ": behind a pause of the reads")
  w:read(word(1, 0))
  w:reload()
  mode = w:read(word(0, 0))
  eq(mode, expected.openMode, language .. ": behind a Reload")
end

-- Without a language bundle the page's own English has to be the bundle's.
do
  local w = newPage("en")
  local source = assert(io.open("src/rfsuite/app/pages/tools/diagnostics/system_status/page.lua", "r"))
  local seen = 0
  for flag, fallback in string.gmatch(source:read("a"), 'arming_disable_flag_(%d+)"%) or "([^"]+)"') do
    seen = seen + 1
    eq(fallback, w.name("app.modules.fblstatus.arming_disable_flag_" .. flag), "English behind flag " .. flag)
  end
  source:close()
  eq(seen, 27, "flags named on the page")
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
