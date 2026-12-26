-- The alerts setup assistant: the suite's alarms and announcements, one pilot topic at a time.
--
-- Every row it shows is a row of a page under Settings > Audio > Events, drawn by that page's own
-- code (category_page.lua, `onlyKeys`) and saved by that page's own save. So a label, a range,
-- a greyed row or the per-model rule for a temperature limit cannot differ between the two
-- places. The assistant decides only the ORDER: the topic's switches first, then the levels of
-- each alarm that is on, then how its alarms repeat. It keeps nothing of its own on the card.
--
-- The steps are loaded one at a time from steps/, and the Events pages they use are made when a
-- step opens and dropped when it closes.

local BASE = _G.rfsuite.paths.core .. "/"

local function loadModule(path)
  local chunk = assert(loadScript(BASE .. path, "t"))
  return chunk()
end

local Common = nil
local t = nil
local CardFlow = loadModule("app/pages/wizards/card_flow.lua")

local function ensureT()
  if not Common then Common = loadModule("app/pages/settings/common.lua") end
  if not t then t = Common.pageT("alerts_setup") end
end

local function log(level, message)
  local Log = _G.rfsuite and _G.rfsuite.Log
  if Log and type(Log.emit) == "function" then
    pcall(Log.emit, "rfsuite.alerts_setup", message, level)
  end
end

-- Menu order. The titles are drawn by this file, so their keys resolve in its own block.
local STEPS = {
  { path = "app/pages/alerts_setup/steps/battery.lua", labelKey = "step_battery", labelFallback = "Battery" },
  { path = "app/pages/alerts_setup/steps/link.lua", labelKey = "step_link", labelFallback = "Link" },
  { path = "app/pages/alerts_setup/steps/esc.lua", labelKey = "step_esc", labelFallback = "ESC & Temps" },
  { path = "app/pages/alerts_setup/steps/states.lua", labelKey = "step_states", labelFallback = "Flight States" },
  { path = "app/pages/alerts_setup/steps/connect.lua", labelKey = "step_connect", labelFallback = "Connect & Switching" },
}

local function stepOfMenuId(menuId)
  if menuId == "alerts_setup_page" then return "complete" end
  local n = type(menuId) == "string" and tonumber(string.match(menuId, "^alerts_setup_step_(%d%d)_page$"))
  if n and n >= 1 and n <= #STEPS then return n end
  return nil
end

