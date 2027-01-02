-- Run from the repository root: lua5.3 bin/diagnostics/verify_system_status_cause.lua
--
-- Drives the real System Status page (app/pages/tools/diagnostics/system_status/page.lua) while neither
-- packed word has a value, and reads what it draws. A model that has no such sensor and a sensor that
-- receives nothing are different cases with different remedies, so the page has to tell them apart.
-- Stand-ins: the radio's sensor calls, the clock and the translation (it hands the English text back).
--
-- Checked:
--   * no sensor on the model: the discovery is named, and "not received" is not claimed;
--   * the sensors there, nothing arriving: "not received", and no discovery;
--   * one of the two missing: the discovery is named, and the rows say which one;
--   * the sensors discovered while the page is open: the note follows;
--   * Reload with nothing changed: the note is there again, not the line that says it is reading;
--   * values arriving: no note at all.
-- Exit status: 0 green, 1 a FAIL line was printed.
local checks, failures = 0, 0
local function check(ok, label, detail)
  checks = checks + 1
  if not ok then
    failures = failures + 1
    print("FAIL " .. label .. (detail ~= nil and (": " .. tostring(detail)) or ""))
  end
end

SMLSIZE, RIGHT = 0, 0
local CORE = "/SCRIPTS/RFSUITE/core/"

-- `present` is the set of sensors the model has, `values` what they read.
local function newPage(present, values)
  local w = { now = 1000, present = present, values = values, rebuilds = 0 }
  _G.rfsuite = { paths = { core = "/SCRIPTS/RFSUITE/core", user = "/SCRIPTS/RFSUITE/user" }, palette = { accent = 1, text = 2 } }
  getTime = function() return w.now end
  getFieldInfo = function(name) return w.present[name] and { id = 1, name = name } or nil end
  _G.getSourceValue = function(name) return w.values[name], w.values[name] ~= nil end
  getValue = function(name) return w.values[name] or 0 end
  loadScript = function(path)
    local relative = assert(string.match(path, "^" .. CORE .. "(.+)$"), "unexpected path: " .. tostring(path))
    if relative == "app/pages/settings/common.lua" then
      return function()
        return { t = function(_, _, _, fallback) return fallback end,
          pageT = function() return function(_, _, fallback) return fallback end end }
      end
    end
    return loadfile("src/rfsuite/" .. relative)
  end
  assert(loadfile("src/rfsuite/lib/require.lua"))() -- the real module loader, over the stand-in above
  local page = assert(loadfile("src/rfsuite/app/pages/tools/diagnostics/system_status/page.lua"))()
  -- What the page shows, joined; it is built again whenever it asks for that, as the tool does.
  local children = {}
  local owed = true
  function w:reload()
    page.onReload()
    owed = true
  end
  function w:show(seconds)
    for _ = 1, seconds * 10 do
      self.now = self.now + 10
      if owed then
        owed = false
        children = {}
        self.rebuilds = self.rebuilds + 1
        page.build({ children = children, x = 0, y = 0, w = 460, requestRebuild = function() owed = true end })
      end
      page.wakeup()
    end
    local out = {}
    for _, child in ipairs(children) do
      if child.type == "label" then
        out[#out + 1] = type(child.text) == "function" and tostring(child.text()) or tostring(child.text)
      end
    end
    return table.concat(out, "\n")
  end
  return w
end

local function has(text, part) return string.find(text, part, 1, true) ~= nil end
local DISCOVER, NOT_RECEIVED = "Discover new", "is received"

do
  local text = newPage({}, {}):show(3)
  check(has(text, DISCOVER), "no sensor on the model: the discovery is named", text)
  check(not has(text, NOT_RECEIVED) and has(text, "System Status\nNo sensor") and has(text, "System Config\nNo sensor"),
    "no sensor on the model: not told as nothing received", text)
end

do
  local text = newPage({ STAT = true, SCFG = true }, {}):show(3)
  check(has(text, NOT_RECEIVED), "sensors there, nothing arriving: said so", text)
  check(not has(text, DISCOVER) and has(text, "System Status\nNot received") and has(text, "System Config\nNot received"),
    "sensors there, nothing arriving: no discovery", text)
end

do
  local text = newPage({ STAT = true }, {}):show(3)
  check(has(text, DISCOVER), "one of the two missing: the discovery is named", text)
  check(has(text, "System Status\nNot received") and has(text, "System Config\nNo sensor"),
    "one of the two missing: the rows say which one", text)
end

for _, present in ipairs({ {}, { STAT = true, SCFG = true } }) do
  local w = newPage(present, {})
  w:show(3)
  w:reload()
  local text = w:show(3)
  check(has(text, present.STAT and NOT_RECEIVED or DISCOVER) and not has(text, "Reading the telemetry sensors"),
    "Reload with nothing changed: the note is there again", text)
end

do
  local w = newPage({}, {})
  w:show(3)
  w.present = { STAT = true, SCFG = true }
  local text = w:show(4)
  check(has(text, NOT_RECEIVED) and not has(text, DISCOVER), "discovered while the page is open: the note follows", text)
  local before = w.rebuilds
  w:show(10)
  check(w.rebuilds == before, "nothing changing: the page is not built again", w.rebuilds - before)
  w.values = { STAT = 1, SCFG = 1 }
  text = w:show(4)
  check(not has(text, NOT_RECEIVED) and not has(text, DISCOVER) and has(text, "0x00000001"),
    "values arriving: the rows, no note", text)
end

print(string.format("%d checks, %d failures", checks, failures))
if failures > 0 then os.exit(1) end
