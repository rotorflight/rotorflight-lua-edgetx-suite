-- Whether widgets/dashboard/menu_list.lua is what bin/dashboard/make_menu_list.lua makes of the manifest today.
--   lua5.3 bin/dashboard/verify_menu_list.lua
-- Exit 0 current, 1 stale. The generator's --check carries the control and the message.
-- Before that: a manifest the generator refuses leaves both files as they are. Its writing is recorded here, nothing
-- on the disk is touched.

local GENERATOR = "bin/dashboard/make_menu_list.lua"
local realLoad, realOpen, realPrint = loadfile, io.open, print

-- Runs the generator as for writing, on the manifest `change` has been at. Answers how it ended, its error and the
-- files it opened for writing, with what it wrote.
local function generate(change)
  local opened, count = {}, 0
  _G.loadfile = function(path)
    local chunk, err = realLoad(path)
    if chunk == nil or string.sub(path, -16) ~= "app/manifest.lua" then return chunk, err end
    return function()
      local manifest = chunk()
      change(manifest)
      return manifest
    end
  end
  io.open = function(path, mode)
    if mode == nil or mode == "r" or mode == "rb" then return realOpen(path, mode) end
    opened[path], count = "", count + 1
    return { write = function(_, text) opened[path] = opened[path] .. text end, close = function() end }
  end
  _G.print = function() end
  _G.arg = { [0] = GENERATOR }
  local ok, err = pcall(dofile, GENERATOR)
  _G.loadfile, io.open, _G.print = realLoad, realOpen, realPrint
  return ok, err, opened, count
end

local function fail(why)
  print("verify_menu_list: " .. why)
  os.exit(1)
end

-- The control: a good manifest writes both files, and they are what stands in the tree.
local ok, err, opened, count = generate(function() end)
if not ok or count ~= 2 then fail("the generator did not write its two files: " .. tostring(err or count)) end
for path, text in pairs(opened) do
  local handle = realOpen(path, "rb")
  local current = handle and string.gsub(handle:read("a"), "\r\n", "\n") or nil
  if handle then handle:close() end
  if current ~= text then fail(path .. " is stale: run lua5.3 " .. GENERATOR) end
end

ok, err, opened, count = generate(function(manifest)
  for _, menu in pairs(manifest.menus) do
    for _, entry in ipairs(menu.pages or {}) do
      if entry.quickMenu == true then entry.title = "@i18n(app.modules.no_such_page.name)@" end
    end
  end
end)
if ok or string.find(tostring(err), "its title has no text", 1, true) == nil then
  fail("a marked page without a name was not refused: " .. tostring(err))
end
if count ~= 0 then fail("a refused manifest had " .. count .. " of the two files opened for writing") end
print("verify_menu_list: a refused manifest leaves both files as they are")

_G.arg = { [0] = GENERATOR, "--check" }
dofile(GENERATOR)