-- One step's state: the Events pages it draws from, made when it opens.
local function openStep(index, ctx)
  ensureT()
  local spec = loadModule(STEPS[index].path)
  local CategoryPage = loadModule("app/pages/settings/audio/events/category_page.lua")
  local pages = {}
  local function eventsPage(section)
    local p = pages[section]
    if not p then
      p = CategoryPage.new(section)
      pages[section] = p
    end
    return p
  end
  local preferences = ctx.preferences
  local function value(section, key)
    return eventsPage(section).value(preferences, key)
  end

  -- Whether an entry of `behaviour` has a card: one of the alarms it is for is on.
  local function applies(b)
    for m = 1, #b.when do
      if value(b.when[m][1], b.when[m][2]) == true then return true end
    end
    return false
  end

  -- Whether a control was used since the last save. An Events page marks itself changed after it has taken
  -- the value, and the radio can stop it in between (the CPU limit); this is set before.
  local touched = false

  -- A block drawing some rows of one Events page. `names` gives a row a label of the topic's own.
  local function rows(section, keys, names)
    local only = {}
    for i = 1, #keys do only[keys[i]] = true end
    return {
      draw = function(children, y, c)
        -- The page builds its rows as on its own screen, and the frame puts them into the card's
        -- columns. No `?`: what a row is for is said on the card.
        local built = {}
        eventsPage(section).build(setmetatable({ children = built, x = 0, y = 0, onlyKeys = only, onlyList = keys,
          embedded = true, noHelp = true }, { __index = c }))
        -- The screen stands until the next one is built, so a control can still report a change after
        -- the topic is closed. It is dropped: the Events page behind it has let go of its state.
        for i = 1, #built do
          local set, switch = built[i].set, built[i].type == "toggle"
          if set then
            built[i].set = function(...)
              if not pages[section] then return end
              -- Nor on a card the pilot has left for one that is not drawn yet.
              if c.stands and not c.stands() then
                if c.requestRebuild then c.requestRebuild() end
                return
              end
              touched = true
              set(...)
              -- A switch can add or take cards, which the Events page knows nothing of.
              if switch and c.requestRebuild then c.requestRebuild() end
            end
          end
        end
        if names then
          local row = 0
          for i = 1, #built do
            if built[i].type == "label" then
              row = row + 1
              built[i].text = names[row] or built[i].text
            end
          end
        end
        return c.frame.placeRows(children, c.metrics, c.palette, built, y)
      end
    }
  end

  -- A line of the assistant's own text under a row.
  -- `h` is the height the cards were packed with and `text` carries the line breaks it was measured
  -- with (layout.noteH, once per width), so a draw does not measure the text again.
  local function note(h, text)
    return { draw = function(children, y, c) return c.frame.appendText(children, c.metrics, c.palette, text, y, h) end }
  end

  local step = {}

  -- The step's own texts, looked up once while the step is open: the cards are worked out again on
  -- a switch's change, and the keys are the steps' own fields, which the packager cannot resolve.
  local texts = {}
  local function text(key, fallback)
    local v = texts[key]
    if v == nil then
      v = t(ctx.i18n, key, fallback)
      texts[key] = v
    end
    return v
  end

  -- Cards hold what fits on the screen without scrolling (a topic's rows are
  -- spread over several cards rather than scrolled). A group -- one switch and its sentence, or one
  -- alarm's levels under its name -- is kept together where it fits; an alarm whose levels do not
  -- fit on one card goes on over the next. Consecutive rows of one Events page are drawn by one
  -- build of that page.
  -- Consecutive rows of one Events page are one build of that page, in the card's order (the
  -- page draws an `onlyList` in the order given); a note between them starts a new block.
  local function blocksOf(items, layout)
    local blocks, run, runSection, names = {}, nil, nil, nil
    local function flush()
      if run then blocks[#blocks + 1] = rows(runSection, run, names) end
      run, runSection, names = nil, nil, nil
    end
    for i = 1, #items do
      local it = items[i]
      if it.text then
        flush()
        blocks[#blocks + 1] = note(layout.noteH(it.text))
      else
        if runSection ~= it.section then flush(); run, runSection = {}, it.section end
        run[#run + 1] = it.key
        if it.name then names = names or {}; names[#run] = it.name end
      end
    end
    flush()
    return blocks
  end

  local function heightOf(layout, it)
    if it.text then return (layout.noteH(it.text)) end
    return layout.rowH
  end

  -- Packs groups (lists of items) into pages of `layout.bodyH` less `reserved`; `perCard` caps how
  -- many groups share one card. Returns lists of items, one per card.
  local function pack(layout, groups, perCard, reserved)
    local room = layout.bodyH - (reserved or 0)
    local pagesOut, cur, curH, curGroups = {}, {}, 0, 0
    local function close()
      if #cur > 0 then pagesOut[#pagesOut + 1] = cur end
      cur, curH, curGroups = {}, 0, 0
    end
    for g = 1, #groups do
      local group = groups[g]
      local head = group.head or {}
      local hh, gh = 0, 0
      for i = 1, #head do hh = hh + heightOf(layout, head[i]) end
      for i = 1, #group do gh = gh + heightOf(layout, group[i]) end
      gh = gh + hh
      if #cur > 0 and (curH + gh > room or curGroups >= perCard) then close() end
      for i = 1, #head do cur[#cur + 1] = head[i] end
      curH = curH + hh
      if gh <= room then
        for i = 1, #group do cur[#cur + 1] = group[i] end
        curH, curGroups = curH + gh - hh, curGroups + 1
      else
        -- Taller than a card on its own: its rows go on over as many cards as they need, each
        -- card under the group's name and explanation again.
        local i = 1
        while i <= #group do
          -- A row and the rows after it that it frees go on a card together.
          local last, h, keys = i, heightOf(layout, group[i]), { [group[i].key or ""] = true }
          while last < #group do
            local it = group[last + 1]
            local on = it.key and eventsPage(it.section).freedBy(it.key)
            if not (on and keys[on]) then break end
            last, h, keys[it.key] = last + 1, h + heightOf(layout, it), true
          end
          if curH > hh and curH + h > room then
            close()
            for k = 1, #head do cur[#cur + 1] = head[k] end
            curH = hh
          end
          if hh + h > room then
            log("warn", "a row does not fit a card with its explanation: " .. tostring(group[i].key or "note"))
          end
          for k = i, last do cur[#cur + 1] = group[k] end
          curH, i = curH + h, last + 1
        end
        curGroups = perCard
      end
    end
    close()
    return pagesOut
  end

  local function firstKey(items)
    for i = 1, #items do if items[i].key then return items[i].key end end
    return "text"
  end

  -- The cards depend on which switches are on and on the screen; worked out again only when
  -- one of those changed, since every build, every switch change and every Next asks for them.
  local lastSig, lastCards = nil, nil
  local function signature(layout)
    local parts = { tostring(layout.bodyH), tostring(layout.width) }
    for i = 1, #spec.switches do
      parts[#parts + 1] = tostring(value(spec.switches[i].section, spec.switches[i].key))
    end
    for i = 1, #spec.levels do
      parts[#parts + 1] = tostring(value(spec.levels[i].section, spec.levels[i].alarm))
    end
    return table.concat(parts, ",")
  end

  local buildCards

  -- A card's blocks are made when the card is drawn, not when the cards are worked out: a step
  -- works out all of its cards and shows one.
  local function card(id, title, items, layout)
    return setmetatable({ id = id, title = title, items = items }, { __index = function(c, k)
      if k ~= "blocks" then return nil end
      local blocks = blocksOf(items, layout)
      rawset(c, "blocks", blocks)
      return blocks
    end })
  end

  -- Every text the cards would carry as things stand, for the flow to measure before it works the
  -- cards out (over several passes where there are many).
  -- The line a switches card opens with. A literal call, which the packager resolves.
  local function leadText()
    return t(ctx.i18n, "lead_switches", "Switch on what you want to hear. Some alarms get a card with their levels.")
  end

  function step.texts()
    local list = { leadText() }
    for i = 1, #spec.switches do
      local s = spec.switches[i]
      if s.what then list[#list + 1] = text(s.what.labelKey, s.what.labelFallback) end
      if s.why then list[#list + 1] = text(s.why.labelKey, s.why.labelFallback) end
    end
    for i = 1, #spec.levels do
      local lv = spec.levels[i]
      if value(lv.section, lv.alarm) == true then
        if lv.explain then list[#list + 1] = text(lv.explain.labelKey, lv.explain.labelFallback) end
      end
    end
    for i = 1, #spec.behaviour do
      local explain = spec.behaviour[i].explain
      if explain then list[#list + 1] = text(explain.labelKey, explain.labelFallback) end
    end
    return list
  end

  function step.cards(layout)
    local sig = signature(layout)
    if sig == lastSig and lastCards then return lastCards end
    lastSig, lastCards = sig, buildCards(layout)
    return lastCards
  end

  buildCards = function(layout)
    local cards = {}

    -- 1. Which of the topic's alarms and announcements the pilot wants to hear.
    local groups = {}
    for i = 1, #spec.switches do
      local s = spec.switches[i]
      local name = s.name
      local group = { { section = s.section, key = s.key, name = name and text(name.labelKey, name.labelFallback) } }
      local why = s.why
      local what = s.what
      if what then group[#group + 1] = { text = text(what.labelKey, what.labelFallback) } end
      if why then group[#group + 1] = { text = text(why.labelKey, why.labelFallback) } end
      groups[#groups + 1] = group
    end
    local switchTitle = t(ctx.i18n, "card_switches", "Choose")
    -- Every switches card opens with the same line, so its height is not there for the switches.
    local lead = { text = leadText() }
    local packed = pack(layout, groups, math.huge, (layout.noteH(lead.text)))
    for i = 1, #packed do
      local id = "switches:" .. firstKey(packed[i])
      table.insert(packed[i], 1, lead)
      cards[#cards + 1] = card(id, switchTitle, packed[i], layout)
    end

    -- 2. The levels of each alarm that is on, one alarm to a card: the card is named after it and
    -- opens with what its values mean.
    groups = {}
    for i = 1, #spec.levels do
      local lv = spec.levels[i]
      if value(lv.section, lv.alarm) == true then
        local group = { head = {} }
        -- What the alarm's values mean, in visible text: the assistant has no `?`.
        local explain = lv.explain
        if explain then group.head[#group.head + 1] = { text = text(explain.labelKey, explain.labelFallback) } end
        for k = 1, #lv.keys do group[#group + 1] = { section = lv.section, key = lv.keys[k], alarm = lv } end
        groups[#groups + 1] = group
      end
    end
    packed = pack(layout, groups, 1)
    for i = 1, #packed do
      local items = packed[i]
      local lv = nil
      for k = 1, #items do if items[k].alarm then lv = items[k].alarm; break end end
      cards[#cards + 1] = card("levels:" .. firstKey(items), text(lv.labelKey, lv.labelFallback), items, layout)
    end

    -- 3. How the alarms that are on repeat and whether they buzz: one card per Events page, under what
    -- its rows do. Where a topic has two of them, the card's name says whose they are.
    groups = {}
    local last = nil
    for k = 1, #spec.behaviour do
      local b = spec.behaviour[k]
      if applies(b) then
        local group = last
        if b.labelKey or not group then
          group = { head = {}, name = b.labelKey and text(b.labelKey, b.labelFallback) }
          groups[#groups + 1], last = group, group
        end
        local explain = b.explain
        if explain then group.head[#group.head + 1] = { text = text(explain.labelKey, explain.labelFallback) } end
        for n = 1, #b.keys do group[#group + 1] = { section = b.section, key = b.keys[n] } end
      end
    end
    local behaviourTitle = t(ctx.i18n, "card_behaviour", "Repeat")
    for g = 1, #groups do
      local name = groups[g].name
      packed = pack(layout, { groups[g] }, 1)
      for i = 1, #packed do
        cards[#cards + 1] = card("behaviour:" .. firstKey(packed[i]), name and behaviourTitle .. ": " .. name or behaviourTitle,
          packed[i], layout)
      end
    end
    return cards
  end

  -- Where the step stands against the file, in one table, so that a finished save replaces it in one
  -- assignment: the radio can stop a save between any two instructions (the CPU limit).
  --   loaded     what the pages loaded for every row the step can show: section -> key -> value. A row
  --              counts as changed while the page holds something else, so a change taken back is none
  --   unwritten  a save has failed or was stopped; the Events pages take their values as saved
  --              before the file is written, so their own word does not count until it is
  --   held       what the preferences held before the save under way: { prefs =, events = }
  --   uncertain  the writer was called and has not said yes: one that was stopped, or that could not
  --              finish replacing the file, may have left either on the card
  local stand = { loaded = {} }
  local function mark(section, keys)
    local set = stand.loaded[section]
    if not set then set = {}; stand.loaded[section] = set end
    for k = 1, #keys do set[keys[k]] = value(section, keys[k]) end
  end

  -- The changed rows of one section as a set of keys, or nil. `now` holds what the rows hold where the
  -- caller has read them already: a save is the dearest pass, and each reading goes through the page.
  local function changedKeys(section, now)
    local set = nil
    for key, was in pairs(stand.loaded[section]) do
      local holds
      if now then holds = now[key] else holds = value(section, key) end
      if holds ~= was then
        set = set or {}
        set[key] = true
      end
    end
    return set
  end

  -- The rows that stood on the screen since the step was opened: section -> key -> true.
  local seen = {}

  -- The flow reports a card once it stands on the screen.
  function step.shown(shownCard)
    local items = shownCard.items
    for i = 1, #items do
      local it = items[i]
      if it.key then
        local set = seen[it.section]
        if not set then set = {}; seen[it.section] = set end
        set[it.key] = true
      end
    end
  end

  -- Whether a row can be operated as things stand: the row that frees it, where it has one, is on.
  local function operable(section, key, now)
    local on = eventsPage(section).freedBy(key)
    if not on then return true end
    local v = now[on]
    if v == nil then v = value(section, on) end
    return v == true or (type(v) == "number" and v ~= 0)
  end

  -- What a save writes on one Events page, or nil where nothing on it was changed: the changed
  -- rows, and the rows the pilot was shown and can operate, so that the alarm goes by what its card
  -- said. A page brings a stored value it does not offer into its range when it loads, so the two can
  -- differ. A row that did not stand on the screen keeps what is stored, and so does one that is
  -- greyed or whose alarm is off when the save comes: no alarm goes by it.
  local function keysToSave(section, now)
    local set = changedKeys(section, now)
    if not set then return nil end
    local stood = seen[section] or {}
    local function add(from, keys)
      if from ~= section then return end
      for k = 1, #keys do
        if stood[keys[k]] and operable(section, keys[k], now) then set[keys[k]] = true end
      end
    end
    for i = 1, #spec.switches do add(spec.switches[i].section, { spec.switches[i].key }) end
    for i = 1, #spec.levels do
      local lv = spec.levels[i]
      if value(lv.section, lv.alarm) == true then add(lv.section, lv.keys) end
    end
    for i = 1, #spec.behaviour do
      local b = spec.behaviour[i]
      if applies(b) then add(b.section, b.keys) end
    end
    return set
  end

  -- Puts the preferences back to what they held before a save that was not finished.
  local function putBack()
    local held = stand.held
    if not held then return end
    local prefs, before = held.prefs, held.events
    if type(prefs) == "table" then
      if not before then
        prefs.audio_events = nil
      else
        local events = prefs.audio_events
        if type(events) ~= "table" then events = {}; prefs.audio_events = events end
        for k in pairs(events) do
          if before[k] == nil then events[k] = nil end
        end
        for k, v in pairs(before) do events[k] = v end
      end
    end
    -- Last, so that a pass stopped in here is made good by the next one.
    stand.held = nil
  end

  -- Every Events page of this step with a changed row saves it, as its own Save would; the file is
  -- written once for all of them. Where a write fails the preferences go back at once, so neither
  -- the alarms in flight nor a later save of another page take values the file does not hold. The
  -- Events pages keep the edits, so the step stays unsaved and another Save tries again.
  function step.save(ctx2)
    putBack()
    local prefs = ctx2.preferences
    -- A file that may hold a save the pilot was told had failed is written again in any case.
    local wanted = stand.uncertain == true
    local sub = setmetatable({
      savePreferences = function() wanted = true; return true end,
    }, { __index = ctx2 })
    -- The Events pages hand their values over before the file is written.
    local before = nil
    if type(prefs) == "table" and type(prefs.audio_events) == "table" then
      before = {}
      for k, v in pairs(prefs.audio_events) do before[k] = v end
    end
    stand.held = { prefs = prefs, events = before }
    stand.unwritten = true
    touched = false
    -- What a later change is compared with once this save is done.
    local done = { loaded = {} }
    for section, set in pairs(stand.loaded) do
      local now = {}
      for key in pairs(set) do now[key] = value(section, key) end
      done.loaded[section] = now
    end
    -- An Events page may write the model's file in here before the radio's file is written below.
    -- Where the radio's settings were not read from the card, neither is written when anything is
    -- owed, as for a section that was not written: the edits wait for another Save.
    ensureT()
    local ready, why = Common.radioSaveReady(prefs)
    if not ready then
      local owed = wanted
      for section in pairs(stand.loaded) do
        if not owed and keysToSave(section, done.loaded[section]) then owed = true end
      end
      if owed then
        putBack()
        log("warn", "step not written: the radio's settings were not read from the card")
        return false, why
      end
    end
    for section in pairs(stand.loaded) do
      local keys = keysToSave(section, done.loaded[section])
      if keys then
        sub.saveKeys = keys
        -- A write that raises is one that failed.
        local called, ok, reason, store = pcall(pages[section].onSave, sub)
        if not (called and ok) then
          putBack()
          log("warn", "section " .. tostring(section) .. " not written; the preferences are put back")
          return false, called and reason or "section " .. tostring(section), store
        end
      end
    end
    if wanted then
      local err = "io"
      if type(ctx2.savePreferences) == "function" then
        stand.uncertain = true
        local called, answer, why = pcall(Common.saveRadio, ctx2, nil, nil, nil, nil, { report = false })
        -- Right behind the answer: a stop in between would take back what the file already holds.
        if called and answer then stand = done; return true end
        err = called and why or answer
      end
      putBack()
      log("warn", "step not written; the preferences are put back, the edits wait for another Save")
      return false, err
    end
    stand = done
    return true
  end

  -- Asked on every pass for the status line, so the rows are compared only after an edit. A save that
  -- was stopped halfway has its values put back here.
  function step.dirty()
    if stand.held then
      log("warn", "a save was stopped before it was done; the preferences are put back")
      putBack()
    end
    if stand.uncertain then return true end
    local edited = touched or stand.unwritten == true
    for _, p in pairs(pages) do
      if edited then break end
      edited = p.hasUnsavedChanges()
    end
    if not edited then return false end
    for section in pairs(stand.loaded) do
      if changedKeys(section) then return true end
    end
    return false
  end

  function step.close()
    putBack()
    -- Let go first: a control that still reports a change then finds no page, however far this gets.
    local open = pages
    pages = {}
    for _, p in pairs(open) do pcall(p.onClose) end
  end

  -- The Events pages the step's switches read are made and loaded with the step, in the pass that
  -- opens it, so the pass that works out the cards does not also load their code.
  for i = 1, #spec.switches do mark(spec.switches[i].section, { spec.switches[i].key }) end
  for i = 1, #spec.levels do mark(spec.levels[i].section, spec.levels[i].keys) end
  for i = 1, #spec.behaviour do mark(spec.behaviour[i].section, spec.behaviour[i].keys) end

  return step
end

local page = CardFlow.new({
  stepCount = #STEPS,
  stepTitle = function(index, i18n)
    ensureT()
    local s = STEPS[index]
    return s and t(i18n, s.labelKey, s.labelFallback) or ""
  end,
  title = function(i18n)
    ensureT()
    return t(i18n, "title", "Alerts Setup")
  end,
  stepOfMenuId = stepOfMenuId,
  openStep = openStep,
  log = log,
  -- The page stays loaded after the visit; what it borrowed goes.
  close = function() Common, t = nil, nil end,
})
page.visitMenu = "alerts_setup_menu"
-- What Save stores is the radio's, so another flight controller does not stop it (checkPageSaveReady in ui/home.lua).
page.savesForRadio = true

return page
