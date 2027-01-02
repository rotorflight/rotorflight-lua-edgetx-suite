local M = {}

local PREF_PATH        = _G.rfsuite.paths.user .. "/preferences.lua"
-- Reload request file monitored by the dashboard widget via fstat size.
-- Uses a rotating byte counter (1..32 bytes) so changes are reliably detected
-- where fstat is available even without an RTC or when the INI byte-size doesn't change,
-- without ever consuming or deleting the file (which breaks multi-reader and drops armed events).
local RELOAD_REQ_PATH  = _G.rfsuite.paths.user .. "/reload.req"

local cachedModelPreferences = nil

local function logD(fmt, ...)
  local L = _G.rfsuite and _G.rfsuite.Log
  if L and type(L.emitf) == "function" then
    L.emitf("rfsuite.reload", "debug", fmt, ...)
  end
end

local function getModelPreferences()
  if cachedModelPreferences then
    return cachedModelPreferences
  end
  if _G.rfsuite and _G.rfsuite.require then
    cachedModelPreferences = _G.rfsuite.require("lib/model_preferences.lua")
    return cachedModelPreferences
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/model_preferences.lua", mode)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then
      cachedModelPreferences = mod
      return cachedModelPreferences
    end
  end
  return nil
end

local function bumpReloadCounter(userRoot)
  local MP = getModelPreferences()
  if MP and type(MP.bumpReloadCounter) == "function" then
    MP.bumpReloadCounter(userRoot)
    return
  end

  local targetPath = userRoot and (userRoot .. "/reload.req") or RELOAD_REQ_PATH
  local prevN = 0
  local n = 1
  if type(fstat) == "function" then
    local ok, info = pcall(fstat, targetPath)
    if ok and type(info) == "table" then
      prevN = (info.size or 0)
      n = (prevN % 32) + 1
    end
  end
  local f = io.open(targetPath, "w")
  if f then
    io.write(f, string.rep("x", n))
    io.close(f)
    logD("Preferences.bumpReloadCounter: wrote %d bytes (was %d) to %s", n, prevN, targetPath)
  else
    logD("Preferences.bumpReloadCounter: FAILED to open %s for write", targetPath)
  end
end

local function loadConfigStore()
  if _G.rfsuite and _G.rfsuite.require then
    return _G.rfsuite.require("lib/config_store.lua")
  end
  local mode = (_G.rfsuite and _G.rfsuite.loadMode) or "bt"
  local chunk = loadScript(_G.rfsuite.paths.core .. "/lib/config_store.lua", mode)
  if not chunk then return nil end
  local ok, mod = pcall(chunk)
  if ok and type(mod) == "table" then return mod end
  return nil
end

