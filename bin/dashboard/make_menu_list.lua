-- Makes two files from app/manifest.lua, so that the widget does not hold the whole manifest:
--   widgets/dashboard/menu_list.lua      what the rolling menu reads, the suite's whole menu
--   widgets/dashboard/menu_targets.lua   the pages the pilot may put in the quick menu: the entries marked
--                                        `quickMenu` in the manifest
-- Run it after changing the manifest, and after a change to a title of its entries.
--   lua5.3 bin/dashboard/make_menu_list.lua           writes both, or neither where the manifest is refused
--   lua5.3 bin/dashboard/make_menu_list.lua --check   exit 1 where one is stale; changes nothing
-- Run from the repository root.

local MANIFEST = "src/rfsuite/app/manifest.lua"
local LIST = "src/rfsuite/widgets/dashboard/menu_list.lua"
local TARGETS = "src/rfsuite/widgets/dashboard/menu_targets.lua"
local ORDER = "src/rfsuite/widgets/dashboard/quick_menu_order.lua"
local LANGUAGES = { en = "src/rfsuite/i18n/en.lua", de = "src/rfsuite/i18n/de.lua" }

-- Menus that open in the tool with their tiles. ESC & Motors: its entries depend on the ESC protocol, which
-- the widget's connect chain does not read. Helicopter Setup: the menu only has to call it, and its steps are
-- marked done on their tiles. Alerts Setup: its entries open one page that walks the topics, and the menu's
-- own help explains them. Nothing below such a menu goes into the list.
local TILES = { esc_motors_menu = true, helicopter_setup_menu = true, alerts_setup_menu = true }

-- An entry's fields as the list writes them, in this order. `kind` and `icon` are left out where the
-- reader's default says the same.
local FIELDS = { "id", "title", "menuId", "kind", "icon", "visibleWhen", "enabledWhen", "hideWhenDisabled", "minApiVersion", "minLevel" }

local function quoted(value)
  if type(value) == "table" then
    local parts = {}
    for i = 1, #value do parts[i] = string.format("%q", value[i]) end
    return "{ " .. table.concat(parts, ", ") .. " }"
  end
  if type(value) == "string" then return string.format("%q", value) end
  return tostring(value)
end

local function kindOf(manifest, entry)
  local menu = manifest.menus[entry.menuId]
  if TILES[entry.menuId] == true or (menu ~= nil and menu._dynamicThemes == true) then return "tiles" end
  if menu ~= nil and #(menu.pages or {}) > 0 then return "level" end
  return nil
end

-- The name a row's picture goes by: the motif of the manifest's own icon, else the menu it opens.
local function iconOf(entry)
  local icon = entry.icon
  if type(icon) == "string" and string.sub(icon, 1, 7) == "@pages/" then
    local name = string.gsub(string.gsub(string.sub(icon, 8), "%.png$", ""), "/", "_")
    if name ~= entry.menuId then return name end
  end
  return nil
end

