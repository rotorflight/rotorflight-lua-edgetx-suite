-- A guided run through settings, one card at a time, shared by the setup assistants under the
-- main menu's Wizards tile.
--
-- An assistant is a list of steps. Each step is opened on its own from the assistant's menu, or
-- all of them in a row from its first entry ("Complete"). A step is a list of cards the step
-- works out from its own state, so a card that only matters once an alarm is switched on is not
-- shown while it is off. The last card of a step moves on to the next one and saves first what was
-- changed, through the host's Save: a step is either saved or left with the host's unsaved-changes
-- question, never half-written. Moving about works as in the helicopter setup: Back and the RTN key
-- go one card back, Exit leaves, and the header opens an overview of the steps. frame.lua draws it.
--
-- What this file does NOT know is what a card holds. A step hands it cards whose blocks draw
-- themselves (`block.draw(children, y, ctx)` returns the next y; `ctx.frame`, `ctx.metrics` and
-- `ctx.palette` say where and in what colours), so the rows a card shows
-- are the rows of whichever page owns those settings, built by that page's own code.
--
-- The assistant's own module (for example app/pages/alerts_setup/page.lua) passes:
--   def.stepCount     how many steps the assistant has
--   def.stepTitle(i, i18n) -> the step's title, translated by the assistant's own page
--   def.openStep(i, ctx)  -> the step: { cards(layout) -> { card, ... }, save(saveCtx) -> ok, err,
--                           dirty() -> bool, close(), shown(card) }; shown is optional and called once
--                           a card stands on the screen
--   def.stepOfMenuId(menuId) -> step index, "complete", or nil
--   def.title(i18n)   -> the assistant's name, translated
--   def.log           optional function(level, message)
--   def.close         optional, called when the page is left
-- and gets back a page module.
--
-- A card is { id = string, title = string, blocks = { { draw = fn }, ... } }. A change on a card does
-- not build the page again unless it decides whether the card is the step's last, so the rotary focus
-- stays on the row that was changed (a build puts it back on the first control).

local M = {}

-- How many words of a step's explanations one pass measures while the step's cards are worked out.
-- Each word is one call to the radio's text measure; a step's explanations run to a few hundred.
local MEASURE_WORDS = 120

-- How much narrower than its label a line of text is broken. A line that fills the label to the pixel
-- would be broken once more by the radio if its own count differed by one, and run into the row below.
local LINE_RESERVE = 6

local function loadModule(path)
  local fullPath = _G.rfsuite.paths.core .. "/" .. path
  local chunk = assert(loadScript(fullPath, "t"))
  return chunk()
end