-- The one place the radio-wide settings are declared: a section's `keys` carry the defaults
-- and are written on every save, `optional` names a key that exists in the file only once
-- something has set it, and an `open` section keeps the keys it is handed even though no
-- schema can name them. Anything a save is handed that is declared nowhere here is dropped,
-- which is how a key outliving the code that read it leaves the file again.
local SCHEMA = {
  general = {
    keys = {
      -- safety & prompts
      save_confirm                 = true,
      save_armed_warning           = true,
      reload_confirm               = true,
      -- appearance: "light" or "dark" (widgets/dashboard/menu_look.lua)
      color_scheme                 = "light",
      -- "card" or "rotary"; for now the dashboard's quick menu reads it
      menu_style                   = "card",
      -- preview features
      preview_setup_wizard         = false,
      preview_inflight_tuning      = false,
      -- development
      developer_tools              = false,
      show_header_memory           = false,
      enable_serial_debug          = false,
      log_to_card                  = false,
      log_runs                     = 10,
      debug_level                  = "off",
    },
    -- `user_level`: "beginner", "intermediate" or "advanced", how much of the menu shows (M.userLevel below). Without
    -- a default, so the file says whether the pilot ever chose one.
    -- `syncname`, `syncparams`: read by the connect tasks that copy the craft's name and parameters onto the radio, and
    -- written by Setup > Model. They carry no default because neither is a setting of the
    -- radio's: absence is the same as off, and seeding them would write a flag into every
    -- pilot's file for a feature most of them never turn on.
    optional = { "user_level", "syncname", "syncparams" },
  },
  localizations = {
    keys = {
      temperature_unit = 0,
      altitude_unit    = 0,
    },
    -- `language` carries no default on purpose. Absence of the key means "auto":
    -- system_locale.lua then falls through to the baked package locale (release builds) or
    -- to getGeneralSettings() (source / simulator). It appears only once the pilot has made
    -- an explicit choice in Settings > Localization.
    optional = { "language" },
  },
  audio_events = {
    keys = {
      arming_flags = true,
      governor_state = true,
      voltage_alert = true,
      pack_not_full = false,
      pack_not_full_margin = 0,
      pid_profile = true,
      rate_profile = true,
      esc_temperature = false,
      esc_threshold = 90,
      esc_critical = 110,
      mcu_temperature = false,
      mcu_threshold = 80,
      mcu_critical = 95,
      lq_alert = false,
      lq_warn = 70,
      lq_critical = 50,
      adjustment_events = false,
      fuel_alerts = true,
      battery_profile = true,
      model_announcement = false,
      initial_fuel = true,
    },
    -- The keys above are what a fresh install starts with. The full set the announcement pages
    -- offer is larger and partly built in a loop -- one enable per governor state -- and it is
    -- declared where it is offered, in app/pages/settings/audio/events/. This section therefore
    -- keeps what it is handed rather than holding a second copy of that list.
    open = true,
  },
  audio = {
    keys = {
      -- WAV volume level passed to playFile / playNumber in the Callout level mode. 0 = radio
      -- default, 1..5 = every RFSuite callout at that explicit level.
      level                = 0,
      -- The connected-only switch of a file written before `connected_only` existed: `level`
      -- applied only while a model is connected. Read only while `connected_only` is absent.
      level_connected_only = false,
      -- Global variable that carries the master level in the Master volume mode. 0 = off (the
      -- default); otherwise 1..15 (the GV slot on the radio; 9 on most boards). With a matching
      -- input, logical switch and special function on the model, this lets the suite override
      -- the pot while flying and release it on disconnect.
      master_gvar          = 0,
      -- The master level written to the GVAR outside a raised stretch (below).
      master_normal        = 80,
      -- The master level written to the GVAR right before a critical announcement plays and
      -- for a few seconds after the last one (lib/audio.lua, BOOST_SECONDS), for the alarms whose
      -- Raise Volume switch is on under Settings > Audio > Events.
      master_alert         = 100,
    },
    -- `volume_mode` (0 off, 1 callout level, 2 master volume) and `connected_only` (for either
    -- mode) carry no default on purpose: a file without them is read the way the suite used
    -- `level` and `master_gvar` before the page offered one mode, and lib/audio_volume.lua is
    -- where that reading lives. The page writes `volume_mode` on its first save, `connected_only` once
    -- it is set or saved in one of the two modes.
    optional = { "volume_mode", "connected_only" },
  },
  flightlog = {
    keys = {
      -- Off by default, and deliberately so: a suite that starts writing files to every pilot's
      -- card without being asked has made a decision that is the pilot's.
      enabled = false,
      -- An arm shorter than this is a check rather than a flight, and reaches neither the log
      -- nor a battery's cycle count. 0 logs every arm.
      min_seconds = 30,
      -- A pick also moves the flight controller onto that pack's battery profile. Off by
      -- default and deliberately so: it writes to the board, and which profile a pack belongs
      -- to is a statement the pilot makes in the registry rather than one this suite can infer.
      set_fc_profile = false,
    },
  },
  -- The radio's half of the in-flight tuning overlay: what is true of this transmitter whatever
  -- is plugged into it. The machine's half -- which parameters its flight controller offers,
  -- how far one press moves them, which PID profile is the undo -- is in the per-model store.
  -- Off by default, like every preview surface: see app/pages/settings/dashboard/inflight.
  inflight = {
    -- On or off is one key per radio model (`on_<model file>`, see M.settleInflight), written only while
    -- on. `enabled` is what the widget reads, worked out from that key at every load and never stored.
    retired = { "enabled" },
    -- Everything else the transmitter's half holds -- the channel and
    -- global-variable pair and the trim assignment -- is declared and
    -- defaulted by widgets/dashboard/inflight/setup.lua, which states that the radio half is
    -- duplicated nowhere. Keeping the section open is what honours that.
    open = true,
  },
  dashboard = {
    keys = {
      theme_preflight = "system/default",
      -- Phase overrides on top of the theme above, read only while theme_per_phase is on.
      theme_inflight = "nil",
      theme_postflight = "nil",
      theme_per_phase = false,
    },
    -- Whether models may override the theme and its settings on this radio. Without a default,
    -- because an absent switch allows what a card written before it already stores per model
    -- (app/pages/settings/dashboard/lib.lua).
    -- `quick_menu`: the entries of the widget's quick menu and their order, as the pilot set them
    -- on Settings > Dashboard > Quick Settings. Absent means the menu's default; the empty string is
    -- a menu the pilot has emptied (widgets/dashboard/quick_menu_order.lua).
    -- `key_*`: the fullscreen keys, as the pilot set them on Settings > Dashboard > Keys. Absent
    -- means the key's default (widgets/dashboard/keys.lua).
    -- `standby_intro_seen`: the first-start tile has been read on this radio; written by the widget
    -- at the first change to full screen. Absent means it still shows.
    optional = {
      "model_overrides", "quick_menu", "key_page_down", "key_page_up", "key_mdl", "key_sys", "key_tele",
      "standby_layout", "standby_intro_seen",
    },
    -- A theme's own configuration is stored here under keys built from the theme's path
    -- (app/pages/settings/dashboard/lib.lua), so the set of key names is not knowable from
    -- a schema and the section keeps whatever it is handed.
    open = true,
    -- Keys nothing reads any more. An open section would carry them for the life of the card
    -- otherwise: two the suite never read, and the switch the standby screen used to have.
    retired = { "theme_config_target", "connection_guard", "standby_enabled" },
  },
  -- Written by nothing: the developer pages and the tool's start (`precompile`, ui/home.lua) read
  -- it so that a value can be put there by hand.
  -- Declared so that such a value is not thrown away by the next save.
  developer = { open = true },
}

