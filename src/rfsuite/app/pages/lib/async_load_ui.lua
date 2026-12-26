local M = {}

-- Reached through the global the log module publishes rather than loaded here: this is a leaf
-- helper with no dependencies of its own and it should keep none. Absent logger, absent lines.
--
-- Which page a load belongs to is not known in this file -- the state table is built by begin()
-- and carries no id -- so these lines are read next to the `page ... -> ...` line that
-- ui/home.lua writes immediately before the page starts loading.
local function logf(level, fmt, ...)
  local Log = type(_G) == "table" and _G.rfsuite and _G.rfsuite.Log
  if type(Log) == "table" and type(Log.emitf) == "function" then
    pcall(Log.emitf, "rfsuite.page", level, fmt, ...)
  end
end

local function clamp01(v)
  local n = tonumber(v) or 0
  if n < 0 then return 0 end
  if n > 1 then return 1 end
  return n
end

function M.begin(state, nowSec, totalSteps, showOverlay)
  state.loading = true
  state.showLoadingOverlay = showOverlay == true
  state.loadingStartedAt = tonumber(nowSec) or 0
  state.done = 0
  state.total = math.max(0, tonumber(totalSteps) or 0)
  state.progress = 0
  state.errorMessage = nil
  state.errorDialogShown = nil
  logf("debug", "load begin steps=%d overlay=%s", state.total, tostring(state.showLoadingOverlay))
end

function M.stepDone(state)
  state.done = (tonumber(state.done) or 0) + 1
  local total = tonumber(state.total) or 0
  if total > 0 then
    state.progress = clamp01(state.done / total)
  else
    state.progress = 1
  end

  if total > 0 and state.done >= total then
    state.loading = false
    state.showLoadingOverlay = false
    logf("debug", "load done steps=%d", total)
    return true
  end

  return false
end

-- The block `loading_failed` actually lives in. This module is shared by four
-- pages, and each of them hands it a translator bound to its OWN block --
-- developer_api_tester, developer_msp_experiments, diagnostics_fblstatus and
-- diagnostics_info all carry `loading_failed` in both bundles, so in a source
-- run every one of the four already resolved it, through the caller's own `t`.
--
-- A packaged card is the case that was broken: it carries no bundle, so
-- `t(i18n, ...)` has nothing to look in and all four callers took the inline
-- English fallback. Naming the block is what lets the precompiler resolve the
-- key for every caller, and it names the block the translation is really in
-- rather than the caller's (#284).
local keyPrefix = "app.pages.diagnostics_info"

function M.fail(state, i18n, t, reason)
  local total = tonumber(state.total) or 0
  -- warn, and with the reason: this is the path that puts "Loading failed" on the screen, and
  -- until now the reason went into a label and nowhere else -- so a page that failed to load
  -- left the same record as one that never tried.
  logf("warn", "load FAILED after %d/%d step(s) reason=%s",
    tonumber(state.done) or 0, total, tostring(reason))
  state.done = total
  state.progress = 1
  state.loading = false
  state.showLoadingOverlay = false

  local prefix = t(i18n, "loading_failed", "Loading failed")
  if reason and reason ~= "" then
    state.errorMessage = prefix .. ": " .. tostring(reason)
  else
    state.errorMessage = prefix
  end

  state.errorDialogShown = nil
end

function M.isTimedOut(state, nowSec)
  if state.loading ~= true then return false end
  local started = tonumber(state.loadingStartedAt) or 0
  local timeoutSec = tonumber(state.loadingTimeoutSec) or 12
  return (tonumber(nowSec) or 0) - started >= timeoutSec
end

--- What the host draws in the page's place (getViewState, docs/reference/page-states.md): the progress of the read,
--- or why it failed until the pilot has read it. Nothing once the page can be drawn. `inPage`: a page with lines that need no
--- flight controller says a failed read itself, among them (appendFailure).
function M.viewState(state, i18n, t, message, requestRebuild, inPage)
  if state.loading and state.showLoadingOverlay then return "loading", state.progress, message end
  if inPage then return end
  if type(state.errorMessage) ~= "string" or state.errorMessage == "" then return end
  return "notice", t(i18n, "loading_failed", "Loading failed"), state.errorMessage, function()
    state.errorMessage = nil
    state.errorDialogShown = nil
    if type(requestRebuild) == "function" then requestRebuild() end
  end
end

--- Why the read failed, above the lines of the page. Answers the height it takes.
function M.appendFailure(children, x, y, w, state, color)
  if type(state.errorMessage) ~= "string" or state.errorMessage == "" then return 0 end
  local Controls = _G.rfsuite.require("ui/controls.lua")
  local height = Controls.estimateWrappedTextHeight(state.errorMessage, w - 6, SMLSIZE)
  children[#children + 1] = { type = "label", x = x, y = y, w = w - 6, h = height, text = state.errorMessage, color = color, font = SMLSIZE }
  return height + 8
end

function M.reset(state)
  state.loading = false
  state.showLoadingOverlay = false
  state.loadingStartedAt = 0
  state.progress = 0
  state.done = 0
  state.total = 0
  state.errorMessage = nil
  state.errorDialogShown = nil
end

return M
