-- Every ESC page, opened by its tile on the scripted board: what the ESC sent is what the page shows, and a Save sends that
-- block back with nothing changed in it but what the pilot has changed. A wrong byte in an ESC is the worst this suite can do.
--   lua5.3 bin/esc/verify_esc_pages.lua [--verbose]
--   lua5.3 bin/esc/verify_esc_pages_link.lua [--verbose]
--   lua5.3 bin/esc/verify_esc_reload_behind_save.lua [--verbose]
-- values: each maker with the block of its API module and with random ones, so that a field the page does not show is seen;
--         every control at its limits. link: a short loss before Save, and answers that come late, behind another choice.
local part = ESC_PAGES_PART or "values"
local _ENV = assert(loadfile("bin/msp/board_world.lua"))("ESC pages, " .. tostring(part))
local READ, WRITE, SELECT, MOTOR = 217, 218, 244, 131

-- `keep`: the bytes that say whose block it is, or how it is laid out. `written`: a byte the page writes itself.
-- `known`: what such a byte may hold at all; for another value the API module writes the nearest it knows.
-- `atMost`: a byte that is never above another one; the API module writes it no higher.
-- `bound`: a setting the API module does not let pass another one, or stores in steps of its own.
local MAKERS = {
  { tile = "am32", cond = "escProtoAm32", api = "am32", keep = { 1, 2, 3 }, fourWay = true, bound = "Servo Neutral" },
  { tile = "blheli_s", cond = "escProto1", api = "blheli_s", keep = { 1, 2, 3 }, fourWay = true },
  { tile = "bluejay", cond = "escProto1", api = "bluejay", keep = { 1, 2, 3 }, fourWay = true, layouts = { 200, 202, 205, 209 },
    bound = "Threshold 96to48", atMost = { [47] = 46 } },
  { tile = "flrtr", cond = "escProto10", api = "flyrotor", keep = { 1, 2 } },
  { tile = "hw5", cond = "escProto3", api = "hw5", keep = { 1, 2 }, text = { 3, 65 },
    known = { [71] = { 0, 21 } } }, -- the startup time, 4 to 25 s,
  { tile = "omp", cond = "escProto6", api = "omp", keep = { 1, 2 } },
  { tile = "scorp", cond = "escProto4", api = "scorpion", keep = { 1 }, text = { 3, 34 }, written = { [2] = 0 } },
  { tile = "xdfly", cond = "escProto12", api = "xdfly", keep = { 1, 2 } },
  { tile = "yge", cond = "escProto9", api = "yge", keep = { 1, 2, 3, 4 },
    known = { [9] = { 0, 6 }, [10] = { 0, 0 } } }, -- the timing, a word of its own
  { tile = "ztw", cond = "escProto7", api = "ztw", keep = { 1, 2 } },
}