function M.new(def)
  local page = { hideSuiteFrame = true, handlesDisconnect = true }
  local Common, Frame, palette, t = nil, nil, nil, nil

  -- One visit: which step and card, whether the visit walks every step, what the step is.
  local w = {}

  local function log(level, message)
    if def.log then pcall(def.log, level, message) end
  end

  local function ensureDeps()
    if not Common then Common = loadModule("app/pages/settings/common.lua") end
    if not Frame then Frame = loadModule("app/pages/wizards/frame.lua") end
    if not t then t = Common.pageT("wizards") end
  end

  -- Counts the steps opened. What stays on the old screen knows its step by this number: holding the
  -- step itself would keep all of it in memory beside the next one, until the next screen is drawn.
  local opened = 0

  local function closeStep()
    -- Let go first: a pass stopped in the close (the CPU limit) then leaves no step that looks open.
    local step = w.step
    w.step, w.cards, w.noteHeights, w.overview = nil, nil, nil, nil
    if step and type(step.close) == "function" then pcall(step.close) end
  end

  local function openStep(index, ctx)
    closeStep()
    w.index, w.card = index, 1
    opened = opened + 1
    w.step = def.openStep(index, ctx)
    -- Its cards are worked out in a pass of their own, after the one that opened the step.
    w.packed, w.backTaken = false, nil
    log("info", "step " .. tostring(index) .. " opened" .. (w.complete and " (complete run)" or ""))
  end

  -- The cards are worked out again on every build, because a switch on one card decides which
  -- cards follow. The current card is kept by its id where it still exists.
  -- What a card's body may hold without scrolling: the page height less the step line, the card's
  -- title line and the button row. A step packs its rows into cards of this height.
  -- How tall a text is once wrapped to `width`, and the text with its line breaks in place. Every word
  -- is measured once and a line's width is the sum, since a font's widths add up;
  -- ui/controls.lua's estimateWrappedTextHeight measures the growing line again at every word. `m`
  -- holds the font's space width and line height for the step. The breaks are written into the text
  -- because the radio's own wrapping also breaks behind a colon or a full stop, which puts the
  -- space after it at the start of the next line. A number keeps the word after it ("0 %", "10 s").
  local function wrapped(text, width, m)
    local size, spaceW = m.size, m.spaceW
    if text == "" or width <= 0 then return 0, 0, text end
    local lines, line, cur, words = {}, {}, 0, 0
    for word in string.gmatch((string.gsub(text, "(%d) (%S)", "%1\1%2")), "%S+") do
      words = words + 1
      word = string.gsub(word, "\1", " ")
      local ww = size(word, SMLSIZE)
      if #line > 0 and cur + spaceW + ww > width then
        lines[#lines + 1] = table.concat(line, " ")
        line, cur = {}, 0
      end
      cur = #line > 0 and cur + spaceW + ww or ww
      line[#line + 1] = word
    end
    lines[#lines + 1] = table.concat(line, " ")
    return #lines * m.lineH, words, m.estimate and text or table.concat(lines, "\n")
  end

  local function fontMetrics()
    local size = lcd and lcd.sizeText
    if type(size) == "function" then
      local ok, aa = pcall(size, "aa", SMLSIZE)
      local ok2, asa = pcall(size, "a a", SMLSIZE)
      local ok3, _, lineH = pcall(size, "Ag", SMLSIZE)
      if ok and ok2 and ok3 and type(aa) == "number" and type(asa) == "number" and type(lineH) == "number" then
        return { size = size, spaceW = asa - aa, lineH = math.max(12, lineH) }
      end
    end
    -- A build that cannot measure: an estimate on the wide side.
    return { size = function(text) return #text * 9 end, spaceW = 9, lineH = 24, estimate = true }
  end

  local function layoutOf(ctx)
    local width = ctx.w
    local m = Frame.metrics(width, ctx.h)
    return {
      width = width,
      bodyH = m.cardBottom - m.textY,
      rowH = m.rowH,
      -- The height a text of the step takes at this width, and the text broken into its lines. Measuring asks the radio for the width of
      -- every word, and the cards are worked out again on a switch's change and on Continue, so each
      -- text is measured once per width while the step is open.
      noteH = function(text)
        local cache = w.noteHeights
        if not cache or w.noteWidth ~= width then
          cache = {}
          w.noteHeights, w.noteWidth, w.noteFont = cache, width, fontMetrics()
        end
        local known = cache[text]
        if not known then
          local h, words, broken = wrapped(text, width - 20 - LINE_RESERVE, w.noteFont)
          known = { h + 6, broken }
          cache[text] = known
          if w.measureLeft then w.measureLeft = w.measureLeft - words end
        end
        return known[1], known[2]
      end
    }
  end

  local function currentCards(ctx)
    local layout = layoutOf(ctx)
    local cards = w.step.cards(layout) or {}
    w.cardCount = #cards
    local keepId = w.cards and w.cards[w.card] and w.cards[w.card].id
    w.cards = cards
    if keepId then
      for i = 1, #cards do
        if cards[i].id == keepId then w.card = i; return cards end
      end
    end
    if w.card > #cards then w.card = #cards end
    if w.card < 1 then w.card = 1 end
    return cards
  end

  local function start(ctx)
    local menu = ctx.menu
    local menuId = menu and type(menu.getCurrentMenuId) == "function" and menu.getCurrentMenuId() or nil
    local which = def.stepOfMenuId(menuId)
    w.complete = which == "complete"
    openStep(w.complete and 1 or (tonumber(which) or 1), ctx)
    w.started = true
  end

  local function requestRebuild()
    if w.requestRebuild then w.requestRebuild() end
  end

  -- Runs `go` once nothing is unsaved: at once, or after the host's question, where Save goes on
  -- once the step is written and Discard drops the step's edits first. The host puts no question
  -- while a save is on its way; the press is then dropped, and so is nothing of the edits.
  local function settled(go)
    if not (w.step and w.step.dirty()) then go(); return end
    if type(w.askUnsaved) ~= "function" then return end
    w.askUnsaved({
      saved = go,
      discard = function()
        closeStep()
        go()
      end
    })
  end

  local function leave()
    settled(function() if w.requestClose then w.requestClose() end end)
  end

  local function goToStep(index, card)
    w.pendingStep, w.pendingCard, w.overview, w.backTaken = index, card, nil, nil
    requestRebuild()
  end

  -- One card back; from a step's first card in a complete run, to the last card of the step before.
  -- Answers false where there is nothing to go back to, which leaves the assistant.
  local function back()
    if w.overview then
      w.overview = nil
    elseif w.card > 1 then
      w.card = w.card - 1
      log("trace", "back to card " .. tostring(w.card) .. " of step " .. tostring(w.index))
    elseif w.complete and w.index > 1 then
      local index = w.index - 1
      settled(function() goToStep(index, math.huge) end)
      return true
    else
      return false
    end
    requestRebuild()
    return true
  end

  local function forward()
    -- A press can still arrive from the old screen once the page is left.
    if not (w.step and w.packed) then return end
    -- What the button does is decided when it is pressed, from the cards as they are then.
    local cards = currentCards(w.lastCtx)
    if w.card < #cards then
      w.card = w.card + 1
      log("trace", "card " .. tostring(w.card) .. " of step " .. tostring(w.index))
      requestRebuild()
      return
    end
    local index = w.index
    local function done()
      log("info", "step " .. tostring(index) .. " finished")
      if index < def.stepCount then goToStep(index + 1, 1)
      elseif w.requestClose then w.requestClose() end
    end
    -- Nothing changed, nothing is written, as in the helicopter setup.
    if not w.step.dirty() then done()
    elseif type(w.requestSave) == "function" then w.requestSave(done)
    else log("warn", "the host offers no save to a page build; the step stays on its last card") end
  end

  -- Save stays offered to the host although no header shows it: its question about unsaved changes
  -- is put only for a page that can save.
  function page.getHeaderActions()
    return { save = true, help = false }
  end

  -- The RTN key, and the Back button with it. Answers false where the page can be left at once: the
  -- host leaves it then.
  function page.onBack()
    if w.armed then return false end
    -- While a step is being opened there is no card yet; the press is taken once, so a step that
    -- cannot be opened never holds the pilot.
    if w.pendingStep or not w.packed then
      local first = not w.backTaken
      w.backTaken = true
      return first
    end
    if not w.step then return false end
    if back() then return true end
    if not w.step.dirty() then return false end
    leave()
    return true
  end

  local function unsavedText()
    return w.step and w.step.dirty() and w.unsavedText or ""
  end

  -- The status line of a card, which also tells the step that the card stands on the screen. The radio
  -- makes the nodes in their order and asks a label for its text when it makes it, so the last node is
  -- asked once every row above it is there, and a build that was stopped is never asked.
  local function cardStatus(card)
    local number = opened
    return function()
      if card then
        local step = w.step
        if step and opened == number and type(step.shown) == "function" then step.shown(card) end
        card = nil
      end
      return unsavedText()
    end
  end

  local function frameOf(ctx, children, spec)
    local i18n = ctx.i18n
    spec.back = { text = t(i18n, "back", "Back"), press = function()
      if not page.onBack() and w.requestClose then w.requestClose() end
    end }
    if spec.exit ~= false then spec.exit = { text = t(i18n, "exit", "Exit"), press = leave } else spec.exit = nil end
    if not spec.ownStatus then spec.status = unsavedText end
    Frame.append(children, Frame.metrics(ctx.w, ctx.h), palette, spec)
  end

  -- Ends the visit first and closes its step then, so a pass stopped in the close (the CPU limit)
  -- leaves no visit behind that looks open.
  local function endVisit(visit)
    local step = w.step
    w = { visit = visit }
    if step and type(step.close) == "function" then pcall(step.close) end
  end

  function page.build(ctx)
    -- The host keeps this module between two visits, and a visit's own close may never have run.
    if ctx.visit ~= nil and ctx.visit ~= w.visit then endVisit(ctx.visit) end
    ensureDeps()
    local i18n = ctx.i18n
    -- What is asked for here is set last, so a build stopped in between (the CPU limit) does all of it again.
    if not w.unsavedText then
      local Schemes = loadModule("lib/color_schemes.lua")
      local general = ctx.preferences and ctx.preferences.general
      palette = Schemes.colors(Schemes.name(general and general.color_scheme))
      w.unsavedText = t(i18n, "unsaved", "Unsaved changes")
    end
    w.requestRebuild, w.requestClose, w.requestSave = ctx.requestRebuild, ctx.requestClose, ctx.requestSave
    w.askUnsaved = ctx.askUnsavedChanges
    w.lastCtx = ctx
    w.armed = ctx.armed == true
    local children = ctx.children
    -- The host's ARMED strip stands above a page with a frame of its own.
    if (ctx.y or 0) > 0 then
      local box = { type = "box", x = ctx.x or 0, y = ctx.y, w = ctx.w, h = ctx.h, children = {} }
      children[#children + 1] = box
      children = box.children
    end
    local m = Frame.metrics(ctx.w, ctx.h)

    if ctx.armed then
      -- Settings are not changed while the model is armed (the menu entry is locked as well).
      frameOf(ctx, children, { title = def.title(i18n), exit = false })
      Frame.appendText(children, m, palette, t(i18n, "armed_locked", "Disarm the model to change these settings."), m.textY)
      return
    end

    -- Opening a step is spread over three passes where the host can build again: the pass that
    -- opens it (its module and the Events page code it draws with), the pass that works out its
    -- cards (every explanation measured, every card packed), and the pass that draws a card. In one
    -- pass the three together come near the CPU limit. The passes between show the empty frame.
    local staged = type(ctx.requestRebuild) == "function"
    local function emptyFrame()
      frameOf(ctx, children, { title = def.stepTitle(w.index, i18n) })
      ctx.requestRebuild()
    end
    if w.pendingStep then
      -- The destination is dropped only once the step is open: a build the host stops halfway (the
      -- CPU limit) is built again and opens the same step rather than falling back to the first.
      local index, card = w.pendingStep, w.pendingCard
      openStep(index, ctx)
      w.card = card or 1
      w.pendingStep, w.pendingCard = nil, nil
      if staged then emptyFrame(); return end
    elseif not w.started or not w.step then
      start(ctx)
      if staged then emptyFrame(); return end
    end
    if staged and not w.packed then
      -- The step's explanations are measured first, word by word, at most MEASURE_WORDS words a
      -- pass; a step with more goes on over further passes. The cards are worked out once all are.
      local layout = layoutOf(ctx)
      local list = type(w.step.texts) == "function" and w.step.texts() or {}
      w.measureLeft = MEASURE_WORDS
      local all = true
      for i = 1, #list do
        -- Checked before a text, so a pass measures MEASURE_WORDS words and at most the rest of
        -- the text it is in.
        if w.measureLeft <= 0 then all = false; break end
        layout.noteH(list[i])
      end
      local spent = MEASURE_WORDS - w.measureLeft
      w.measureLeft = nil
      -- A pass that measured a good part of its share leaves the cards to the next one.
      if all and spent <= MEASURE_WORDS / 3 then
        currentCards(ctx)
        w.packed = true
      end
      emptyFrame()
      return
    end

    if w.overview then
      frameOf(ctx, children, { title = def.title(i18n) })
      local names = {}
      for i = 1, def.stepCount do names[i] = i .. ". " .. (def.stepTitle(i, i18n) or "") end
      Frame.appendOverview(children, m, palette,
        t(i18n, "choose_topic", "Choose a topic; changes are saved or discarded first."), names, w.index,
        function(index) settled(function() goToStep(index, 1) end) end)
      return
    end

    local cards = currentCards(ctx)
    local card = cards[w.card]
    -- The card's place is read on every pass: a switch can add or remove cards without a build. The
    -- text is made again only when one of the two numbers moved.
    local placeCard, placeCount, placeText
    local function place()
      local count = w.cardCount or 0
      if w.card ~= placeCard or count ~= placeCount then
        placeCard, placeCount = w.card, count
        placeText = "(" .. tostring(w.card) .. "/" .. tostring(count) .. ")"
      end
      return placeText
    end
    frameOf(ctx, children, {
      title = def.stepTitle(w.index, i18n), card = card and card.title or "", place = place, ownStatus = true,
      counter = string.format(t(i18n, "topic_counter", "Topic %d/%d"), w.index, def.stepCount),
      onHeader = function() w.overview = true; requestRebuild() end
    })

    -- Whether this card is still the one the flow stands on: a press or a change can reach the old screen
    -- once the pilot has gone on and the next one is not drawn yet.
    local drawnStep, drawnCard = opened, w.card
    local function stands()
      return w.step ~= nil and opened == drawnStep and w.card == drawnCard and not w.pendingStep and not w.overview
    end

    -- A change on the card builds the page again only when it decides whether this card is the
    -- step's last: the forward button then changes its text.
    local last = w.card >= #cards
    local blockCtx = setmetatable({
      frame = Frame, metrics = m, palette = palette, stands = stands,
      requestRebuild = function()
        if not w.step then return end
        if (w.card >= #currentCards(ctx)) ~= last and ctx.requestRebuild then
          log("trace", "card " .. tostring(w.card) .. " is now " .. (last and "not the last" or "the last"))
          ctx.requestRebuild()
        end
      end
    }, { __index = ctx })
    local y = m.textY
    for i = 1, (card and #card.blocks or 0) do
      local ok, nextY = pcall(card.blocks[i].draw, children, y, blockCtx)
      if not ok then
        -- A block that fails fails the build, so the host's own guard (an error, the CPU limit)
        -- takes it rather than a card drawn half.
        log("error", "card " .. tostring(card.id) .. " block " .. tostring(i) .. ": " .. tostring(nextY))
        error(nextY, 0)
      end
      y = nextY
    end
    -- The button does what it says: where the card was left or a switch on it has changed what comes
    -- next, it only asks for the screen again, so a Continue never saves.
    local function press()
      if not stands() or (w.card >= #currentCards(ctx)) ~= last then requestRebuild(); return end
      forward()
    end
    Frame.appendForward(children, m, palette, not last and t(i18n, "continue", "Continue")
      or w.index < def.stepCount and t(i18n, "next_topic", "Next topic") or t(i18n, "finish", "Finish"), press)
    -- Last of all: it answers for everything before it.
    Frame.appendStatus(children, m, palette, cardStatus(card))
  end

  -- The leave question's Save and the last card's save arrive here.
  function page.onSave(ctx)
    if not w.step then return false end
    local called, ok, err, reported = pcall(w.step.save, ctx)
    if not called then
      -- Stopped halfway (the CPU limit), which the radio raises once and then lets the rest of the call
      -- run. Asking the step has it take back now what was not written; a step with nothing left to
      -- save was stopped after its write was done.
      err, reported = ok, false
      ok = not w.step.dirty()
    end
    if ok then
      log("info", "step " .. tostring(w.index) .. " written")
      -- What is written is written: a way on that is stopped (the CPU limit) is no failed save. The
      -- pilot then stays on the card, with nothing unsaved, and presses again.
      if ctx and type(ctx.onSaved) == "function" then pcall(ctx.onSaved) end
      return true
    end
    log("warn", "step " .. tostring(w.index) .. " not written: " .. tostring(err))
    -- A page of the step that already said why is not overwritten by a general message.
    if not reported and ctx and type(ctx.reportSave) == "function" then
      ensureDeps()
      ctx.reportSave({ title = t(ctx.i18n, "save_error_title", "Error"),
        message = t(ctx.i18n, "save_error_message", "Save failed") .. ": " .. Common.saveFailureReason(ctx.i18n, err, false) })
    end
    return false
  end

  function page.hasUnsavedChanges()
    return w.step ~= nil and w.step.dirty() == true
  end

  function page.onClose()
    endVisit()
    if type(def.close) == "function" then def.close() end
    Common, Frame, palette, t = nil, nil, nil, nil
  end

  return page
end

return M
