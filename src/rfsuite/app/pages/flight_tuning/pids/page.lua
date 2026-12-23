local M = {}

local function loadModule(path)
	local fullPath = _G.rfsuite.paths.core .. "/" .. path
	local chunk = loadScript(fullPath, "t")
	if type(chunk) ~= "function" then return nil end
	local ok, mod = pcall(chunk)
	if not ok then return nil end
	return mod
end

local Palette = _G.rfsuite and _G.rfsuite.palette or (_G.rfsuite and _G.rfsuite.require or loadModule)("ui/palette.lua")

local Controls = nil
local Common = nil
local Reader = nil
local t = nil

local FIELD_KEYS = {
	"pid_0_P", "pid_0_I", "pid_0_D", "pid_0_F", "pid_0_O", "pid_0_B",
	"pid_1_P", "pid_1_I", "pid_1_D", "pid_1_F", "pid_1_O", "pid_1_B",
	"pid_2_P", "pid_2_I", "pid_2_D", "pid_2_F", "pid_2_B"
}

local FIELD_LIMITS = {
	min = 0,
	max = 1000
}

local ROWS = {
	{
		key = "roll",
		labelKey = "roll",
		fields = {
			"pid_0_P", "pid_0_I", "pid_0_D", "pid_0_F", "pid_0_O", "pid_0_B"
		}
	},
	{
		key = "pitch",
		labelKey = "pitch",
		fields = {
			"pid_1_P", "pid_1_I", "pid_1_D", "pid_1_F", "pid_1_O", "pid_1_B"
		}
	},
	{
		key = "yaw",
		labelKey = "yaw",
		fields = {
			"pid_2_P", "pid_2_I", "pid_2_D", "pid_2_F", nil, "pid_2_B"
		}
	}
}

local COLUMNS = { "p", "i", "d", "f", "o", "b" }

local ui = {
	dirty = false,
	config = {},
	runtime = {},
	loading = false,
	progress = 0,
	baseTitle = nil
}

local function clampInt(value, minValue, maxValue, fallback)
	local n = tonumber(value)
	if n == nil then n = fallback end
	n = math.floor((n or fallback or minValue) + 0.5)
	if n < minValue then n = minValue end
	if n > maxValue then n = maxValue end
	return n
end

local function ensureRuntime()
	if type(ui.runtime) ~= "table" then
		ui.runtime = {}
	end
end

local function ensureDeps()
	ensureRuntime()
	if not Common then Common = loadModule("app/pages/settings/common.lua") end
	if not Controls then Controls = loadModule("ui/controls.lua") end
	if not Reader then Reader = (_G.rfsuite.require or loadModule)("lib/settings_core/record_reader.lua") end
	if not t then t = Common and Common.pageT("flight_tuning_pids") or nil end
	if Common and not ui.runtimeBase then
		ui.runtimeBase = Common.createProfileAwareRuntime({ profileType = "pid" })
		if type(ui.runtime) ~= "table" then
			ui.runtime = {}
		end
		setmetatable(ui.runtime, { __index = ui.runtimeBase })
	end
end

local function pageText(i18n, key, fallback)
	if t then
		local translated = t(i18n, key, fallback)
		if translated ~= nil and translated ~= "" and translated ~= key then
			return translated
		end
	end
	return fallback
end

local function pageHelpText(i18n, key, fallback)
	return pageText(i18n, key, fallback)
end

local RECORD = {
	key = "pid_tuning",
	pageId = "flight_tuning_pids",
	profile = "pid",
	reads = { { api = "pid_tuning", timeout = 5.0 } },
	show = function(_, record)
		for i = 1, #FIELD_KEYS do
			local key = FIELD_KEYS[i]
			ui.config[key] = clampInt(record[key], FIELD_LIMITS.min, FIELD_LIMITS.max, 0)
		end
	end
}

local function mergePids(record)
	for i = 1, #FIELD_KEYS do
		local key = FIELD_KEYS[i]
		record[key] = clampInt(ui.config[key], FIELD_LIMITS.min, FIELD_LIMITS.max, 0)
	end
end

local function getBaseTitle()
	local root = _G and _G.rfsuite
	local app = root and root.app or nil
	local title = nil
	if app and type(app.lastTitle) == "string" and app.lastTitle ~= "" then
		title = app.lastTitle
	elseif app and app.Page and type(app.Page.title) == "string" and app.Page.title ~= "" then
		title = app.Page.title
	else
		title = "PIDs"
	end
	return title
