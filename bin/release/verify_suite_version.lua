-- The version string lib/version.lua builds, and the form of the lines other programs read it by.
--
-- Run from the repository root: lua5.3 bin/release/verify_suite_version.lua
-- Loads the real file, and the real file with other numbers in its lines.

local PATH = "src/rfsuite/lib/version.lua"
local NAMES = { "MAJOR", "MINOR", "PATCH", "SUITE_PATCH", "RC" }

local file = assert(io.open(PATH, "rb"))
local source = string.gsub(file:read("a"), "\r\n", "\n")
file:close()

local failed = 0
local function check(label, got, want)
  if got == want then
    print("ok   " .. label)
  else
    failed = failed + 1
    print("FAIL " .. label .. ": got " .. tostring(got) .. ", wanted " .. tostring(want))
  end
end

-- One line per number, and the first place in the file where a search for the name finds it.
for _, name in ipairs(NAMES) do
  local _, lines = string.gsub("\n" .. source, "\nM%." .. name .. " = %d+%f[\n]", "")
  check(name .. " is one line of the form other programs read", lines, 1)
  check(name .. " is first found on that line", string.match(source, "M%." .. name .. "%s*=%s*(%d+)"),
    string.match("\n" .. source, "\nM%." .. name .. " = (%d+)"))
end

local function versionWith(values)
  local text = source
  for i, name in ipairs(NAMES) do
    text = string.gsub(text, "\nM%." .. name .. " = %d+", "\nM." .. name .. " = " .. values[i])
  end
  return assert(load(text, "=version.lua"))()
end

for _, case in ipairs({
  { { 2, 4, 0, 0, 0 }, "2.4.0" },
  { { 2, 4, 0, 0, 1 }, "2.4.0-RC1" },
  { { 2, 4, 0, 1, 0 }, "2.4.0.1" },
  { { 2, 4, 0, 12, 2 }, "2.4.0.12-RC2" },
  { { 5, 6, 7, 8, 9 }, "5.6.7.8-RC9" },
}) do
  local version = versionWith(case[1])
  check("VERSION " .. case[2], version.VERSION, case[2])
  check("getVersionString v" .. case[2], version.getVersionString(), "v" .. case[2])
end

if failed > 0 then
  print(failed .. " check(s) failed")
  os.exit(1)
end
print("all checks passed")
