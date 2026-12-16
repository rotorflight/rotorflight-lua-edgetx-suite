local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = loadScript(fullPath, "t")
  if type(chunk) ~= "function" then return nil end
  local ok, mod = pcall(chunk)
  if not ok then return nil end
  return mod
end

return function(ctx)
  local Common = loadModule("app/pages/settings/common.lua")
  local t = Common and Common.pageT("setup_blackbox") or function(_, _, fb) return fb end
  local i18n = ctx.i18n

  -- One sentence for the page; each row's own ? carries its specifics.
  local help_p1 = t(i18n, "help_logging_p1", "Choose which groups of values the flight controller writes to the Blackbox log; the switches are greyed until a logging device and a logging mode are set on Blackbox > Configuration.")

  return {
    title = t(i18n, "help_logging_title", "Blackbox Logging Help"),
    message = help_p1
  }
end
