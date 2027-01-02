-- For the tests that stop a page in what it loads (bin/core/page_load_stops.lua): a page by the modules its file holds.
--   local page = assert(loadfile("bin/core/page_modules.lua"))()
--   check({ page("app/pages/setup/gps", { "Common", "Controls" }), ... })
-- `names`   the locals of the page's file that hold a module each; raises unless the page has them all once its ensureDeps was called
-- `more`    what is asked of the page behind that: function(module, find), its answer counts as well
-- A page that loads its help sheet itself is asked for it.
return function(folder, names, more, extra)
  local page = { file = folder .. "/page.lua", ask = function(module, find)
    find("ensureDeps")()
    local answer = more and more(module, find)
    local sheet = module.onHelp and module.onHelp({})
    assert(not sheet or sheet.message ~= "No help available", "the help sheet is not there")
    for i = 1, #names do assert(find(names[i]), names[i] .. " is not there") end
    return { answer = answer, sheet = sheet }
  end }
  for key, value in pairs(extra or {}) do page[key] = value end
  return page
end