local function sample(maker, seed)
  local block, keep = {}, {}
  for i, v in ipairs(assert(loadfile(API_DIR .. "/esc_parameters_" .. maker.api .. ".lua"))().simulatorResponse) do block[i] = v end
  if seed == 0 then return block end
  for _, i in ipairs(maker.keep) do keep[i] = true end
  math.randomseed(seed * 7919)
  for i = 1, #block do
    local value = math.random(0, 255)
    if not keep[i] and not (maker.text and i >= maker.text[1] and i <= maker.text[2]) then block[i] = value end
  end
  for i, range in pairs(maker.known or {}) do block[i] = range[1] + block[i] % (range[2] - range[1] + 1) end
  for i, other in pairs(maker.atMost or {}) do block[i] = math.min(block[i], block[other]) end
  if maker.layouts then block[5] = maker.layouts[seed % #maker.layouts + 1] end
  return block
end

-- `escs[target]` is what each ESC holds; a board that selects none answers for the first.
local escs, target, ui
local function open(maker, first, second)
  newWorld()
  escs, target = { [0] = first, [1] = second or first }, 0
  local inner = FC.dynamicReply
  FC.dynamicReply = function(cmd, data)
    local reply = inner(cmd, data)
    if cmd == SELECT then if data[1] ~= 100 then target = data[1] end return {} end
    if cmd == READ then return escs[target] end
    if cmd == WRITE then
      local stored = {}
      for i = 1, #data do stored[i] = i <= 2 and escs[target][i] or data[i] end
      escs[target] = stored
      return {}
    end
    if cmd == MOTOR then return { 10, 10, 10, 5, 0, 2, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0 } end
    return reply
  end
  reopenPage("esc_tools_menu", true, true)
  run(10)
  local menu = w.state.menu
  menu.setCondition("fblConnected", true)
  menu.setCondition(maker.cond, true)
  assert(menu.openEntry(maker.tile), "the tile did not open")
  w.state.pendingBuildUI = true
  run(4)
  w.page = assert(hidden("getActivePageModule")())
  ui = assert(find(w.page.onSave, "ui"))
  assert(run(1500, function() return ui.parsedCache ~= nil and w.queue:isProcessed() end), maker.tile .. " was never read")
  ui.notice = nil
  run(2)
end

local function controls()
  local ctx = { children = {}, x = 0, y = 0, w = 760, h = 380, i18n = w.state.i18n, menu = w.state.menu, requestRebuild = function() end }
  w.page.build(ctx)
  local list = {}
  for i, node in ipairs(ctx.children) do
    if node.set and node.get then
      local label = tostring(node.title or ctx.children[i - 1].text)
      if string.find(label, "Section", 1, true) then list.section = node
      elseif string.find(label, "ESC Target", 1, true) then list.target = node
      else list[#list + 1] = { node = node, label = label } end
    end
  end
  return list
end

-- A Save by the header, to its end; the bytes it sent. `lit`: passes in which the header's Save could be pressed meanwhile.
local lit, ran = 0, 0
local function saved(maker)
  local from = w.cycle
  save()
  local inner = run
  local function run(n, stop)
    return inner(n, function()
      if ui.saving then
        ran = ran + 1
        if not hidden("saveHeld")() then lit = lit + 1 end
      end
      return stop and stop()
    end)
  end
  run(30, function() return bytes("A", from, WRITE) ~= nil end)
  run(maker.fourWay and 40 or 6)
  run(100, function() return not ui.saving and w.queue:isProcessed() end)
  run(2)
  return bytes("A", from, WRITE), from
end
local function expected(maker, block)
  local out = {}
  for i, v in ipairs(block) do out[i] = maker.written and maker.written[i] or v end
  return out
end

if part == "values" then
  for _, maker in ipairs(MAKERS) do
    for seed = 0, 4 do
      local name = maker.tile .. ", block " .. seed
      local block = sample(maker, seed)
      open(maker, block)
      ui.dirty = true
      local whole = saved(maker)
      check(whole == table.concat(expected(maker, block), ","), name .. ": a Save with nothing changed sends the block as it was read",
        whole and (whole .. " for " .. table.concat(block, ",")))
      local wrong, tried, moved = {}, 0, 0
      for section = 1, #controls().section.values do
        controls().section.set(section)
        run(1)
        for i = 1, #controls() do
          local node = controls()[i].node
          for _, to in ipairs(node.values and { 1, "last" } or type(node.get()) == "boolean" and { not node.get() } or { node.min, node.max }) do
            local control = controls()[i]
            -- The list ends with a value it does not know, until a known one is taken; that one cannot be chosen.
            if to == "last" then to = #control.node.values end
            local before = escs[0]
            control.node.set(to)
            if ui.dirty then
              tried = tried + 1
              local sent, changed = saved(maker), 0
              local was = expected(maker, before)
              local at = 0
              for byte in string.gmatch(sent or "", "%d+") do at = at + 1 if tonumber(byte) ~= was[at] then changed = changed + 1 end end
              -- One setting lies in at most four bytes. A value that was outside the list or the limits before may be put right
              -- in the same bytes, never in others.
              if at ~= #block or changed > 4 then wrong[#wrong + 1] = control.label .. " to " .. tostring(to) .. ": " .. changed .. " bytes of " .. at end
              if changed > 0 then moved = moved + 1 end
              local now = controls()[i]
              local held = maker.bound and string.find(control.label, maker.bound, 1, true)
              if not now or (now.node.get() ~= to and not held) or ui.dirty then wrong[#wrong + 1] = control.label .. " shows " .. tostring(now and now.node.get()) .. " after " .. tostring(to) end
            end
          end
        end
      end
      check(#wrong == 0, name .. ": every setting is written alone and read back", table.concat(wrong, "; "))
      check(ran > 20 and lit == 0 and hidden("saveHeld")() == false, name .. ": Save cannot be pressed while the page saves, and can behind it", lit .. " of " .. ran)
      lit, ran = 0, 0
      check(tried > 6 and moved > tried / 2, name .. ": the settings were tried", tried .. ", changed the block " .. moved)
    end
  end
elseif part == "reload" then
  -- Behind the write's answer a 4-way ESC is let go, selected and read again, for two to three seconds.
  for _, maker in ipairs(MAKERS) do
    if maker.fourWay then
      local stuck, pressed, first = 0, 0, nil
      for at = 1, 34, 3 do
        open(maker, sample(maker, 0))
        ui.dirty = true
        save()
        run(at)
        if ui.saving then pressed = pressed + 1 end
        w.page.onReload({})
        run(120, function() return not ui.saving and ui.parsedCache ~= nil and not ui.runtime.readPending and w.queue:isProcessed() end)
        run(20)
        local held = ui.saving or ui.runtime.readPending or hidden("saveHeld")()
        ui.notice = nil
        run(2)
        ui.dirty = true
        if held or saved(maker) == nil then stuck, first = stuck + 1, first or at end
      end
      check(pressed > 5, maker.tile .. ": Reload was pressed while the page saved (control)", pressed)
      check(stuck == 0, maker.tile .. ": it never stays saving behind that, and saves once more", stuck .. ", first " .. tostring(first) .. " passes behind Save")
    end
  end
elseif part == "link" then
  for _, maker in ipairs(MAKERS) do
    open(maker, sample(maker, 0))
    for _, control in ipairs(controls()) do
      local node = control.node
      node.set(node.values and (node.get() % #node.values + 1) or node.get() == node.max and node.min or node.max)
      if ui.dirty then break end
    end
    check(ui.dirty, maker.tile .. ": a value was changed")
    lose(3)
    local lost = w.cycle
    save()
    run(3)
    check(got("A", lost, { [WRITE] = true }) == "" and w.state.saveOutcome ~= nil and string.find(w.state.saveOutcome.message, "write_not_sent", 1, true) ~= nil and ui.dirty,
      maker.tile .. ": a Save without a link says that nothing could be sent", w.state.saveOutcome and w.state.saveOutcome.message)
    w.state.saveOutcome = nil
    lose(4)
    back("A")
    run(80)
    check(samePage() and ui.dirty, maker.tile .. ": the change stands after a second without a link")
    local before = table.concat(expected(maker, escs[0]), ",")
    local sent = saved(maker)
    check(sent ~= nil and sent ~= before, maker.tile .. ": and Save stores it", w.state.saveOutcome and w.state.saveOutcome.message)
  end

  -- An answer to 217 does not say which ESC it came from. The link keeps the order of the answers, and holds them as long as
  -- it likes: whatever the page shows is the ESC it names, and a Save goes to that one.
  for _, maker in ipairs(MAKERS) do
    if maker.fourWay then
      local wrong, shown, saves = 0, 0, 0
      for round = 1, 6 do
        local blocks = { [0] = sample(maker, 1), [1] = sample(maker, 5) }
        open(maker, blocks[0], blocks[1])
        math.randomseed(round)
        local push, held = Stubs.pushFrame, {}
        local due = 0
        Stubs.pushFrame = function(command, data, ...)
          if command ~= 0x7B then return push(command, data, ...) end
          due = math.max(due, w.cycle + math.random(0, 25))
          held[#held + 1] = { at = due, data = data }
        end
        local function steps(n)
          for _ = 1, n do
            while held[1] and held[1].at <= w.cycle do push(0x7B, table.remove(held, 1).data) end
            pass()
            if ui.parsedCache and not ui.saving and not ui.runtime.readPending then
              shown = shown + 1
              local api = find(w.page.onSave, "Reader").api(ui, "esc_parameters_" .. maker.api)
              if table.concat(api.buildWritePayload(ui.parsedCache), ",") ~= table.concat(blocks[ui.escTarget], ",") then wrong = wrong + 1 end
            end
          end
        end
        for _ = 1, 4 do
          if ui.parsedCache then
            ui.notice = nil
            if math.random(2) == 1 then ui.dirty = true save() saves = saves + 1 steps(math.random(1, 60)) end
          end
          if ui.parsedCache and not ui.saving then ui.notice = nil controls().target.set(2 - ui.escTarget) end
          steps(math.random(20, 220))
        end
        Stubs.pushFrame = push
        for number, block in pairs(blocks) do
          if table.concat(escs[number], ",") ~= table.concat(block, ",") then wrong = wrong + 1 end
        end
      end
      check(wrong == 0, maker.tile .. ": never the block of the other ESC", wrong .. " of " .. shown)
      check(shown > 100 and saves > 2, maker.tile .. ": blocks were shown and saved", shown .. ", " .. saves)
    end
  end
else
  io.stderr:write("usage: lua5.3 bin/esc/verify_esc_pages.lua values|link [--verbose]\n")
  os.exit(2)
end
finish()
