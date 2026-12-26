-- The dashboard's settings, its in-flight lists and the battery pick keep newer values of the model's file.
-- Desktop Lua 5.3: lua5.3 bin/settings/verify_model_changes_dashboard.lua
local _ENV = assert(loadfile("bin/settings/model_changes_world.lua"))("model changes, dashboard")

-- The ground overlay changes only the chosen flight list or the two step defaults.
do
  local _, _, a, b, _, independent = newWorld()
  local drive = _G.rfsuite.require("widgets/dashboard/inflight/drive.lua")
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local beforeB = bytes(b)
  check(drive.saveFlightList("18,250") == true, "flight list saves through the scalar store")
  local fresh = independent(a)
  check(fresh.inflight.flight_list == "18,250" and fresh.battery.pack == 5000,
    "flight list retains a newer unrelated model setting")
  check(drive.saveFlightList(nil, {step = 2, step_headspeed = 25}) == true, "step defaults save through the same store")
  fresh = independent(a)
  check(fresh.inflight.step == 2 and fresh.inflight.step_headspeed == 25 and fresh.inflight.flight_list == "18,250",
    "both steps are stored without replacing the flight list")
  check(bytes(b) == beforeB and _G.rfsuite.session.modelPreferences.battery.pack == 5000,
    "the fresh connected result is published and the other board is untouched")
end

-- If the call stops after a real store write, the dashboard's, the battery pick's and the ESC page's writers cannot replace the merge.
do
  local MP, CS, a, _, baseline, independent = newWorld()
  local newer, store = independent(a)
  newer.battery.pack = 5000
  assert(store:save(a, newer))
  local methods = getmetatable(CS.new({}))
  local save = methods.save
  methods.save = function(self, path, prefs, opts)
    local ok, err = save(self, path, prefs, opts)
    if ok and path == a then error("CPU limit", 0) end
    return ok, err
  end
  local called = pcall(modelChanges().recordModelName, A, baseline, "Stopped", a)
  methods.save = save
  local after = independent(a)
  check(not called and after.craft.name == "Stopped" and after.battery.pack == 5000, "injected stop followed a committed fresh merge")
  local committed = bytes(a)
  local ok, reason = MP.saveByMcuId(A, _G.rfsuite.session.modelPreferences)
  check(ok == false and reason == "unread" and bytes(a) == committed, "old live table cannot replace a stopped successful merge")
  local session = _G.rfsuite.session
  local requireModule = _G.rfsuite.require
  local pick = requireModule("lib/battery_pick.lua")
  local drive = requireModule("widgets/dashboard/inflight/drive.lua")
  local esc = requireModule("app/pages/setup/esc_motors/esc_tools/esc_current_limit.lua")
  local edit = requireModule("app/pages/settings/dashboard/edit_target.lua")
  check(pick.select(session, "pack-1") == false, "battery picker cannot save old live table after stop")
  check(drive.saveFlightList("test-list") == false, "flight list refuses old live table after stop")
  esc.remember(session, 120, "am32")
  esc.forget(session, "hand")
  check(edit.current() == nil and bytes(a) == committed, "ESC and dashboard writers cannot replace the stopped merge")
  local refreshed = MP.loadByMcuId(A, true)
  check(refreshed.loadError == nil and refreshed.craft.name == "Stopped" and refreshed.battery.pack == 5000,
    "explicit reconnection read recovers the committed settings")
end

-- A standard theme belongs only to the radio. A newer model file must not
-- be replaced by the connected copy when the adjacent standard values save.
do
  local _, _, a, b, baseline, independent = newWorld()
  local edit = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  local newer, store = independent(a)
  newer.battery.pack = 6500
  assert(store:save(a, newer))
  local beforeA, beforeB = bytes(a), bytes(b)
  check(edit.save(A, true) == nil, "standard dashboard save owes no model write")
  check(bytes(a) == beforeA and bytes(b) == beforeB and independent(a).battery.pack == 6500,
    "standard dashboard save preserves the independently advanced model file")
  check(baseline.loadError == nil, "standard dashboard save leaves the unrelated accepted model alone")
  assert(edit.set(B))
  check(edit.save(B, true) == nil and bytes(b) == beforeB and bytes(a) == beforeA,
    "standard dashboard save also leaves an offline picked model untouched")
end

-- An offline selected copy also becomes stale after a stopped merge. The existing editor must
-- reread that model's own store before a legacy save, without adopting A's shared generation.
do
  local MP, CS, a, b, baseline, independent = newWorld()
  local edit = _G.rfsuite.require("app/pages/settings/dashboard/edit_target.lua")
  assert(edit.set(B))
  local picked = edit.tableFor(B)
  local newer, store = independent(b)
  newer.battery.pack = 6500
  assert(store:save(b, newer))
  local methods = getmetatable(CS.new({}))
  local save = methods.save
  methods.save = function(self, path, prefs, opts)
    local ok, err = save(self, path, prefs, opts)
    if ok and path == b then error("CPU limit", 0) end
    return ok, err
  end
  local beforeA = bytes(a)
  local called = pcall(modelChanges().applyChanges, B, picked, {
    { section = "craft", key = "name", op = "set", value = "Offline merged" }
  }, "offline", b)
  methods.save = save
  local committed = bytes(b)
  check(not called and picked.loadError ~= nil and independent(b).battery.pack == 6500, "offline merge committed before injected stop")
  check(edit.save(B) == false and bytes(b) == committed and bytes(a) == beforeA and baseline.loadError == nil, "old selected table cannot overwrite stopped merge or affect A")
  edit.forget()
  local refreshed = edit.tableFor(B)
  check(refreshed and refreshed.craft.name == "Offline merged" and refreshed.battery.pack == 6500, "offline editor rereads committed table and its own generation")
  local mergedGeneration = generation(b)
  refreshed.craft.name = "Offline edited again"
  check(edit.save(B) == true and generation(b) == mergedGeneration + 1 and bytes(a) == beforeA, "legacy offline save advances the reread generation")
end

finish()
