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
	local t = Common and Common.pageT("flight_tuning_governor") or function(_, k) return k end
	local i18n = ctx and ctx.i18n

	local parts = {
		t(i18n, "help_p1"),
		t(i18n, "help_p2"),
		t(i18n, "help_p3"),
		t(i18n, "help_fallback_drop"),
		t(i18n, "help_p4"),
		t(i18n, "help_p5"),
		t(i18n, "help_p6"),
		t(i18n, "help_p7"),
		t(i18n, "help_p8"),
		t(i18n, "help_p9"),
		t(i18n, "help_p10"),
		t(i18n, "help_p11"),
		t(i18n, "help_p12"),
		t(i18n, "help_p13")
	}

	return {
		title = t(i18n, "help_title"),
		message = table.concat(parts, "\n")
	}
end