local function entryLine(manifest, entry)
  local values = {
    id = entry.id,
    title = entry.title or "",
    menuId = entry.menuId,
    kind = kindOf(manifest, entry),
    icon = iconOf(entry),
    visibleWhen = entry.visibleWhen,
    enabledWhen = entry.enabledWhen,
    hideWhenDisabled = entry.hideWhenDisabled,
    minApiVersion = entry.minApiVersion,
    minLevel = entry.minLevel,
  }
  local parts = {}
  for i = 1, #FIELDS do
    local value = values[FIELDS[i]]
    if value ~= nil then parts[#parts + 1] = FIELDS[i] .. " = " .. quoted(value) end
  end
  return "{ " .. table.concat(parts, ", ") .. " },"
end

local function entriesOf(pages)
  local kept = {}
  for i = 1, #pages do
    if pages[i].enabled ~= false then kept[#kept + 1] = pages[i] end
  end
  return kept
end

--- The list's text for a manifest.
local function render(manifest)
  local lines = {
    "-- Generated from app/manifest.lua by bin/dashboard/make_menu_list.lua. Do not edit: change the manifest",
    "-- and run that script.",
    "return {",
    "  top = {",
  }
  local below = {}
  local function take(entry)
    if kindOf(manifest, entry) == "level" then below[#below + 1] = entry.menuId end
    lines[#lines + 1] = "    " .. entryLine(manifest, entry)
  end
  for _, section in ipairs(manifest.sections) do
    local pages = entriesOf(section.pages or {})
    for i = 1, #pages do take(pages[i]) end
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "  menus = {"
  local seen = {}
  local at = 1
  while below[at] ~= nil do
    local menuId = below[at]
    at = at + 1
    if not seen[menuId] then
      seen[menuId] = true
      lines[#lines + 1] = "    " .. menuId .. " = {"
      local pages = entriesOf(manifest.menus[menuId].pages)
      for i = 1, #pages do
        local entry = pages[i]
        if kindOf(manifest, entry) == "level" then below[#below + 1] = entry.menuId end
        lines[#lines + 1] = "      " .. entryLine(manifest, entry)
      end
      lines[#lines + 1] = "    },"
    end
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

-- ---------------------------------------------------------------------------
-- The pages for the quick menu
-- ---------------------------------------------------------------------------

local languages = {}
for name, path in pairs(LANGUAGES) do languages[name] = assert(loadfile(path))() end

-- A title's text in a language, or nil. Compared in capitals: the quick menu writes its own entries so.
local function textOf(language, title)
  local at = languages[language]
  for part in string.gmatch(string.match(title or "", "^@i18n%((.-)%)@$") or "", "[^.]+") do
    at = type(at) == "table" and at[part] or nil
  end
  return type(at) == "string" and string.upper(at) or nil
end

-- Every entry of the menu with the entries above it, `visit(entry, above)`, in the menu's order.
local function walk(manifest, visit)
  local function level(pages, above)
    for _, entry in ipairs(entriesOf(pages)) do
      visit(entry, above)
      local menu = manifest.menus[entry.menuId]
      if menu ~= nil and menu._dynamicThemes ~= true then
        local path = { table.unpack(above) }
        path[#path + 1] = entry
        level(menu.pages or {}, path)
      end
    end
  end
  for _, section in ipairs(manifest.sections) do level(section.pages or {}, {}) end
end

local function refuse(entry, why)
  error("make_menu_list: " .. tostring(entry.menuId) .. " cannot be marked quickMenu: " .. why, 0)
end

-- One entry stands for the whole way to its page, so what an entry above asks for is written on it.
local function targetOf(entry, above)
  local target = {
    id = entry.quickMenu == true and entry.menuId or entry.quickMenu,
    title = entry.title, menuId = entry.menuId, icon = iconOf(entry), area = above[1].id,
  }
  for _, field in ipairs({ "visibleWhen", "enabledWhen", "minApiVersion" }) do
    for i = 1, #above + 1 do
      local value = (above[i] or entry)[field]
      if value ~= nil then
        if target[field] ~= nil and target[field] ~= value then refuse(entry, "more than one " .. field .. " on the way to it") end
        target[field] = value
      end
    end
  end
  if entry.quickMenu == true and string.sub(target.id, -5) ~= "_page" then
    refuse(entry, "its menuId does not end in _page, which is how quick_menu_order.lua knows a page")
  end
  if target.enabledWhen ~= nil and target.enabledWhen ~= "fblConnected" then refuse(entry, "enabledWhen " .. tostring(target.enabledWhen)) end
  if type(target.visibleWhen) == "function" then refuse(entry, "visibleWhen is a function") end
  return target
end

local TARGET_FIELDS = { "id", "title", "menuId", "icon", "area", "group", "visibleWhen", "enabledWhen", "minApiVersion" }

--- The quick menu pages' text for a manifest.
local function renderTargets(manifest)
  -- How often a name stands in the whole menu, pages and menus alike, and among the quick menu's own
  -- entries, per language.
  local names, ownPages = {}, {}
  local function countName(title)
    for name in pairs(LANGUAGES) do
      local text = textOf(name, title)
      if text ~= nil then names[name .. " " .. text] = (names[name .. " " .. text] or 0) + 1 end
    end
  end
  walk(manifest, function(entry)
    countName(entry.title)
    if type(entry.quickMenu) == "string" then ownPages[entry.quickMenu] = true end
  end)
  local own = assert(loadfile(ORDER))()
  for _, id in ipairs(own.OFFERED) do
    if not ownPages[id] then countName(own.TITLES[id]) end
  end
  local areas, areaSeen, targets, taken = {}, {}, {}, {}
  walk(manifest, function(entry, above)
    if entry.quickMenu == nil then return end
    if #above == 0 then refuse(entry, "it stands in no menu, so it has no area") end
    if kindOf(manifest, entry) ~= nil then refuse(entry, "it is a menu, not a page") end
    local target = targetOf(entry, above)
    for name in pairs(LANGUAGES) do
      local text = textOf(name, entry.title)
      if text == nil then refuse(entry, "its title has no text in " .. name) end
      -- The menu it stands in goes with the name in every language where one language needs it.
      if names[name .. " " .. text] > 1 then target.group = above[#above].title end
      local key = name .. " " .. target.area .. " " .. text
      if taken[key] then refuse(entry, "its area has another page of the same name in " .. name) end
      taken[key] = true
    end
    if not areaSeen[target.area] then
      areaSeen[target.area] = true
      areas[#areas + 1] = above[1]
    end
    targets[#targets + 1] = target
  end)
  local lines = {
    "-- Generated from app/manifest.lua by bin/dashboard/make_menu_list.lua. Do not edit: mark the page's entry",
    "-- `quickMenu` in the manifest and run that script.",
    "return {",
    "  areas = {",
  }
  for _, area in ipairs(areas) do
    lines[#lines + 1] = string.format("    { id = %q, title = %q },", area.id, area.title)
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "  pages = {"
  for _, target in ipairs(targets) do
    local parts = {}
    for i = 1, #TARGET_FIELDS do
      local value = target[TARGET_FIELDS[i]]
      if value ~= nil then parts[#parts + 1] = TARGET_FIELDS[i] .. " = " .. quoted(value) end
    end
    lines[#lines + 1] = "    { " .. table.concat(parts, ", ") .. " },"
  end
  lines[#lines + 1] = "  },"
  lines[#lines + 1] = "}"
  return table.concat(lines, "\n") .. "\n"
end

local function loadManifest()
  _G.rfsuite = { paths = { core = "/SCRIPTS/RFSUITE/core", user = "/SCRIPTS/RFSUITE/user" } }
  return assert(loadfile(MANIFEST))()
end

local FILES = {
  { path = LIST, render = render, plant = function(manifest)
    local pages = manifest.sections[1].pages
    pages[#pages + 1] = { id = "planted", title = "Planted", menuId = "planted_page" }
  end },
  { path = TARGETS, render = renderTargets, plant = function(manifest)
    local done = false
    walk(manifest, function(entry, above)
      if not done and entry.quickMenu == true and #above > 0 then entry.quickMenu, done = nil, true end
    end)
  end },
}

local function plantOff(list)
  list[#list + 1] = { id = "off", title = "Off", menuId = "off_page", enabled = false, hideWhenDisabled = true, quickMenu = true }
  list[#list + 1] = { id = "off_shown", title = "Off", menuId = "off_page", enabled = false, quickMenu = true }
end

if arg[1] == "--check" then
  for _, file in ipairs(FILES) do
    local text = file.render(loadManifest())
    -- The control: a change to the manifest has to change the text, or a pass below says nothing.
    local planted = loadManifest()
    file.plant(planted)
    if file.render(planted) == text then
      print("make_menu_list: the control failed, a changed manifest did not change " .. file.path)
      os.exit(1)
    end
    -- An entry switched off with a literal `enabled = false` is never a row, at the top or in a menu.
    local off = loadManifest()
    plantOff(off.sections[1].pages)
    plantOff(off.menus.settings_admin.pages)
    if file.render(off) ~= text then
      print("make_menu_list: an entry with enabled = false reached " .. file.path)
      os.exit(1)
    end
    local handle = io.open(file.path, "rb")
    local current = handle and string.gsub(handle:read("a"), "\r\n", "\n") or nil
    if handle then handle:close() end
    if current ~= text then
      print("make_menu_list: " .. file.path .. " is stale against " .. MANIFEST .. ": run lua5.3 bin/dashboard/make_menu_list.lua")
      os.exit(1)
    end
  end
  print("make_menu_list: both lists are current")
  os.exit(0)
elseif arg[1] ~= nil then
  io.stderr:write("usage: lua5.3 bin/dashboard/make_menu_list.lua [--check]\n")
  os.exit(2)
end

-- Both texts before either file: opening a file for writing empties it, and a manifest that is refused leaves both as they are.
local texts = {}
for i, file in ipairs(FILES) do texts[i] = file.render(loadManifest()) end
for i, file in ipairs(FILES) do
  local handle = assert(io.open(file.path, "wb"))
  handle:write(texts[i])
  handle:close()
  print("make_menu_list: wrote " .. file.path)
end