-- How many of the menu's entries show: an entry carries the lowest level that shows it (`minLevel` in
-- app/manifest.lua), and one without it shows on all of them.
local USER_LEVELS = { beginner = 1, intermediate = 2, advanced = 3 }

--- The pilot's level by its number. Beginner until one is saved, on a new radio and after an update
--- alike. Where the card holds settings that could not be read, or that are broken, the level is not
--- known and nothing is hidden: M.load marks such a table with `levelUnknown`. The mark is no section of
--- the schema, so no save writes it, and a level the pilot saves counts in its place.
function M.userLevel(prefs)
  local general = type(prefs) == "table" and prefs.general or nil
  if type(general) ~= "table" then return USER_LEVELS.advanced end
  local level = USER_LEVELS[string.lower(tostring(general.user_level))]
  return level or (prefs.levelUnknown and USER_LEVELS.advanced) or USER_LEVELS.beginner
end

-- Asked for again where it could not be loaded: this module stays for the whole session, and one pass stopped by the
-- instruction limit under the load would leave the settings unread until the radio starts again.
local ConfigStore, store
local function getStore()
  if not store then
    ConfigStore = loadConfigStore()
    store = ConfigStore and ConfigStore.new({ name = "preferences", schema = SCHEMA })
  end
  return store
end
getStore()

-- What is answered when lib/config_store.lua could not be loaded at all -- a truncated install,
-- a card pulled mid-read. The empty table this used to answer with is the worst of both: every
-- caller that reaches rfsuite.preferences.general or .flightlog indexes nil and raises, at a
-- point that says nothing about why. The schema is right here, so a section per section of it
-- with its declared keys costs one walk and leaves every reader something to read.
local function schemaDefaults()
  local out = {}
  for name, spec in pairs(SCHEMA) do
    local section = {}
    local keys = spec.keys
    if keys then
      for k, v in pairs(keys) do section[k] = v end
    end
    out[name] = section
  end
  return out
end

-- Said at error level and not swallowed: the suite is running on its built-in answers, nothing
-- the pilot changes will be kept, and there is no other sign of it on the screen.
local function reportNoStore(what)
  local L = _G.rfsuite and _G.rfsuite.Log
  if L and type(L.emitf) == "function" then
    L.emitf("rfsuite.preferences", "error",
      "%s: lib/config_store.lua could not be loaded -- the built-in settings are used and nothing is saved",
      tostring(what))
  end