end

local function prepare()
	ensureDeps()
	ui.baseTitle = ui.baseTitle or getBaseTitle()
	return Reader ~= nil
end

local function getGridMetrics(w)
	local labelMin = 84
	local labelMax = 132
	local gapMin = 3
	local gapMax = 8
	local cellMin = 54
	if w >= 700 then
		labelMin = 96
		labelMax = 152
		gapMin = 5
		gapMax = 10
		cellMin = 62
	end

	if Controls and type(Controls.computeGridMetrics) == "function" then
		local m = Controls.computeGridMetrics(w, #COLUMNS, {
			labelRatio = 0.24,
			labelMin = labelMin,
			labelMax = labelMax,
			gapMin = gapMin,
			gapMax = gapMax,
			cellMin = cellMin
		})
		return m.labelW, m.gap, m.cellW
	end
	local labelW = math.floor(w * 0.24)
	local gap = 8
	local cellW = math.floor((w - labelW - (gap * (#COLUMNS - 1))) / #COLUMNS)
	return labelW, gap, cellW
end

local function getLayoutProfile(w, h)
	local profile = {
		headerFont = SMLSIZE,
		headerTextY = 0,
		headerLineY = 24,
		headerH = 30,
		rowFont = SMLSIZE,
		rowH = 42,
		rowLabelY = 10,
		cellTop = 5,
		afterHeaderGap = 6
	}

	if w >= 700 then
		profile.headerFont = SMLSIZE
		profile.headerTextY = 2
		profile.headerLineY = 32
		profile.headerH = 38
		profile.rowFont = SMLSIZE
		profile.rowH = 50
		profile.rowLabelY = 10
		profile.cellTop = 3
		profile.afterHeaderGap = 6
	elseif w < 560 then
		profile.headerFont = SMLSIZE
		profile.headerTextY = 0
		profile.headerLineY = 22
		profile.headerH = 26
		profile.rowFont = SMLSIZE
		profile.rowH = 40
		profile.rowLabelY = 9
		profile.cellTop = 4
		profile.afterHeaderGap = 4
	end

	return profile
end

local function getColumnTitle(i18n, key)
	if key == "p" then return pageText(i18n, "p") end
	if key == "i" then return pageText(i18n, "i") end
	if key == "d" then return pageText(i18n, "d") end
	if key == "f" then return pageText(i18n, "f") end
	if key == "o" then return pageText(i18n, "o") end
	if key == "b" then return pageText(i18n, "b") end
	return string.upper(key)
end

local function getRowTitle(i18n, key)
	if key == "roll" then return pageText(i18n, "roll") end
	if key == "pitch" then return pageText(i18n, "pitch") end
	if key == "yaw" then return pageText(i18n, "yaw") end
	return key
end

local function drawColumnHeader(children, x, y, w, i18n, layout)
	local labelW, gap, cellW = getGridMetrics(w)
	local headerFont = (layout and layout.headerFont) or MIDSIZE
	local headerTextY = (layout and layout.headerTextY) or 0
	local headerLineY = (layout and layout.headerLineY) or 28
	local headerH = (layout and layout.headerH) or 34

	children[#children + 1] = {
		type = "rectangle",
		x = x,
		y = y + headerLineY,
		w = w,
		h = 1,
		color = Palette.border,
		filled = true
	}

	for i = 1, #COLUMNS do
		local cellX = x + labelW + ((i - 1) * (cellW + gap))
		local headerText = getColumnTitle(i18n, COLUMNS[i])
		children[#children + 1] = {
			type = "label",
			x = cellX,
			y = y + headerTextY,
			w = cellW,
			text = headerText,
			color = Palette.text,
			font = headerFont,
			align = CENTER
		}
	end

	return headerH
end

local function addGroup(children, x, y, w, i18n, group, layout, canEdit)
	local labelW, gap, cellW = getGridMetrics(w)
	local rowH = (layout and layout.rowH) or 42
	local rowLabelFont = (layout and layout.rowFont) or MIDSIZE
	local rowLabelY = (layout and layout.rowLabelY) or 8
	local cellTop = (layout and layout.cellTop) or 4

	children[#children + 1] = {
		type = "label",
		x = x,
		y = y + rowLabelY,
		w = labelW - 8,
		text = getRowTitle(i18n, group.key),
		color = Palette.text,
		font = rowLabelFont
	}

	local cellY = y + cellTop
	for i = 1, #group.fields do
		local fieldKey = group.fields[i]
		local cellX = x + labelW + ((i - 1) * (cellW + gap))
		if fieldKey then
			children[#children + 1] = {
				type = "numberEdit",
				x = cellX,
				y = cellY,
				w = cellW,
				min = FIELD_LIMITS.min,
				max = FIELD_LIMITS.max,
				active = function()
					return true
				end,
				get = function()
					return clampInt(ui.config[fieldKey], FIELD_LIMITS.min, FIELD_LIMITS.max, 0)
				end,
				set = function(val)
					if not canEdit() then return end
					local nextValue = clampInt(val, FIELD_LIMITS.min, FIELD_LIMITS.max, 0)
					if ui.config[fieldKey] == nextValue then return end
					ui.config[fieldKey] = nextValue
					ui.dirty = true
				end,
				display = function(val)
					return tostring(tonumber(val) or 0)
				end
			}
		end
	end

	return rowH
end

function M.getHeaderActions()
	ensureDeps()
	return {
		save = true,
		reload = true,
		help = true,
		menu = true
	}
end


function M.onReload()
	Reader.reload(ui, RECORD)
	return false
end

-- MSP_SET_PID_TUNING carries no profile index: the board stores the record in whichever profile is
-- active when it arrives. A profile switch after the read therefore refuses Save until the page has
-- read the active profile; the second value is the reason the host shows.
function M.canSave()
	if not Reader then return false end
	return Reader.canSave(ui, RECORD)
end

function M.onSave()
	local ready, why = M.canSave()
	if not ready then return false, why or "loaded_data_missing" end
	return Reader.saveRecord(ui, RECORD, mergePids)
end

function M.wakeup(ctx)
	if not prepare() then return end
	if type(ui.runtime.syncHeaderTitle) == "function" then
		ui.runtime.syncHeaderTitle(ui.baseTitle, ctx and ctx.navButtons or nil)
	end
	Reader.wakeup(ui, RECORD, ctx and ctx.requestRebuild)
end

function M.getViewState(requestRebuild, i18n)
	if not prepare() then return "loading", 0 end
	return Reader.view(ui, RECORD, requestRebuild, pageText(i18n, "loading_message"), ui.baseTitle)
end

function M.build(ctx)
	local children = ctx.children
	local x = ctx.x
	local y = ctx.y
	local w = ctx.w
	local h = ctx.h or 200
	local i18n = ctx.i18n
	-- The profile the values on screen were read from; a pending edit keeps it after a switch.
	local profileDisplay = Reader.profile(ui, RECORD)
	local layout = getLayoutProfile(w, h)

	if type(ui.runtime) == "table" and type(ui.runtime.syncHeaderTitle) == "function" then
		ui.runtime.syncHeaderTitle(ui.baseTitle, ctx and ctx.navButtons or nil)
	end

	local sectionHeaderH = (Controls and Controls.STATIC_SECTION_H) or 38
	local cursorY = y
	if Controls and type(Controls.appendStaticSectionHeader) == "function" then
		local headingTitle = string.format("%s #%d", ui.baseTitle, profileDisplay)
		Controls.appendStaticSectionHeader(children, x, cursorY, w, headingTitle)
		cursorY = cursorY + sectionHeaderH
	end
	cursorY = cursorY + drawColumnHeader(children, x, cursorY, w, i18n, layout)
	cursorY = cursorY + layout.afterHeaderGap
	local visit, token = ui.runtime, ui.runtime.readToken
	local function canEdit()
		return Reader ~= nil and Reader.canEdit(ui, RECORD, visit, token)
	end
	for i = 1, #ROWS do
		cursorY = cursorY + addGroup(children, x, cursorY, w, i18n, ROWS[i], layout, canEdit)
	end

end

function M.onClose()
	if Common and Common.resetPageState then
		Common.resetPageState(ui, {
			tablesToWipe = { "runtime" }
		})
	else
		ui.dirty = false
		ui.runtime = nil
	end
	ui.loading = false
	ui.progress = 0
	ui.runtimeBase = nil
	ui.baseTitle = nil
	Controls = nil
	Common = nil
	Reader = nil
	t = nil
end

-- Asked before the page is left (ui/home.lua): true while an edit here is not saved.
function M.hasUnsavedChanges()
	return ui.dirty == true
end

return M
