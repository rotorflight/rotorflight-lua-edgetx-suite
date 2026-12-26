local M = {}

local function loadModule(path)
	if _G.rfsuite.require then return _G.rfsuite.require(path) end
	local chunk = loadScript(_G.rfsuite.paths.core .. "/" .. path, "t")
	if type(chunk) ~= "function" then return nil end
	return chunk()
end

local MspRuntime, ModelTarget

function M.resolve(session)
	MspRuntime = MspRuntime or _G.__rfsuite_msp_runtime_module or loadModule("tasks/msp/runtime.lua")
	ModelTarget = ModelTarget or loadModule("lib/settings_core/model_target.lua")
	if type(ModelTarget) ~= "table" or type(ModelTarget.resolve) ~= "function" then return nil, nil, "unavailable" end
	return ModelTarget.resolve(session, "connected", MspRuntime)
end

function M.editorAllowed(msp)
	local state = msp and msp.getState and msp.getState()
	local tasks = _G.rfsuite.tasks
	return state and state.lastArmed ~= true
		and not (tasks and tasks.savePipeline and tasks.savePipeline.run)
		and not (msp.pageGivenUp and msp.pageGivenUp())
end

-- The full edit/save policy is only needed after a deliberate card edit. The
-- edit owns its apply function until the page stores or abandons it.
function M.captureCardEdit(session, keys)
	local policy = loadModule("lib/settings_core/power_card_changes.lua")
	if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/power_card_changes.lua") end
	if type(policy) == "table" and type(policy.captureCardEdit) == "function" then
		return policy.captureCardEdit(session, keys)
	end
end

function M.saveCardChanges(session, edit, values)
	local _, _, reason = M.resolve(session)
	if reason then return false, reason end
	if not edit or type(edit.apply) ~= "function" then return false, "unread" end
	return edit.apply(session, edit, values)
end

return M