end

-- Puts the freshly read settings where the log looks for its level, and ONLY where nothing has
-- put a table there yet.
--
-- Every host of the suite assigns the answer of this function to rfsuite.preferences within a
-- line or two of asking for it, so on a first load this publishes the same table a moment early
-- and nothing observable changes. A state that already has one is left alone: a reload is the
-- caller's to adopt, and publishing it here would hand the widgets a new settings table before
-- the code that asked for it had decided to keep it.
local function publishIfUnclaimed(prefs)
  if type(_G) ~= "table" then return end
  local root = _G.rfsuite
  if type(root) ~= "table" then return end
  if root.preferences == nil then
    root.preferences = prefs
  end
end

-- The store's messages, written now that the level gate has something to read.
--
-- Log.emit rather than emitf: the text is already formatted, and a file name carrying a percent
-- sign would be read as a format directive by the second one.
local function emitDeferred(messages)
  if type(messages) ~= "table" then return end
  local L = _G.rfsuite and _G.rfsuite.Log
  if type(L) ~= "table" or type(L.emit) ~= "function" then return end
  for i = 1, #messages do
    pcall(L.emit, "rfsuite.config", messages[i].text, messages[i].level)
  end
end

function M.getPath(safeId)
  local mcuId = safeId
  if not mcuId and type(_G) == "table" and _G.rfsuite and _G.rfsuite.session then
    mcuId = _G.rfsuite.session.mcu_id
  end
  local MP = getModelPreferences()
  if MP and type(MP.preferencesPath) == "function" then
    return MP.preferencesPath(mcuId)
  end
  return PREF_PATH
end

-- The declared defaults, without touching the card. Callers that need them -- ui/preferences.lua
-- is one -- ask for them here rather than keeping a copy of their own.
function M.defaults()
  if not getStore() then return schemaDefaults() end
  return store:defaults()
end

--- The declared defaults, marked as settings that were not read from the file: what a host answers
--- where the load raised or answered nothing, so that no save writes them over the file (M.save).
--- `reason` is the mark's text, for the log.
function M.unreadDefaults(reason)
  local out = M.defaults()
  out.loadError = reason or "not read"
  out.levelUnknown = true
  return out
end

-- pcall for a read whose failure means "off" or "none". The radio's instruction limit is no such failure: it is raised
-- once in a call, and what it stopped goes through the second time.
local function read(fn, ...)
  local ok, answer = pcall(fn, ...)
  if not ok and type(answer) == "string" and string.find(answer, "CPU limit", 1, true) then return pcall(fn, ...) end
  return ok, answer
end

-- One question at a load: the module is let go again. The switch of a deleted model is forgotten with it, on the card with
-- the next save: from then on it stays off, also once the deleted folder has been emptied. No answer leaves it as it was.
local function deletedSince(section, file)
  local noted = section["gone_" .. file]
  local root = _G.rfsuite
  if noted == nil or not (root and root.require) then return false end
  local ok, mod = read(root.require, "lib/deleted_model.lua")
  local gone = ok and type(mod) == "table" and mod.since(file, noted, true)
  if root.clearModule then root.clearModule("lib/deleted_model.lua") end
  if gone then section["on_" .. file], section["gone_" .. file] = nil, nil end
  return gone
end

--- Whether in-flight tuning is on for one radio model. The key `on_<model file>` holds the model's
-- name as it was when the pilot switched tuning on. EdgeTX gives a new model the file name of a
-- deleted one, and Companion renumbers the files when models are added or removed, so the file alone
-- can name another model later: it counts as on only while the name matches too. A renamed model is
-- off until it is switched on again; a value from before the name was stored (`true`) counts as off.
-- A new model can carry the name as well, as those from one template do: `gone_<model file>` tells whether the
-- model was deleted since, asked only where the name matches (lib/deleted_model.lua).
--
-- While a connected craft's name stands in the model's place (onconnect/tasks/model_name_sync.lua),
-- lib/model_name_store.lua holds the name it replaced. That store is read only when the names differ,
-- so an ordinary match costs no file read.
function M.inflightOn(section, info)
  if type(section) ~= "table" or type(info) ~= "table" then return false end
  local file = info.filename
  if type(file) ~= "string" or file == "" then return false end
  local stamp = section["on_" .. file]
  if type(stamp) ~= "string" then return false end
  local name = type(info.name) == "string" and info.name or ""
  if stamp == name then return not deletedSince(section, file) end
  local NameStore = nil
  if _G.rfsuite and _G.rfsuite.require then
    local ok, mod = read(_G.rfsuite.require, "lib/model_name_store.lua")
    if ok and type(mod) == "table" then NameStore = mod end
  end
  if NameStore == nil or type(NameStore.pending) ~= "function" then return false end
  local ok, own = read(NameStore.pending)
  return ok and own == stamp and not deletedSince(section, file)
