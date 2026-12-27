local zone, options = ...

local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
local path = _G.rfsuite.paths.core .. "/widgets/dashboard/runtime.lua"
-- What goes wrong here is raised and not answered with nil: main.lua shows the pilot the reason.
local runtimeChunk, err = loadScript(path, mode)
if not runtimeChunk then error(err or (path .. " did not load"), 0) end

local Runtime = runtimeChunk()
if type(Runtime) ~= "table" or type(Runtime.new) ~= "function" then error(path .. " is not the dashboard", 0) end
return Runtime.new(zone, options)
