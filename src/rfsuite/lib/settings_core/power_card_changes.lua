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

-- Capture only the keys this page owns, before its first edit. The values in a
-- display may come from the flight controller; the conflict baseline comes from the card.
function M.captureCardEdit(session, keys)
	local id, prefs, reason = M.resolve(session)
	local link = MspRuntime and MspRuntime.pageLink and MspRuntime.pageLink()
	if reason == "missing_mcu_id" then return { link = link, apply = M.saveCardChanges } end
	if reason or not prefs.battery then return nil end
	local edit = { id = id, link = link, path = session.modelPreferencesFile, apply = M.saveCardChanges }
	if prefs.modelStoreRead then
		edit.expected = {}
		for _, key in ipairs(keys) do edit.expected[key] = { value = prefs.battery[key] } end
	elseif prefs.modelStoreMissing ~= true and prefs.modelStoreBroken ~= true then
		return nil
	else
		edit.missing, edit.broken = prefs.modelStoreMissing, prefs.modelStoreBroken
	end
	return edit
end

function M.saveCardChanges(session, edit, values)
	local id, prefs, reason = M.resolve(session)
	if reason then return false, reason end
	local state = MspRuntime and MspRuntime.getState and MspRuntime.getState()
	local link = state and state.link
	local tasks = _G.rfsuite.tasks
	if tasks and tasks.savePipeline and tasks.savePipeline.run then return false, "busy" end
	if state and state.lastArmed == true then return false, "armed" end
	if not state or state.armedKnown ~= true then return false, "armed_unknown" end
	if not edit or not edit.link or not link or not link.up or not link.cleaned or state.lastConnected ~= true
		or link.id ~= id or not state.values or state.values.mcuId ~= id
		or MspRuntime.pageGivenUp() or MspRuntime.pageReadNeedsRefresh() then return false, "unread" end
	if edit.id == nil then
		-- The first identity cannot retroactively own the previous read. A new complete
		-- page read and deliberate Save on this same link can use the accepted card keys. So can a page that was
		-- opened on this flight controller and changed behind a short loss, before it had given its id again.
		-- Asked of the edit's own link, not of the page that is up: that one may be closed by now.
		if link ~= edit.link and edit.link.id ~= id then return false, "unread" end
		local keys = {}
		for key in pairs(values) do keys[#keys + 1] = key end
		edit = M.captureCardEdit(session, keys)
	end
	if not edit or edit.id ~= id then return false, "model_changed" end
	local Changes = loadModule("lib/settings_core/model_changes.lua")
	-- The scalar writer is stateless; keep it cold outside an actual changed-card save.
	if type(_G.rfsuite.clearModule) == "function" then _G.rfsuite.clearModule("lib/settings_core/model_changes.lua") end
	if type(Changes) ~= "table" or type(Changes.saveEdit) ~= "function" then return false, "unavailable" end
	local changes = {}
	for key, value in pairs(values) do changes[#changes + 1] = { section = "battery", key = key, op = "set", value = value } end
	return Changes.saveEdit(session, MspRuntime, id, prefs, edit, changes)
end

return M