end

--- Whether in-flight tuning is on for the selected radio model, as the one flag its readers look at. A
-- radio model change starts the widget again, so this is settled at each load.
function M.settleInflight(prefs)
  local section = type(prefs) == "table" and prefs.inflight or nil
  if type(section) ~= "table" then return end
  local ok, info = read(function() return model.getInfo() end)
  section.enabled = ok and M.inflightOn(section, info) or false
end

--- Reads the radio-wide settings. Answers the table and whether the file was there; the table
--- is usable either way, and a corrupt file gives the declared defaults and a logged error.
---
--- Every section the schema declares is present in the answer whatever happened, because the
--- callers read `preferences.general.<key>` without asking first and a missing section raises
--- where a wrong value would only misbehave.
function M.load()
  if not getStore() then
    reportNoStore(PREF_PATH)
    local out = schemaDefaults()
    -- As below: a save that finds the store loaded by then must not write these over the file.
    out.loadError = "lib/config_store.lua could not be loaded"
    out.levelUnknown = true
    return out, false
  end
  local path = M.getPath()

  -- The store is told to hand its messages back rather than write them, because on the first
  -- load of a Lua state there is nothing yet that would print them. The log's level gate reads
  -- rfsuite.preferences.general.debug_level, and while that field is absent it answers "off"
  -- and refuses every line at every level -- and this very call is what fetches it. So the one
  -- report that matters most, the error saying a broken settings file was replaced by the
  -- declared defaults, was the one report that never appeared.
  local opts = { messages = {} }

  -- A card written by an earlier release carries the former format. Bringing it across is a
  -- one-off, and after it the probe below costs one failed open. It happens only in a Lua state
  -- that is yielded rather than cut off at an instruction count, so this call does nothing in a
  -- widget; there the load below reads the former file into memory instead and writes nothing.
  store:migrate(path, ConfigStore.legacyPath(path), opts)
  local prefs, info = store:load(path, opts)
  -- Settings that were not read from the file are marked. A mark is no section of the schema, so a save
  -- never writes it.
  --   loadError     the card holds the file and did not give it just now, or the instruction limit
  --                 stopped the read inside the store: these are the declared defaults, or an older copy,
  --                 and no save writes them over the file (M.save below). A file that is there and
  --                 broken gets none: it will not read any better later, and a save repairs it.
  --   absentAtLoad  no file was found: a fresh card, or one that did not list the file just now. Such
  --                 a table is saved as long as the card still has none; the dashboard reads the file again
  --                 once the card lists it with content (widgets/dashboard/runtime.lua). A text instead of
  --                 true: the unfinished file this table was read from, or that a save of it began
  --                 to write (M.save below). A file that holds just that is no pilot's and is written over.
  --                 Only where it is true is this a new radio, whose first file carries Beginner (M.save).
  if info.unread then
    prefs.loadError = "the file could not be read"
  elseif info.error and string.find(info.error, "CPU limit", 1, true) then
    prefs.loadError = info.error
  elseif info.unsettled then
    prefs.absentAtLoad = info.unsettled
  elseif not info.found and not info.legacy then
    prefs.absentAtLoad = true
  end
  if info.unread or info.error then prefs.levelUnknown = true end
  M.settleInflight(prefs)

  publishIfUnclaimed(prefs)
  emitDeferred(opts.messages)

  return prefs, info.found
end

-- The install carries no directory entries, so /SCRIPTS/RFSUITE/user exists on a card
-- only because a file was unpacked into it, and io.open(path, "w") does not create a missing
-- parent. Without this, the first save on such a card fails and every setting the pilot
-- changed is lost with it.
--
-- mkdir() is a bare global of the firmware's filesystem library, not a member of os: there is
-- no os table in this Lua at all, so a guard on os.mkdir can never be true. The shape follows
-- app/pages/logs/graph.lua, which tests fstat() the same way. mkdir() creates one level at a
-- time, so the tools root goes first.
local function makeDir(path)
  if type(mkdir) ~= "function" then return end
  if type(path) ~= "string" or path == "" then return end
  pcall(mkdir, path)
end

local function ensureUserDir(targetPath)
  local userRoot = string.match(targetPath or M.getPath(), "^(.*)/[^/]+$")
  if not userRoot then return end
  makeDir(string.match(userRoot, "^(.*)/[^/]+$"))
  makeDir(userRoot)
end

-- Why `prefs` may not be written over the file at `path`, or nil where it may. The whole file is
-- written, so settings that were not read from it would take the place of those it holds: M.load
-- marks them with `loadError`. The same holds where none was found then and the card lists one now. Every other table is
-- written as it always was.
local function refusal(prefs, path)
  if type(prefs) == "table" and prefs.loadError == nil then
    if not prefs.absentAtLoad or not store:appeared(path, prefs.absentAtLoad) then return nil end
    prefs.loadError = "listed by the card only after the settings were read"
    prefs.levelUnknown = true
  end
  local L = _G.rfsuite and _G.rfsuite.Log
  if L and type(L.emitf) == "function" then
    L.emitf("rfsuite.preferences", "warn", "save refused for %s: its settings were not read", tostring(path))
  end
  return "unread"
end

--- Whether a save of `prefs` would be refused as "unread", for a caller that writes another file first.
function M.unread(prefs)
  return getStore() ~= nil and refusal(prefs, M.getPath()) ~= nil
end

--- Writes the radio-wide settings and tells the widgets that they changed. What is written is
--- the schema above, so a key nothing declares any more leaves the file here. Settings that were
--- not read from the file are refused with "unread" and nothing is written.
function M.save(prefs)
  if not getStore() then
    reportNoStore(PREF_PATH)
    return false, "unavailable", "refused"
  end
  local path = M.getPath()
  local why = refusal(prefs, path)
  if why then return false, why, "refused" end
  -- The first file of a new radio, whoever writes it: its pilot has only ever seen the Beginner menu, which
  -- a file without a level would pass off as an update (ui/home.lua). That the card holds no file by now
  -- either, refusal has just asked. Before the text is made below. An unfinished file (a text, M.load) may be
  -- an older release's and says itself whether a level was chosen.
  if prefs.absentAtLoad == true and type(prefs.general) == "table" and prefs.general.user_level == nil then
    prefs.general.user_level = "beginner"
    local L = _G.rfsuite and _G.rfsuite.Log
    if L and type(L.emitf) == "function" then L.emitf("rfsuite.preferences", "info", "first settings file of this radio, user level beginner") end
  end
  ensureUserDir(path)

  -- The mark follows the card as the save goes, not behind it, since a pass can be stopped in between. Once the unfinished
  -- file has taken its name, the settings read from it are the file's. From the opening of the temporary name on, what this
  -- save writes there, whole, is its own.
  local opts = nil
  if prefs.absentAtLoad then
    local body = store:serialize(prefs)
    opts = { body = body, placed = function(name)
      if name == "temporary" then
        prefs.absentAtLoad = prefs.absentAtLoad and body
      elseif prefs.absentAtLoad ~= true then
        prefs.absentAtLoad = nil
      end
    end }
  end
  local ok, err, disposition = store:save(path, prefs, opts)
  if ok then prefs.absentAtLoad = nil end
  if not ok then
    logD("Preferences.save: FAILED to write %s: %s", path, tostring(err))
    return false, err, disposition
  end

  -- Signal the dashboard widget that preferences have changed via rotating
  -- sequence length in reload.req. Multi-reader safe, armed-safe, and independent
  -- of RTC timestamp or file size equality.
  local userRoot = string.match(path, "^(.*)/[^/]+$")
  bumpReloadCounter(userRoot)
  logD("Preferences.save: saved to %s", path)

  return true
end

return M
