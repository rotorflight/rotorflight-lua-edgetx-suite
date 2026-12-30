-- Offline protocol, lifecycle and per-call budget regression checks. No simulator.
local ROOT = "src/rfsuite/"
local PATHS = dofile("src/rfsuite/lib/paths.lua")
local BASE = PATHS.core .. "/"
local PATH = "app/pages/helicopter_setup/"
-- The colour scheme every world opens in; WIZARD_SCHEME=dark runs the whole set and an export in dark.
local SCHEME = os.getenv("WIZARD_SCHEME") or "light"
local ticks, assertions, failures, worst = 100, 0, 0, {}
local function check(ok, name)
  assertions = assertions + 1
  if not ok then failures = failures + 1; print("FAIL " .. name) end
end
local function eq(a,b,name) check(a == b, name .. " (" .. tostring(a) .. "/" .. tostring(b) .. ")") end
local function load(path) return assert(loadfile(ROOT .. path))() end
-- The page collects once per build. Here that is a full collection of a far larger heap on each of
-- thousands of builds, which triples the run and changes no result. BENCH.collect-once-per-build
-- counts the page's call through its own wrapper, which this one lets through.
local realCollect = collectgarbage
collectgarbage = function(what, ...)
  if what == "collect" and string.find(debug.getinfo(2, "S").source, "helicopter_setup/page.lua", 1, true) then return 0 end
  return realCollect(what, ...)
end
function getTime() return ticks end
COLOR_THEME_PRIMARY1, COLOR_THEME_PRIMARY2, COLOR_THEME_PRIMARY3, COLOR_THEME_SECONDARY1 = 1, 2, 3, 4
-- Keep RGB channels intact in exported scenes for the desktop renderer.
lcd = { RGB = function(r,g,b) if g == nil then return r end return (r << 16) | (g << 8) | b end }
SMLSIZE, MIDSIZE = 0, 1
RIGHT = 4
LCD_W, LCD_H = 480, 272
local armed = false
_G.rfsuite = { paths = PATHS, session = { fblConnected = true, mcu_id = "test-board", apiVersion = "12.10" } }
-- The tool's loader that keeps nothing: a step's file goes through it, so the step's code leaves
-- with its cards. Counted, so the controller's step build is seen taking that route.
local uncachedStepLoads = 0
-- What each step build returned, held weakly: once the walk has moved on, a left step's cards
-- (and with them the code they were built from) must be collectable.
local stepCards = setmetatable({}, { __mode = "k" })
local stepBuilds = 0
-- Each step file's loaded chunk, held weakly, and which chunk the function handed to the controller
-- runs: a collected card table does not show that the chunk it was built from was collected too.
local stepChunks = setmetatable({}, { __mode = "k" })
local loadedChunk = setmetatable({}, { __mode = "k" })
_G.rfsuite.utils = { loadScriptUncached = function(path, mode)
  local chunk, err = loadScript(path, mode)
  if not string.find(path, "/steps/", 1, true) or not chunk then return chunk, err end
  uncachedStepLoads = uncachedStepLoads + 1
  stepChunks[chunk] = path
  local function wrapped(...)
    local build = chunk(...)
    if type(build) ~= "function" then return build end
    return function(w)
      local cards = build(w)
      stepBuilds = stepBuilds + 1
      if type(cards) == "table" then stepCards[cards] = true end
      return cards
    end
  end
  loadedChunk[wrapped] = chunk
  return wrapped
end }
local q = { messages = {}, sent = {}, pending = nil }
local link = {up = true, cleaned = true}
local function linkNow()
  link.id = _G.rfsuite.session.mcu_id
  return link
end
function q:add(m)
  m.__for = m.forLink or linkNow()
  if not m.isWrite then m.__pageReadId = link.id end
  self.messages[#self.messages + 1] = m
end
function q:holds(m)
  for _, waiting in ipairs(self.messages) do if waiting == m then return true end end
  return false
end
function q:clear(client)
  local keep = {}
  for _, m in ipairs(self.messages) do
    if m.client ~= client then keep[#keep + 1] = m elseif m.errorHandler then m.errorHandler(m, "cleared") end
  end
  self.messages = keep
end
local runtime = { getState = function() return { queue = q, link = linkNow(), values = {mcuId = link.id}, lastConnected = _G.rfsuite.session.fblConnected == true, lastArmed = armed } end,
  linkNow = linkNow, pageLink = linkNow, armedReading = function() return armed, true end }
dofile("bin/settings_core/page_record_rule.lua")(runtime)
runtime.pageIdentity = function()
  return assert(loadfile(ROOT .. "tasks/msp/page_identity.lua"))().new(runtime, runtime.getState())
end
local originalLoadScript
function loadScript(path)
  local relative = string.sub(path, #BASE + 1)
  if relative == "tasks/msp/runtime.lua" then return function() return runtime end end
  if relative == "lib/armed.lua" then return function() return { changeCount = function() return 0 end } end end
  return loadfile(ROOT .. relative)
end
local function u16(p,v) p[#p+1],p[#p+2] = v & 255,(v >> 8) & 255 end
local modules = {}
local function api(name) if not modules[name] then modules[name] = load("tasks/msp/api/" .. name .. ".lua") end; return modules[name] end
local lockDisabled, statusServoCount, recordFault, ignoreReboot = true, 4, nil, false
local rebootRequired = false
local function status()
  local values = { sensor_status = 3, pid_profile_count = 3, control_rate_profile_count = 3,
    motor_count = 2, servo_count = statusServoCount, current_pid_profile_index = 1, current_control_rate_profile_index = 2,
    arming_disable_flags = lockDisabled and (1 << 16) or 0, reboot_required = rebootRequired and 1 or 0 }
  local p = {}
  for _, f in ipairs(api("status").fields) do
    local n = f[2] == "U32" and 4 or f[2] == "U16" and 2 or 1
    local v = values[f[1]] or 0
    for _ = 1,n do p[#p+1] = v & 255; v = v >> 8 end
  end
  return p
end
local fixtures = {
  -- MSP_BOARD_INFO with length-prefixed strings, board design F7C1.
  [4] = {83,55,88,50,0,0,0,1,9,83,84,77,51,50,70,55,88,50,
    8,78,69,88,85,83,95,70,55,4,70,55,67,49,4,82,68,77,83},
  [101] = status(), [103] = {240,5,240,5,240,5,240,5}, [104] = {232,3,232,3,0,0,0,0,0,0,0,0,0,0,0,0},
  [113] = {0,0,0,0,0,0,0,0,0,0}, [114] = {220,5,220,5,220,5,220,5,232,3,232,3,220,5,208,7},
  [108] = {0,0,0,0,0,0}, [139] = {0}, [0x5F14] = {0,0}
}
fixtures[52] = {}; for _ = 1,42*14 do fixtures[52][#fixtures[52]+1] = 0 end
fixtures[170] = {}; for _ = 0,28 do u16(fixtures[170],1000);u16(fixtures[170],-1000);u16(fixtures[170],1000) end
local byCommand = {}
for _, name in ipairs({ "board_info","telemetry_config","status","boxnames","boxids","mode_ranges","mode_ranges_extra","adjustment_ranges",
  "feature_config","board_alignment_config","serial_config","rx_map","rx_config","rc_config","motor_config",
  "esc_sensor_config","governor_config","mixer_config","mixer_input","servo_configurations","servo","rc_tuning",
  "battery_config","battery_profile","smartfuel_config","analog","tail_motor_output","governor_profile","rescue_profile","filter_config","rpm_filter_v2","rc","attitude","motor","motor_telemetry","rx_channels","rc_command" }) do
  local a = api(name); byCommand[a.command] = a
end
local defaultRx, rxSweep = fixtures[114], false
local motorValues = {}
local failCommand, legacy, legacyMixer = nil, false, false
local function pump()
  local m = table.remove(q.messages,1); if not m then return end
  if m.sendIf and not m.sendIf(m) then
    if m.errorHandler then m.errorHandler(m, "withheld") end
    return
  end
  -- As the queue notes it: a value of a motor test counts from when it was handed over.
  m.__sentAt = m.__sentAt or getTime() / 100
  q.sent[#q.sent+1] = m
  if m.command==99 then lockDisabled=m.payload[1]==1;fixtures[101]=status() end
  -- The arming block is held in the flight controller's RAM, so a restart ends it.
  if m.command==68 and not ignoreReboot then lockDisabled,rebootRequired=false,false;fixtures[101]=status() end
  if m.command == failCommand or (legacy and m.command == 196 and #m.payload == 4) then
    if m.errorHandler then m.errorHandler(m,"error") end; return
  end
  if (m.command==193 or m.command==191) and #m.payload==4 and not legacy and not (m.command==191 and legacyMixer) then
    if m.errorHandler then m.errorHandler(m,"refused") end;return
  end
  -- Real telemetry cannot serialize the USB-sized adjustment/servo tables.
  if m.command == 52 or m.command == 120 then
    if m.errorHandler then m.errorHandler(m,"max_retries") end; return
  end
  if recordFault and m.command==recordFault.command and m.payload[1]==recordFault.index and not recordFault.short then
    if m.errorHandler then m.errorHandler(m,"max_retries") end;return
  end
  local b
  if m.command == 156 then
    b = {};local offset=m.payload[1]*14
    for i=1,14 do b[i]=fixtures[52][offset+i] end
  elseif m.command == 125 then
    b = {};local full=fixtures[120] or api("servo_configurations").simulatorResponse
    local count=full[1];local raw=m.payload[1]
    local slot=count>8 and raw>=8 and raw-8+count-18 or raw
    for i=1,16 do b[i]=full[1+slot*16+i] end
  end
  if b and recordFault and m.command==recordFault.command and m.payload[1]==recordFault.index and recordFault.short then b[#b]=nil end
  b = b or fixtures[m.command] or (byCommand[m.command] and byCommand[m.command].simulatorResponse) or {}
  if type(b)=="function" then b=b(m) end
  -- The walks move the four sticks end to end between replies, as a pilot does on the stick travel card.
  if m.command==114 and fixtures[114]==defaultRx then
    rxSweep=not rxSweep
    local swept={};for i,v in ipairs(b) do swept[i]=v end
    for i=1,7,2 do swept[i],swept[i+1]=(rxSweep and 2000 or 1000)&255,(rxSweep and 2000 or 1000)>>8 end
    b=swept
  end
  -- The motor outputs follow the values, as on a flight controller.
  if m.command==195 then motorValues[m.payload[1]]=m.payload[2]+256*m.payload[3] end
  if m.command==104 and next(motorValues) then
    local out={};for i,v in ipairs(b) do out[i]=v end
    for index,value in pairs(motorValues) do
      if value~=0 then
        local us=value<0x8000 and 1000+value or value-1000
        out[2*index+1],out[2*index+2]=us&255,us>>8
      end
    end
    b=out
  end
  if q.reply then b=q.reply(m,b) or b end
  if m.processReply then m.processReply(m,b) end
end
local function measure(name, fn)
  local count = 0
  debug.sethook(function() count = count + 1 end, "", 1)
  fn()
  debug.sethook()
  worst[name] = math.max(worst[name] or 0, count)
  if count > 14000 then check(false, name .. " exceeds 14000: " .. count) end
end
local H = load(PATH .. "math.lua")
for i=1,#arg do
  if arg[i]=="--mixer-api" then modules.mixer_override=assert(loadfile(arg[i+1]))() end
end
eq(H.calibrated(-1000,18),-500,"pitch scale preserves sign")
eq(H.calibrated(1000,4.5),2000,"pitch scale clamp")
eq(H.calibrated(1000,0),nil,"zero measurement refused")
local lo,hi = H.switchRange(1000,2000); eq(lo,1500,"switch lower band");eq(hi,2100,"switch upper band")
eq(H.moved({301,200}),nil,"ambiguous movement refused");eq(H.moved({500,100}),1,"clear movement accepted")
local p = api("mixer_override").buildWritePayload({index=3,value=-1000})
eq(#p,3,"mixer write is one record");eq(p[1],3,"mixer index");eq(p[2],24,"signed mixer low")
eq(#api("mixer_override").buildWritePayload({index=4,value=0,timeout=3000}),5,"timed mixer length")
eq(#api("servo_override").buildWritePayload({servo_id=2,action=2001}),3,"release has no timeout")
eq(#api("servo_override_all").buildWritePayload({value=2001,timeout=500}),4,"safe timeout probe")
check(api("rc_command").parse({255,255,0,0,0,0,0,0,0,0}).commands[1] == -1,"signed RC command")
check(api("rx_channels").parse({1}) == nil,"truncated raw channel reply refused")
check(api("servo").parse({1}) == nil,"truncated servo reply refused")
check(api("motor_telemetry").parse({1}) == nil,"truncated telemetry reply refused")
local telem = {1}; for _=1,16 do telem[#telem+1]=0 end
telem[14],telem[15] = 156,255
eq(api("motor_telemetry").parse(telem).motors[1].temperature,-100,"signed ESC temperature")
local bad = {}; for i=1,#telem-1 do bad[i]=telem[i] end
check(api("motor_telemetry").parse(bad) == nil,"telemetry positive/negative length control")

local L = load(PATH .. "labels.lua")
-- Resolve the real locale bundle for geometry checks and scene exports.
local locale="en"
for i=1,#arg do if arg[i]=="--locale" then locale=arg[i+1] end end
local bundle = load("i18n/"..locale..".lua")
local i18n = load("i18n/init.lua").new(locale)
for k, value in pairs(L) do
  local key = type(value)=="string" and string.match(value,"^@i18n%((.-)%)@$")
  if key then
    local translated = bundle
    for part in string.gmatch(key,"[^.]+") do translated = translated and translated[part] end
    check(type(translated)=="string","I18N wizard label resolves: "..key)
    L[k] = translated or value
  end
end
L.steps = { L.sensors,L.receiver,L.modeSwitches,L.profiles,L.rates,L.swash,L.servoType,L.governor,L.motor,L.connect,
  L.escTelemetry,L.spinTest,L.servoDirectionCentre,L.controlDirections,L.level,L.bladePitch,L.tail,L.gyroCheck,L.finish }
local rawLabels = load(PATH .. "labels.lua")
-- Settings drawn as switches; the label drawn just before a switch names it.
local SETTING_SWITCHES = { geometryCorrection=true, bidirectionalDshot=true, rescueEnable=true, rescueFlip=true }
-- The simulated board has the firmware's own servo values, and Servo type asks about them. A walk keeps them
-- with Custom, the last entry.
local function chooseServo(item)
  if item.type ~= "choice" or type(item.set) ~= "function" or type(item.values) ~= "table" then return end
  local first = item.values[1]
  local swash = item.title == "@i18n(app.modules.helicopter_setup.cyclicServos)@" or item.title == L.cyclicServos
  local tail = item.title == "@i18n(app.modules.helicopter_setup.tailServo)@" or item.title == L.tailServo
  if type(first) ~= "string" or not (swash or tail) then return end
  if first == "@i18n(app.modules.helicopter_setup.notSet)@" or first == L.notSet then item.set(#item.values) end
end
local function settingSwitch(children, item)
  for j, it in ipairs(children) do
    if it == item then
      local before = children[j-1]
      local key = before and type(before.text)=="string" and string.match(before.text,"^@i18n%(app%.modules%.helicopter_setup%.([%w_]+)%)@$")
      return key ~= nil and SETTING_SWITCHES[key] == true
    end
  end
  return false
end
-- The header names the step in its own label; the rendered run counts a visit by that name.
local rawStepIndex = {}
for i, name in ipairs(rawLabels.steps) do rawStepIndex[name] = i end
check(#rawLabels.numberedSteps == 19 and rawLabels.numberedSteps[1] == "1. " .. rawLabels.sensors
  and rawLabels.numberedSteps[19] == "19. " .. rawLabels.finish, "step chooser entries are numbered like the source")
L.numberedSteps = {}
for i, name in ipairs(L.steps) do L.numberedSteps[i] = i .. ". " .. name end
do
  local manifest = assert(loadfile("src/rfsuite/app/manifest.lua"))()
  local numbered = 0
  for _, menu in pairs(manifest.menus or {}) do
    for _, entry in ipairs(menu.pages or {}) do
      local n = tonumber(string.match(entry.id or "", "^step_(%d%d)$") or "")
      if n and menu.title == "@i18n(app.modules.helicopter_setup.name)@" then
        check(string.sub(entry.title, 1, #(n .. ". @i18n(")) == n .. ". @i18n(", "menu entry " .. n .. " is numbered")
        numbered = numbered + 1
      end
    end
  end
  eq(numbered, 19, "all nineteen step entries in the wizard menu are numbered")
  -- The wizard is offered from MSP API 12.10 only: its entry in the Wizards menu and every tile of
  -- its own menu ask for it, as its page does.
  local gated, entries = 0, 0
  local function api1210(entry)
    local v = entry.minApiVersion
    return type(v) == "table" and v[1] == 12 and v[2] == 0 and v[3] == 10
  end
  for _, entry in ipairs(manifest.menus.wizards_menu.pages) do
    if entry.id == "helicopter_setup" then entries = entries + 1; if api1210(entry) then gated = gated + 1 end end
  end
  for _, entry in ipairs(manifest.menus.helicopter_setup_menu.pages) do
    entries = entries + 1; if api1210(entry) then gated = gated + 1 end
  end
  check(entries > 19 and gated == entries, "MENU every wizard entry asks for API 12.10 (" .. gated .. "/" .. entries .. ")")
  -- Done marks: each step tile reads its bit of the connected FC's completion record.
  local steps = {}
  for _, entry in ipairs(manifest.menus.helicopter_setup_menu.pages) do
    local n = tonumber(string.match(entry.id or "", "^step_(%d%d)$") or "")
    if n then steps[n] = entry end
  end
  local session = _G.rfsuite.session
  local kept = session.helicopterSetupHistory
  session.helicopterSetupHistory = { id = session.mcu_id, mask = 5 }
  check(type(steps[1].doneWhen) == "function" and steps[1].doneWhen() == true and steps[2].doneWhen() == false
    and steps[3].doneWhen() == true, "MENU step tiles follow the connected FC's completion record")
  session.helicopterSetupHistory = { id = "another-board", mask = 7 }
  check(steps[1].doneWhen() == false, "MENU another FC's record never marks a tile")
  session.helicopterSetupHistory = kept
end
-- With a menu, the wizard is opened the way the Suite opens it: a step entry, or Complete setup.
local function beginWorld(ctx)
  q.messages,q.sent = {},{}
  local w = load(PATH .. "controller.lua").new(runtime,load(PATH .. "transport.lua"),H,L)
  w.i18n=i18n
  w.powerFields,w.powerApiVersion=load("lib/power_fields.lua"),load("lib/api_version.lua")
  w.scheme=SCHEME;w.palette=load("lib/color_schemes.lua").colors(SCHEME)
  w.newAttitudeView=load(PATH .. "attitude_view.lua").new
  w.newServoCard=load(PATH .. "servo_grid.lua").append
  load(PATH .. "forms.lua").attach(w,load("lib/port_labels.lua"));load(PATH .. "workflow.lua").attach(w);load(PATH .. "navigation.lua").attach(w,ctx)
  load(PATH .. "esc_link.lua").attach(w,load("lib/esc_params.lua"),load("lib/esc_status.lua"))
  w.requestRebuild = function() w.rebuilds = (w.rebuilds or 0)+1 end
  -- Controller-only worlds have no telemetry poller: both packed FC state words are live.
  local packed = load("lib/system_state.lua")
  w.systemStatus, w.systemConfig = packed.decode("system_status", 0), packed.decode("system_config", 0)
  w:load()
  return w
end
local function world()
  local w=beginWorld()
  for _=1,1000 do measure("wakeup",function() w:tick() end);pump(); ticks=ticks+1; if w.ready or w.error then break end end
  check(w.ready and not w.error,"initial configuration read")
  check(w.overview==true,"initial step overview is available")
  w:startStep(1,true)
  w:tick(); pump(); ticks=ticks+1
  return w
end
local w = world()
check(w.timed,"timeout capability proved per override parser")
eq(q.sent[1].command,119,"the ARM box bit is read before the arming block")
eq(q.sent[2].command,101,"the arming state is read before the arming block")
eq(q.sent[3].command,99,"arming disabled before configuration writes")
eq(q.sent[3].payload[1],1,"arming disabled payload")
local steps = { "sensors","receiver","modes","profiles","rates","swash","servoType","governor","motor","connect",
  "escTelemetry","throttle","servos","direction","level","pitch","tail","gyro","finish" }
local view = load(PATH .. "view.lua")
local diagrams = load(PATH .. "diagrams.lua")
for i=1,#arg do if arg[i]=="--view" then view=assert(loadfile(arg[i+1]))() end end
local exported = {}
local function resolve(t)
  local out = {}
  -- A line with a points getter is shown once its points were read: read them before visible.
  if type(t.pts) == "function" then t.pts() end
  for k,v in pairs(t) do
    if type(v) == "function" then
      if k=="pos" then
        local x,y=v()
        assert(type(x)=="number" and type(y)=="number" and x>=0 and y>=0,"LVGL pos returns two coordinates")
        out[k]={x,y}
      elseif k=="pts" then out[k]=resolve(v())
      elseif k=="text" or k=="get" or k=="active" or k=="visible" or k=="color" or k=="file" then out[k] = v()
      elseif k=="display" and t.get then out[k] = v(t.get()) end
    elseif type(v)=="table" then out[k] = resolve(v)
    else out[k] = v end
  end
  return out
end
local historyPreview=world()
load(PATH.."history.lua").attach(historyPreview,load(PATH.."history_store.lua"))
load(PATH.."feedback.lua").attach(historyPreview,load("lib/system_state.lua"),{})
historyPreview.history:publish(1)
for _,size in ipairs({{480,272},{480,320},{800,480}}) do
  local loadingPage=load(PATH.."page.lua")
  local loadingCtx={w=size[1],h=size[2],children={},requestRebuild=function() end}
  loadingPage.build(loadingCtx)
  for _=1,12 do loadingPage.wakeup(loadingCtx) end
  loadingCtx.children={};loadingPage.build(loadingCtx)
  local snapshot=resolve(loadingCtx.children)
  for _,node in ipairs(snapshot) do
    if type(node.text)=="string" then
      local key=string.match(node.text,"^@i18n%(app%.modules%.helicopter_setup%.([%w_]+)%)@$")
      if key then node.text=bundle.app.modules.helicopter_setup[key] end
    end
  end
  exported[#exported+1]={step=0,name="loading",task="loading",width=size[1],height=size[2],children=snapshot}
  loadingPage.onClose()
  historyPreview.error,historyPreview.statusFailure=nil,nil
  historyPreview.overview,historyPreview.historyMode=nil,nil
  historyPreview.activeModelName="Model01"
  historyPreview.modelPreparationRequired,historyPreview.modelPreparationDone=true,nil
  historyPreview:buildModelPreparation()
  local modelScene=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not modelScene.done do modelScene:step() end
  exported[#exported+1]={step=0,name="model-preparation",task="model",width=size[1],height=size[2],children=resolve(modelScene.children)}
  historyPreview.modelPreparationCard,historyPreview.modelPreparationRequired=nil,nil
  historyPreview.overview,historyPreview.historyMode=nil,true
  historyPreview:buildHistory();historyPreview.message=L.ready
  local menu=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not menu.done do menu:step() end
  exported[#exported+1]={step=0,name="history",width=size[1],height=size[2],children=resolve(menu.children)}
  historyPreview.historyMode=nil;historyPreview.singleStep=true;historyPreview.step=13
  historyPreview:updateHistoryHints();historyPreview:buildPreparation()
  local preparation=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not preparation.done do preparation:step() end
  exported[#exported+1]={step=0,name="preparation",task="prepare",width=size[1],height=size[2],children=resolve(preparation.children)}
  historyPreview.error,historyPreview.statusFailure="status: timeout",true
  local failure=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not failure.done do failure:step() end
  exported[#exported+1]={step=0,name="status-error",task="status-error",width=size[1],height=size[2],children=resolve(failure.children)}
  -- An ESC calibration cut off by an error: what to do about the ESC, then the reason, then Retry, each in a place of its own.
  historyPreview.escStage="cut"
  for _,reason in ipairs({{"status: stale",true},{"link",false},{"motor: max_retries",false}}) do
    historyPreview.error,historyPreview.statusFailure=reason[1],reason[2]
    local cut=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
    while not cut.done do cut:step() end
    local warning,why,retry,back
    for _,node in ipairs(resolve(cut.children)) do
      if node.text==L.fullThrottleInterrupted then warning=node elseif node.text==historyPreview:errorText() then why=node
      elseif node.text==L.retry then retry=node elseif node.text==L.back then back=node end
    end
    check(warning and why and retry and warning.y+warning.h<=why.y and why.y+(why.h or 20)<=retry.y and retry.y+retry.h<=(back and back.y or size[2]),
      "calibration cut off, "..reason[1]..": the ESC, the reason and Retry on "..size[1].."x"..size[2])
  end
  historyPreview.escStage=nil
  historyPreview.error,historyPreview.statusFailure=nil,nil
  -- The memory stop: with unsaved changes, without, and with a release not confirmed. Everything
  -- stays on the screen and its buttons end above the footer's Back.
  local savedDirty=historyPreview.dirty
  for _,variant in ipairs({{"memory-stop-changes",{motor_config=true}},{"memory-stop",{}},{"memory-stop-cleanup",{},true}}) do
    historyPreview.error,historyPreview.memoryStop=variant[3] and "cleanup: x" or "memory",true
    historyPreview.dirty,historyPreview.cleanupFailed=variant[2],variant[3]
    local stop=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
    while not stop.done do stop:step() end
    local nodes=resolve(stop.children)
    local backY,lowest,inside=nil,0,true
    for _,node in ipairs(nodes) do
      if node.x and node.y and node.w and node.h then
        if node.x<0 or node.y<0 or node.x+node.w>size[1] or node.y+node.h>size[2] then inside=false end
      end
      if node.type=="button" and node.text==L.back then backY=node.y end
      if node.type=="button" and (node.text==L.saveExit or node.text==L.discardExit or node.text==L.closeWizard) then
        lowest=math.max(lowest,node.y+node.h)
      end
    end
    check(inside,variant[1].." stays on a "..size[1].."x"..size[2].." screen")
    check(backY and lowest>0 and lowest<backY,variant[1].." buttons end above Back on "..size[1].."x"..size[2])
    exported[#exported+1]={step=0,name=variant[1],task=variant[1],width=size[1],height=size[2],children=nodes}
  end
  historyPreview.error,historyPreview.memoryStop,historyPreview.dirty,historyPreview.cleanupFailed=nil,nil,savedDirty,nil
  historyPreview.recoveryRequired=true;historyPreview:buildModelPreparation()
  local recovery=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not recovery.done do recovery:step() end
  exported[#exported+1]={step=0,name="recovery",task="recovery",width=size[1],height=size[2],children=resolve(recovery.children)}
  historyPreview.recoveryRequired,historyPreview.recoveryCard=nil,nil
  historyPreview.disconnectExit=true
  local disconnected=view.new(historyPreview,{w=size[1],h=size[2]},diagrams)
  while not disconnected.done do disconnected:step() end
  exported[#exported+1]={step=0,name="disconnected",task="disconnected",width=size[1],height=size[2],children=resolve(disconnected.children)}
  historyPreview.disconnectExit=nil
end
-- Properties each widget type already used on the radio; lvgl.build raises "Invalid property" on others.
RADIO_PROPS={}
for t,keys in pairs({label="color,font,h,pos,text,type,visible,w,x,y,align",
  momentaryButton="active,color,h,press,release,text,textColor,type,w,x,y",numberEdit="active,display,get,h,max,min,set,type,w,x,y",
  button="active,color,font,h,press,text,textColor,type,visible,w,x,y",choice="active,get,h,set,title,type,values,w,x,y",
  rectangle="color,filled,h,thickness,type,w,x,y",line="color,pts,thickness,type,visible",
  image="file,h,type,visible,w,x,y",toggle="active,get,h,set,type,w,x,y"}) do
  RADIO_PROPS[t]={};for k in string.gmatch(keys,"[^,]+") do RADIO_PROPS[t][k]=true end
end
for _, size in ipairs({ {480,272},{480,320},{800,480} }) do
  for n,name in ipairs(steps) do
    w.step, w.stepKey, w.rebootPending, w.transition = n,name,nil,nil
    w.wideScreen = size[1] >= 700
    -- Rendered with a host that opens pages, so the extra buttons are laid out too.
    w.openPage = function() end
    measure("definition",function() w.cards = load(PATH .. "steps/" .. name .. ".lua")(w) end)
    if n==5 then
      -- The previews show the values a profile read from the FC holds, not placeholders.
      local tuning=load("tasks/msp/api/rc_tuning.lua");w.rateTunings=w.rateTunings or {}
      for _,p in ipairs(w.rateProfiles) do w.rateTunings[p]=w.rateTunings[p] or tuning.parse(tuning.simulatorResponse) end
    end
    if n==2 then
      w.data.rx_channels={channels={1500,1500,1500,1500,1500,1500,1500,1500}}
      w.data.rx_channels.channels[w.data.rx_map.throttle+1]=1000
      w.rxChannelsAt=getTime();w.rx.low,w.rx.high=1000,2000
    end
    check(type(w.cards)=="table" and #w.cards>0,name.." has cards")
    for c, card in ipairs(w.cards) do
      w.card = c
      local job
      measure("view",function() job = view.new(w,{ w=size[1],h=size[2] },diagrams) end)
      while not job.done do measure("view slice",function() job:step() end) end
      measure("reactive",function() resolve(job.children) end)
      for _,item in ipairs(job.children) do
        if item.y and item.h then check(item.y+item.h<=size[2],name.." fits height") end
        if size[1]>=700 and item.type=="label" and item.y==50 and item.text==card.title and card.art~="attitude" then
          -- A badge (Required) takes the right end of the title band.
          check(item.w>=size[1]-40-(card.badge and 160 or 0),name.." card title spans the full width on large screens")
        end
        local known=RADIO_PROPS[item.type]
        check(known~=nil,name.." widget type "..tostring(item.type).." is known on the radio")
        for key in pairs(item) do
          if known and not known[key] then check(false,name.." "..item.type.." property '"..tostring(key).."' is known on the radio") end
        end
        if item.type=="choice" and item.values and #item.values==2 then
          check(not ((item.values[1]==L.no or item.values[1]=="@i18n(app.modules.helicopter_setup.no)@") and
            (item.values[2]==L.yes or item.values[2]=="@i18n(app.modules.helicopter_setup.yes)@")),
            name.." a yes/no answer is a toggle, not a native list")
        end
        if card.servo and item.type=="button" and type(item.text)=="string" and (#item.text<=4 or size[1]>=700) then
          local big=size[1]>=700
          check(item.w>=#item.text*(item.font==SMLSIZE and (big and 8 or 6) or (big and 12 or 8))+12,name.." servo button label fits "..size[1].."x"..size[2])
        end
        if item.type=="line" then
          local pts=type(item.pts)=="function" and item.pts() or item.pts
          for _,point in ipairs(pts) do
            check(type(point)=="table" and #point==2 and point[1]%1==0 and point[2]%1==0 and
              point[1]>=0 and point[2]>=0 and point[1]<size[1] and point[2]<size[2],name.." safe LVGL points")
          end
        end
      end
      if card.art then
        local lines,images=0,0
        for _,item in ipairs(job.children) do
          if item.type=="line" then lines=lines+1 end
          if item.type=="image" then
            images=images+1
            -- The picture ships in the package, and its frame keeps the 220x160 aspect.
            local file=item.file
            if type(file)=="function" then file=file() end
            local rel=string.sub(file or "",1,#BASE)==BASE and string.sub(file,#BASE+1) or nil
            local f=rel and io.open("src/rfsuite/"..rel,"rb")
            check(f~=nil,name.." picture "..tostring(file).." exists in the package")
            if f then f:close() end
            check(item.w>0 and item.h>0 and math.abs(item.w*160-item.h*220)<=220,name.." picture frame keeps its aspect on "..size[1].."x"..size[2])
            -- The 154x112 small pictures are drawn at their own size or reduced, never enlarged.
            check((string.find(file or "","/gfx/small",1,true)~=nil)==(item.w<=154 and item.h<=112),name.." picture set fits its frame on "..size[1].."x"..size[2])
          end
        end
        check(lines>=4 or images==1,name.." illustrates the task on "..size[1].."x"..size[2])
      end
      if c==1 then exported[#exported+1] = {step=n,name=name,width=size[1],height=size[2],children=resolve(job.children)} end
      if n==1 and c==4 then
        w.data.attitude={roll=0,pitch=0,yaw=0};w.attitudeAt=getTime()
        w.attitudeView:update(w.data.attitude,w.attitudeAt,getTime(),true)
      end
      if ((n==3 or n==5 or n==8 or n==9 or n==10 or n==11 or n==12) and c>1) or (n==1 and c>1) or (n==2 and c>1) or (n==6 and c>1) or (n==7 and c==2) or ((n==15 or n==16 or n==17) and c==2) or (n==13 and c>1) or ((n==14 or n==18) and c>1) then
        exported[#exported+1] = {step=n,name=name,task=c,width=size[1],height=size[2],children=resolve(job.children)}
      end
      if n==6 and c==4 then
        -- The closing card shows every value of the step; nothing is edited on it.
        for _,r in ipairs(card.rows) do check(r.kind=="value","swash set card only shows values") end
        check(#card.rows==6,"swash set card shows type, rotor, tail, tail output, yaw input rate and TTA")
      end
      if n==6 and c<=3 then
        -- Each of the three cards swaps its picture in the existing scene when its value moves.
        local m=w.data.mixer_config
        local field=({"swash_type","main_rotor_dir","tail_rotor_mode"})[c]
        local values=({{2,5},{0,1},{0,1}})[c]
        local old=m[field]
        local function picture()
          for _,item in ipairs(job.children) do
            if item.type=="image" then return type(item.file)=="function" and item.file() or item.file end
          end
        end
        local count=#job.children
        m[field]=values[1]
        if c==1 then exported[#exported+1] = {step=n,name=name,task="120",width=size[1],height=size[2],children=resolve(job.children)} end
        local first=picture()
        m[field]=values[2]
        local second=picture()
        check(first~=nil and second~=nil and first~=second,"swash card "..c.." picture follows "..field)
        eq(#job.children,count,"changing "..field.." keeps the scene")
        m[field]=old
        if c==1 then
          -- swash_type 1..6 is Direct, 120, 135, 140, 90L, 90V; a motor tail drops servo 4.
          local tail,rear=m.tail_rotor_mode,w.swashRear
          m.tail_rotor_mode=1;w.swashRear=false
          for s,want in ipairs({"swash%-direct","swash%-120%-front","swash%-135%-front","swash%-140%-front","swash%-90l","swash%-90v"}) do
            m.swash_type=s
            check(string.find(picture() or "","/"..want.."%.png$")~=nil,"swash type "..s.." shows its own layout")
          end
          m.swash_type=3;w.swashRear=true;m.tail_rotor_mode=0
          check(string.find(picture() or "","/swash%-135%-rear%-tail%.png$")~=nil,"servo 1 behind and a servo tail show in the layout")
          w.swashRear=nil
          check(string.find(picture() or "","/swash%-135%-rear%-tail%.png$")~=nil,"servo 1 is shown at the rear until the pilot says otherwise")
          m.tail_rotor_mode,w.swashRear=tail,rear;m[field]=old
        end
      end
    end
  end
end
-- Step code leaves with its step: once every step has been visited and left, nothing the
-- controller still reaches (tables, and the upvalues of functions) is code from a step file.
-- Answers and measurements may stay for the whole visit; closures over a step's locals may not.
do
  local function stepCode(f)
    local source = debug.getinfo(f, "S").source
    return string.find(source, "/steps/", 1, true) ~= nil
  end
  local seen, found = {}, {}
  local function scan(v, path)
    if seen[v] then return end
    if type(v) == "table" then
      seen[v] = true
      for key, value in pairs(v) do
        if type(value) == "table" or type(value) == "function" then scan(value, path .. "." .. tostring(key)) end
      end
    elseif type(v) == "function" then
      seen[v] = true
      if stepCode(v) then found[#found + 1] = path; return end
      -- The test stubs reach the exported scenes; only shipped code is followed.
      if string.find(debug.getinfo(v, "S").source, "src/rfsuite/", 1, true) == nil then return end
      for i = 1, 255 do
        local name, value = debug.getupvalue(v, i)
        if not name then break end
        if type(value) == "table" or type(value) == "function" then scan(value, path .. "^" .. name) end
      end
    end
  end
  w.validate, w.onLive, w.commit, w.cards, w.card, w.overview = nil, nil, nil, nil, 1, true
  local job = view.new(w, { w = 480, h = 272 }, diagrams)
  while not job.done do job:step() end
  seen[w.L], seen[_G] = true, true
  scan(w, "w")
  for _, path in ipairs(found) do check(false, "step code outlives its step: " .. path) end
  check(#found == 0, "no step code is reachable after every step was left")
  -- Positive control: a step function planted on a table that outlives the step is found.
  w.rx = w.rx or {}
  w.rx.control = loadfile(ROOT .. PATH .. "steps/receiver.lua")
  seen, found = {}, {}
  seen[w.L], seen[_G] = true, true
  scan(w, "w")
  check(#found == 1 and found[1] == "w.rx.control", "the step-code scan finds a planted step function")
  w.rx.control = nil
  w.overview = nil
end
-- Additional picture variants use the same card definitions as the normal walk.
for _,size in ipairs({{480,272},{480,320},{800,480}}) do
  local function export(name,task,prepare,card)
    w.rebootPending=nil
    if prepare then prepare() end
    for n,key in ipairs(steps) do if key==name then w.step=n;break end end
    w.cards=load(PATH.."steps/"..name..".lua")(w);w.card=card or 1
    local job=view.new(w,{w=size[1],h=size[2]},diagrams)
    while not job.done do job:step() end
    exported[#exported+1]={step=w.step,name=name,task=task,width=size[1],height=size[2],children=resolve(job.children)}
  end
  -- The step menu behind a card's header, opened on step 5 with step 1 recorded done.
  local history=w.history
  w.history={mask=1}
  export("rates","step-menu",function() w.stepMenu=true end)
  w.stepMenu,w.history=nil,history
  for _,value in ipairs({1000,1900}) do
    export("modes",value==1000 and "off" or "on",function()
      w.data.mode_ranges.mode_ranges[1]={id=0,auxChannelIndex=0,range={start=1800,["end"]=2100}}
      w.data.rc={channels={1500,1500,1500,1500,1500,value}}
    end)
  end
  export("connect","restart",function() w.rebootPending=true end)
  local features=w.data.feature_config.enabledFeatures
  export("governor","throttle-type",function()
    w.data.feature_config.enabledFeatures=features | (1<<26)
  end,2)
  w.data.feature_config.enabledFeatures=features
  local protocol=w.data.motor_config.motor_pwm_protocol
  for card=1,3 do
    export("throttle","pwm-"..card,function() w.data.motor_config.motor_pwm_protocol=0 end,card)
  end
  w.data.motor_config.motor_pwm_protocol=protocol
  export("throttle","non-pwm",function() w.data.motor_config.motor_pwm_protocol=5 end)
  w.data.motor_config.motor_pwm_protocol=protocol
  local ranges=w.data.adjustment_ranges.adjustment_ranges
  local pid,rate=ranges[1],ranges[2]
  for card=1,3 do
    export("rates","profile-"..card,function()
      ranges[1]=H.mapped(2,1,1000,2000,1,3);ranges[2]=H.mapped(1,1,1000,2000,1,3)
      w.rateStyles={[0]=1,[1]=2,[2]=3}
      local tuning=load("tasks/msp/api/rc_tuning.lua");w.rateTunings=w.rateTunings or {}
      for p=0,2 do w.rateTunings[p]=w.rateTunings[p] or tuning.parse(tuning.simulatorResponse) end
    end,card)
  end
  ranges[1],ranges[2]=pid,rate;w.rateStyles={}
  local telemetry=w.data.esc_sensor_config.protocol
  export("escTelemetry","castle",function() w.data.motor_config.motor_pwm_protocol=9 end,2)
  w.data.motor_config.motor_pwm_protocol=protocol
  export("escTelemetry","off",function() w.data.esc_sensor_config.protocol=0 end,2)
  w.data.esc_sensor_config.protocol=telemetry
  for _,mode in ipairs({1,2}) do
    export("tail",mode==2 and "bidirectional" or "motor",function() w.data.mixer_config.tail_rotor_mode=mode end)
  end
  w.data.mixer_config.tail_rotor_mode=0
  -- The cyclic servo types, and a rate no type has (no type chosen, drawn as the live waveform).
  for _,preset in ipairs({{50,1520,"analog"},{165,1520,"digital"},{333,1520,"hiend-digital"},{560,760,"narrow-band"},{210,1520,"none"}}) do
    export("servoType","type-"..preset[3],function()
      for _,servo in pairs(w.data.servo_configurations.servos) do
        servo.rate,servo.mid,servo.max=preset[1],preset[2],preset[2]==760 and 250 or 700
      end
    end)
  end
end
-- Multi-frame previews prove that parameter/live bindings update one scene.
for _,size in ipairs({{480,272},{480,320},{800,480}}) do
  local samples={
    {name="direction",card=1,group="command",values={-500,0,500,0},apply=function(value)
      w.data.rc_command={commands={value,0,0,0,0}}
    end},
    {name="modes",card=1,group="switch",values={1000,1900,1000},apply=function(value)
      w.data.mode_ranges.mode_ranges[1]={id=0,auxChannelIndex=0,range={start=1800,["end"]=2100}}
      w.data.rc={channels={1500,1500,1500,1500,1500,value}}
    end},
    {name="sensors",card=4,group="attitude-roll",values={0,30,0,-30,0},apply=function(value)
      w.data.attitude={roll=value,pitch=0,yaw=0};w.attitudeAt=getTime()
      w.attitudeView:update(w.data.attitude,w.attitudeAt,getTime(),true)
    end},
    {name="sensors",card=4,group="attitude-pitch",values={0,30,0,-30,0},apply=function(value)
      w.data.attitude={roll=0,pitch=value,yaw=0};w.attitudeAt=getTime()
      w.attitudeView:update(w.data.attitude,w.attitudeAt,getTime(),true)
    end},
    {name="rates",card=1,group="rates",values={1,2,3},apply=function(value) w.rateStyles[w.rateProfiles[1]]=value end},
    {name="servoType",card=1,group="pulses",values={50,165,333,560},apply=function(value)
      for _,index in ipairs(w.cards[1].servoIndices) do
        local servo=w.data.servo_configurations.servos[index]
        servo.rate,servo.mid,servo.max=value,value==560 and 760 or 1520,value==560 and 250 or 700
      end
      if w.refreshPulse then w.refreshPulse() end
    end},
    {name="swash",card=1,group="geometry",values={2,5,6},apply=function(value) w.data.mixer_config.swash_type=value end}
  }
  for _,sample in ipairs(samples) do
    for n,name in ipairs(steps) do if sample.name==name then w.step=n;break end end
    w.cards=load(PATH.."steps/"..sample.name..".lua")(w);w.card=sample.card
    local job=view.new(w,{w=size[1],h=size[2]},diagrams)
    while not job.done do job:step() end
    local count=#job.children
    for n,value in ipairs(sample.values) do
      sample.apply(value)
      exported[#exported+1]={step=w.step,name=sample.name,width=size[1],height=size[2],
        motion=sample.group,frame=n,input=value,children=resolve(job.children)}
      eq(#job.children,count,"motion preview retains scene objects")
    end
  end
end
eq(#steps,19,"exact step count")
-- ARM is learned from AUX1 only. ExpressLRS 4.x also outputs the arm flag on CH14 (AUX9),
-- which moves with the arm switch; Rescue/Trainer keep the free search.
do
  local m=world()
  local function listen(id,moves)
    m.data.boxids.box_ids={0,53,47}
    local slots={};for i=1,20 do slots[i]={id=0,auxChannelIndex=0,range={start=900,["end"]=900}} end
    m.data.mode_ranges.mode_ranges=slots;m.data.mode_ranges_extra.mode_ranges_extra={}
    for n,name in ipairs(steps) do if name=="modes" then m.step=n end end
    load(PATH.."steps/modes.lua")(m)
    local base={};for i=1,14 do base[i]=i<=5 and 1500 or 1000 end
    m.modeListen.id,m.modeListen.base,m.modeListen.untilAt=id,base,ticks+1500
    m.modeListen.aux,m.modeListen.value,m.modeListen.at=nil,nil,nil
    local now={};for i=1,14 do now[i]=moves[i] or base[i] end
    m.onLive("rc",{channels=now});ticks=ticks+50;m.onLive("rc",{channels=now})
    for _,r in ipairs(m.data.mode_ranges.mode_ranges) do
      if r.id==id and r.range.start<r.range["end"] then return r end
    end
  end
  local r=listen(0,{[6]=1900,[14]=1900})
  eq(r and r.auxChannelIndex,0,"ARM with a mirrored CH14 lands on AUX1")
  eq(listen(0,{[7]=1900}),nil,"ARM ignores a switch on another AUX")
  r=listen(53,{[7]=1900})
  eq(r and r.auxChannelIndex,1,"Rescue still found on any AUX")
end
-- Live replies update cached values, never the scene.
w.step,w.error,w.transition,w.rebuilds = 14,nil,nil,0
w.data.rc_command = {commands={0,0,0,0,0}}
for _=1,300 do w:tick();pump();ticks=ticks+2 end
eq(w.rebuilds,0,"live replies do not rebuild")
-- Release queued/in-flight hold writes as well as the locally held state.
w.holds = {}; w:hold("servo",0,400); w:hold("mixer",1,2502)
w.bus:add({api="servo_override",write=true,override=true,data={servo_id=0,action=400,timeout=3000}})
local firstRelease=#q.sent+1
w:release()
for _=1,20 do measure("cleanup reply",pump) end
check(next(w.holds)==nil,"leaving releases held state")
for _,j in ipairs(w.bus.jobs) do check(not j.override,"leaving drops unsent override job") end
local releases = {};for i=firstRelease,#q.sent do local m=q.sent[i];releases[m.command] = true end
check(releases[193] and releases[191],"servo and mixer OFF acknowledged on leave")
do
  local cleanup = world()
  cleanup:hold("servo",0,400)
  cleanup:release()
  local sentBefore, id = #q.sent, _G.rfsuite.session.mcu_id
  check(cleanup:cleanupLeft()>0,"cleanup queued for the original board")
  _G.rfsuite.session.mcu_id = id .. "-other"
  for _=1,20 do pump() end
  eq(#q.sent,sentBefore,"cleanup sends no OFF to another board")
  check(cleanup.cleanupFailed and cleanup.needsRelease and cleanup:cleanupLeft()==0,"withheld cleanup remains owed")
  _G.rfsuite.session.mcu_id = id
end
do
  local trial = world()
  local mod = api("esc_sensor_trial")
  trial.bus.apis.esc_sensor_trial = mod
  trial.trial = {api="esc_sensor_trial"}
  local before = #q.sent
  trial:stopTrial()
  pump()
  local sent = q.sent[before+1]
  check(sent and sent.command==mod.command and sent.payload[1]==2,"trial cancellation reaches its controller")
  trial.trial = {api="esc_sensor_trial"}
  trial:stopTrial()
  local id = _G.rfsuite.session.mcu_id
  _G.rfsuite.session.mcu_id = id .. "-other"
  pump()
  eq(#q.sent,before+1,"trial cancellation is withheld from another controller")
  _G.rfsuite.session.mcu_id = id
  -- The link is back and has not been read yet: the end is refused, and the log says so.
  local link, log, warned = linkNow(), trial.log, nil
  link.cleaned = false
  trial.log = function(_, level, fmt, ...) if level=="warn" then warned = string.format(fmt, ...) end end
  trial.trial = {api="esc_sensor_trial"}
  trial:stopTrial()
  link.cleaned, trial.log = true, log
  check(warned and string.find(warned,"esc_sensor_trial",1,true) and string.find(warned,"read_required",1,true),"a refused trial cancellation is logged")
  check(not trial.needsRelease and trial.trial==nil,"and nothing is owed for it")
end
-- An API version of 12.10 without #541 must use persistent three-byte writes.
legacy=true
local old=world();check(not old.timed,"12.10 without timeouts is detected")
old:hold("servo",0,400)
for _=1,20 do old:tick();pump();ticks=ticks+1 end
for _,m in ipairs(q.sent) do if m.command==193 and m.payload[2]==144 then eq(#m.payload,3,"legacy hold has no timeout") end end
legacy=false
local sent=#q.sent;armed=true
for _=1,20 do old:tick();pump();ticks=ticks+1 end
eq(#q.sent,sent,"armed dispatch stops")
check(old.motorHold==nil and next(old.holds)==nil,"armed transition clears desired holds")
armed=false
-- A write error must not save or advance the wizard.
w=world();w.step=9;w.data.motor_config.motor_pole_count_0=14;w:touch("motor_config");failCommand=222
w:save(function() w.advanced=true end)
for _=1,500 do w:tick();pump();ticks=ticks+1;if w.error then break end end
check(w.error and not w.advanced,"failed write blocks advance")
local eeprom=false;for _,m in ipairs(q.sent) do if m.command==250 then eeprom=true end end
check(not eeprom,"failed write never reaches EEPROM")
failCommand=nil
-- Low radio memory. The figure is read at the page's post-build collect; below the warn level the
-- status line says so, below the stop level every override is released before the stop screen is
-- built, and nothing new starts from it. Without the platform function nothing changes.
do
  local savedFree=getAvailableMemory
  local function stopScreen(world)
    local scene=view.new(world,{w=480,h=272},diagrams)
    while not scene.done do scene:step() end
    local texts={}
    for _,item in ipairs(scene.children) do
      local text=type(item.text)=="function" and item.text() or item.text
      if type(text)=="string" then texts[text]=item end
    end
    return texts
  end
  w=world();w.rebuilds=0
  load(PATH.."feedback.lua").attach(w,load("lib/system_state.lua"),{})
  getAvailableMemory=nil;w:checkMemory()
  check(not w.memoryLow and not w.memoryStop,"no memory function: the guard does nothing")
  getAvailableMemory=function() return 1000 end;w:checkMemory()
  check(not w.memoryLow and not w.memoryStop,"the simulator's constant reading is not a low heap")
  getAvailableMemory=function() return 600*1024 end;w:checkMemory()
  check(not w.memoryLow and not w.memoryStop,"plenty of memory changes nothing")
  getAvailableMemory=function() return 300*1024 end;w:checkMemory()
  check(w.memoryLow and not w.memoryStop,"below the warn level the wizard warns and goes on")
  w.message=L.ready
  eq(w:feedbackText(),L.memoryLow,"the warning is on the status line")
  w.message=L.pendingSave
  eq(w:feedbackText(),L.memoryLow,"the warning replaces the unsaved-changes reminder")
  w.message=L.tailPinRefused
  eq(w:feedbackText(),L.tailPinRefused,"the warning never hides an answer to the pilot")
  w.message=L.ready
  eq(w.rebuilds,0,"the warning builds no scene")
  -- Below the stop level with a servo and a mixer test held and an unsaved change.
  w:hold("servo",0,400);w:hold("mixer",1,2502);w:touch("motor_config")
  for _=1,6 do w:tick();pump();ticks=ticks+1 end
  check(next(w.holds)~=nil,"tests are held before the stop")
  w.buildRequested=true
  -- The stop fires on the exit question, with a profile loop cut off half way.
  w.confirmExit,w.restoreProfile=true,2
  local inputs={}
  local fields={"step","card","cards","confirmExit","disconnectExit","overview","historyFailure","error","stepMenu"}
  for i,name in ipairs(fields) do inputs[i]=w[name] end
  q.sent={}
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  eq(w.memoryStop,"releasing","below the stop level the wizard stops")
  local unchanged=true
  for i,name in ipairs(fields) do if inputs[i]~=w[name] then unchanged=false end end
  check(unchanged,"the stop changes no scene input until the releases are answered")
  check(next(w.holds)==nil and w.motorHold==nil,"the stop drops every held test")
  check(w.buildRequested==nil,"the stop drops a card build still owed")
  check(not w.error,"the stop screen waits for the releases")
  for _=1,60 do w:tick();pump();ticks=ticks+1;if w.memoryStop==true then break end end
  eq(w.memoryStop,true,"the stop screen follows the releases")
  eq(w.error,"memory","the stop is shown as the visit's end")
  check(not w.confirmExit and w.restoreProfile==nil,"the stop screen replaces the exit question")
  local reselected=false
  for _,m in ipairs(q.sent) do
    if m.command==api("set_pid_profile").command and m.payload[1]==2 then reselected=true end
  end
  check(reselected,"a profile loop cut off by the stop selects its profile again")
  local offs={}
  for _,m in ipairs(q.sent) do offs[m.command]=(offs[m.command] or 0)+1 end
  eq(offs[api("servo_override").writeCommand],8,"every servo override released")
  eq(offs[api("mixer_override").writeCommand],4,"every mixer override released")
  eq(offs[api("motor_override").writeCommand],4,"every motor override released")
  check(not w.cleanupFailed,"the releases were confirmed")
  local step,card=w.step,w.card
  w:navigate(step,card+1);w:next();w:retry();w:back();w:openStepMenu();w:requestSteps()
  for _=1,20 do w:tick();pump();ticks=ticks+1 end
  check(w.step==step and w.card==card,"from the stop no card is reached")
  check(w.error=="memory" and w.memoryStop==true,"from the stop Retry does not resume")
  check(not w.stepMenu and not w.confirmExit,"from the stop neither the step menu nor the exit question opens")
  check(not w.closing,"Back with unsaved changes does not close")
  local texts=stopScreen(w)
  check(texts[L.memoryStop]~=nil,"the stop screen says why")
  check(texts[L.saveExit]~=nil and texts[L.discardExit]~=nil and texts[L.retry]==nil,"with unsaved changes it offers save and discard, no Retry")
  -- A failure while stopped keeps the stop screen.
  w:fail("cleanup","x")
  texts=stopScreen(w)
  check(w.memoryStop==true and texts[L.memoryStop]~=nil and texts[L.retry]==nil,"a later failure keeps the stop screen")
  w.error="memory"
  -- Save and close from the stop: the change is written, nothing is copied, the page closes.
  local savedTable=w.saved.motor_config
  w.closed=nil;w.requestClose=function() w.closed=true end
  q.sent={}
  texts[L.saveExit].press()
  for _=1,800 do w:tick();pump();ticks=ticks+1;if w.closed then break end end
  check(w.closed,"save and close from the stop closes the wizard")
  local eepromAt,unlockAt
  for i,m in ipairs(q.sent) do
    if m.command==250 then eepromAt=i end
    if m.command==99 and m.payload[1]==0 then unlockAt=i end
  end
  check(eepromAt and unlockAt and eepromAt<unlockAt,"the change is saved before arming is allowed again")
  check(w.saved.motor_config==savedTable,"no configuration copy is taken after the stop")
  -- Without unsaved changes the stop offers Close, and Back closes too.
  w=world()
  getAvailableMemory=function() return 100*1024 end;w:checkMemory()
  for _=1,60 do w:tick();pump();ticks=ticks+1;if w.memoryStop==true then break end end
  texts=stopScreen(w)
  check(texts[L.closeWizard]~=nil and texts[L.saveExit]==nil,"without changes the stop offers Close")
  w.closed=nil;w.requestClose=function() w.closed=true end
  w:back()
  for _=1,200 do w:tick();pump();ticks=ticks+1;if w.closed then break end end
  check(w.closed,"Back on a clean stop closes the wizard")
  -- A save in progress finishes before the stop.
  w=world();w.transition=true
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  check(not w.memoryStop and w.memoryOwed,"a running operation is not cut off")
  w.transition=nil;w:tick()
  eq(w.memoryStop,"releasing","the owed stop follows the operation")
  w=world();w.escBusy=true
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  check(not w.memoryStop and w.memoryOwed,"an ESC transaction is not cut off")
  w.escBusy=nil;w:tick()
  eq(w.memoryStop,"releasing","the owed stop follows the ESC transaction")
  -- From the stop on, only the transport runs: a pending live write is not sent, and a card build
  -- asked for later (the model-preparation pass, say) loads no step file.
  w=world();w.live={motor_config=true}
  q.sent={}
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  for _=1,60 do w:tick();pump();ticks=ticks+1;if w.memoryStop==true then break end end
  local liveSent=false
  for _,m in ipairs(q.sent) do if m.command==api("motor_config").writeCommand then liveSent=true end end
  check(w.memoryStop==true and not liveSent,"no live write is sent after the stop")
  local stopCards=w.cards
  w.buildRequested=true
  for _=1,20 do w:tick();pump();ticks=ticks+1 end
  check(w.cards==stopCards and w.buildRequested==true,"a card build asked for after the stop loads no step")
  -- A running ELRS link sync owns FC writes and their EEPROM commit: the stop waits for it.
  w=world();local syncing=true;w.linkBusy=function() return syncing end
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  check(not w.memoryStop and w.memoryOwed,"an ELRS link sync is not cut off")
  syncing=false;w:tick()
  eq(w.memoryStop,"releasing","the owed stop follows the ELRS link sync")
  -- The stop screen says "released" only when every release was answered.
  for _=1,60 do w:tick();pump();ticks=ticks+1;if w.memoryStop==true then break end end
  local shown=stopScreen(w)
  check(shown[L.testsReleased]~=nil and shown[L.cleanupFailed]==nil,"a confirmed release says the tests were released")
  w.needsRelease=true
  shown=stopScreen(w)
  check(shown[L.testsReleased]==nil and shown[L.cleanupFailed]~=nil,"a release never sent is not called released")
  local function untilStopped(world)
    for _=1,60 do world:tick();pump();ticks=ticks+1;if world.memoryStop==true then break end end
  end
  local function saveFromStop(world)
    world.closed=nil;world.requestClose=function() world.closed=true end
    stopScreen(world)[L.saveExit].press()
    for _=1,800 do world:tick();pump();ticks=ticks+1;if world.closed or world.error~="memory" then break end end
  end
  -- A live servo write the stop cuts off before it reached the FC is written by Save & exit.
  w=world();w.step=13
  local servoWrite=api("servo_configurations").writeCommand
  w.data.servo_configurations.servos[0].mid=w.data.servo_configurations.servos[0].mid+5
  w:touch("servo_configurations",false,true)
  for _=1,20 do w:tick();ticks=ticks+1;if #q.messages>0 then break end end
  local queuedServo=false
  for _,m in ipairs(q.messages) do if m.command==servoWrite then queuedServo=true end end
  check(queuedServo,"the live servo write is queued, not yet sent")
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  untilStopped(w)
  q.sent={};saveFromStop(w)
  local servoWritten=false
  for _,m in ipairs(q.sent) do if m.command==servoWrite then servoWritten=true end end
  check(w.closed and servoWritten,"Save & exit writes the servo change the stop cut off")
  -- A stop before the override modules are loaded (a history-only visit, an FC below API 12.10, a
  -- stop on the loading card) sends no release it cannot send, and Close still closes.
  w=world();w.bus.apis.servo_override,w.bus.apis.mixer_override,w.bus.apis.motor_override=nil,nil,nil
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  untilStopped(w)
  check(w.memoryStop==true and not w.cleanupFailed and not w.needsRelease,"nothing to release is not a failed release")
  w.closed=nil;w.requestClose=function() w.closed=true end
  stopScreen(w)[L.closeWizard].press()
  for _=1,200 do w:tick();pump();ticks=ticks+1;if w.closed then break end end
  check(w.closed,"Close works after a stop with no override modules")
  -- Save & exit whose commit has something to say (a refused tail pin move): the stop screen shows it.
  -- feedback.lua attached as on the radio: its status line says nothing while the stop is shown.
  w=world();load(PATH.."feedback.lua").attach(w,load("lib/system_state.lua"),{});w:touch("motor_config")
  w.commit=function() w.stayNotice=L.tailPinRefused end
  getAvailableMemory=function() return 200*1024 end;w:checkMemory()
  untilStopped(w)
  saveFromStop(w)
  local after=stopScreen(w)
  check(not w.closed and after[L.tailPinRefused]~=nil,"the stop screen shows what the save had to say")
  check(after[L.closeWizard]~=nil,"after that save the stop screen offers Close")
  getAvailableMemory=savedFree
end
-- A row is put in the sent snapshot when its write is generated, before the flight controller
-- answers. A failure, a cancel or a late status can drop that write, so the next save or discard
-- must write the row again rather than take it for one the flight controller already holds.
do
  local function u16at(p,i) return (p[i] or 0) | ((p[i+1] or 0) << 8) end
  -- Writes of one row since `from`: their count, and the last value written.
  local function rowWrites(from, command, index, field)
    local n, value, eeprom = 0, nil, false
    for i=from,#q.sent do
      local m=q.sent[i]
      if m.command==command and m.payload[1]==index then n=n+1; value=field and u16at(m.payload,field) end
      if m.command==250 then eeprom=true end
    end
    return n, value, eeprom
  end
  -- Run the bus until a write of that row is queued, and leave it unsent.
  local function queueRow(w, command, index)
    for _=1,300 do
      w:tick();ticks=ticks+1
      for _,m in ipairs(q.messages) do if m.command==command and m.payload[1]==index then return true end end
      pump()
    end
    return false
  end
  local function settle(w)
    for _=1,300 do w:tick();pump();ticks=ticks+1;if not w.transition and w.bus:idle() then break end end
  end
  -- The status reading is let go stale while the write waits, so the controller fails on its own.
  local function staleFail(w)
    ticks=ticks+400; w:tick()
    local dropped=true
    for _,m in ipairs(q.messages) do if m.isWrite and m.client=="helicopter-setup" then dropped=false end end
    return w.error~=nil and string.find(w.error,"status",1,true)~=nil and dropped
  end
  local function retry(w)
    if w.error then w:retry() end
    settle(w)
    check(not w.error and w.ready,"CUT the visit goes on after Retry")
  end
  local function saveNow(w)
    local from=#q.sent+1
    w.savedAgain=nil
    w:save(function() w.savedAgain=true end)
    for _=1,1500 do w:tick();pump();ticks=ticks+1;if w.savedAgain or w.error then break end end
    check(w.savedAgain,"CUT the later save completes")
    return from
  end
  local function servo0(w) return w.data.servo_configurations.servos[0] end
  -- (1) The row's write is refused: the save stops; the save after Retry writes the row.
  local w=world();local mid=servo0(w).mid+10;servo0(w).mid=mid
  w:touch("servo_configurations");failCommand=212
  w:save(function() w.advanced=true end)
  for _=1,500 do w:tick();pump();ticks=ticks+1;if w.error then break end end
  check(w.error and not w.advanced,"CUT a refused servo row stops the save")
  failCommand=nil;retry(w)
  local n,value,eeprom=rowWrites(saveNow(w),212,0,2)
  check(eeprom,"CUT EEPROM written after a refused row")
  eq(n,1,"CUT the save after a refused row writes that row again");eq(value,mid,"CUT the refused row's value is written")
  -- (2) The row's write waits in the queue and a late status stops the visit before it is sent.
  w=world();mid=servo0(w).mid+10;servo0(w).mid=mid;w:touch("servo_configurations")
  -- The row written again is named at DEBUG; the first write of it is not.
  local again=0
  w.logDebug=true
  w.log=function(_,_,fmt,...) if string.find(string.format(fmt,...),"servo_configurations row 0 written again",1,true) then again=again+1 end end
  w:save(function() w.advanced=true end)
  check(queueRow(w,212,0),"CUT the servo row write is queued")
  eq(again,0,"CUT the first write of a row is not logged as written again")
  check(staleFail(w),"CUT a late status fails the visit and drops the queued write")
  retry(w)
  n,value=rowWrites(saveNow(w),212,0,2)
  eq(n,1,"CUT the save after a dropped row writes that row");eq(value,mid,"CUT the dropped row's value is written")
  eq(again,1,"CUT the row written again is logged at DEBUG")
  -- (3) The same through a bare transport cancel.
  w=world();mid=servo0(w).mid+10;servo0(w).mid=mid;w:touch("servo_configurations")
  w:save(function() w.advanced=true end)
  check(queueRow(w,212,0),"CUT the servo row write is queued before the bare cancel")
  w.bus:cancel();w:release();w.error="cancelled"
  retry(w)
  n,value=rowWrites(saveNow(w),212,0,2)
  eq(n,1,"CUT the save after a bare cancel writes the dropped row");eq(value,mid,"CUT the bare cancel's row value is written")
  -- (4) A live edit back to the saved value is cut: the flight controller still runs the edit
  -- before it, so both Save and Discard have to write the saved value.
  for _,finish in ipairs({"save","discard"}) do
    w=world();local saved=servo0(w).mid
    servo0(w).mid=saved+25;w:touch("servo_configurations",false,true);settle(w)
    local live=false
    for _,m in ipairs(q.sent) do if m.command==212 and m.payload[1]==0 and u16at(m.payload,2)==saved+25 then live=true end end
    check(live,"CUT the live edit reached the flight controller ("..finish..")")
    servo0(w).mid=saved;w:touch("servo_configurations",false,true)
    check(queueRow(w,212,0),"CUT the live edit back is queued ("..finish..")")
    check(staleFail(w),"CUT a late status drops the live edit back ("..finish..")")
    retry(w)
    local from=#q.sent+1
    if finish=="save" then saveNow(w)
    else
      w.discarded=nil;w:discard(function() w.discarded=true end)
      for _=1,800 do w:tick();pump();ticks=ticks+1;if w.discarded or w.error then break end end
      check(w.discarded,"CUT the discard completes")
    end
    n,value=rowWrites(from,212,0,2)
    eq(n,1,"CUT "..finish.." after a dropped live edit writes the row");eq(value,saved,"CUT "..finish.." writes the saved value back")
  end
  -- (5) The other blocks written row by row: a mixer input, an adjustment range, a mode range's extras.
  w=world();local input=w.data.mixer_input.inputs[2];input.rate=input.rate+7;w:touch("mixer_input")
  w:save(function() w.advanced=true end)
  check(queueRow(w,171,2),"CUT the mixer input write is queued")
  check(staleFail(w),"CUT a late status drops the mixer input write")
  retry(w);n=rowWrites(saveNow(w),171,2)
  eq(n,1,"CUT the save after a dropped mixer input writes it")
  w=world();local range=w.data.adjustment_ranges.adjustment_ranges[3];range.adjStep=(range.adjStep or 0)+1;w:touch("adjustment_ranges")
  w:save(function() w.advanced=true end)
  check(queueRow(w,53,2),"CUT the adjustment range write is queued")
  check(staleFail(w),"CUT a late status drops the adjustment range write")
  retry(w);n=rowWrites(saveNow(w),53,2)
  eq(n,1,"CUT the save after a dropped adjustment range writes it")
  w=world()
  local modes=w.data.mode_ranges.mode_ranges
  check(#modes>=1,"CUT the world has a mode range")
  local extras=w.data.mode_ranges_extra.mode_ranges_extra
  extras[1]=extras[1] or {};extras[1].modeLogic=((extras[1].modeLogic or 0)==0) and 1 or 0
  w:touch("mode_ranges")
  w:save(function() w.advanced=true end)
  check(queueRow(w,35,0),"CUT the mode range write is queued")
  check(staleFail(w),"CUT a late status drops the mode range write")
  retry(w);n=rowWrites(saveNow(w),35,0)
  eq(n,1,"CUT the save after a dropped mode range writes its extras")
  -- (6) A lost link reloads before anything else: what the screen then holds is what the flight
  -- controller holds, so nothing is left for a save to skip.
  w=world();local before=servo0(w).mid;servo0(w).mid=before+10;w:touch("servo_configurations")
  w:save(function() w.advanced=true end)
  check(queueRow(w,212,0),"CUT the servo row write is queued before the link is lost")
  rfsuite.session.fblConnected=false;w:tick();ticks=ticks+1
  check(w.suspended,"CUT the lost link suspends the visit")
  rfsuite.session.fblConnected=true;w:tick();ticks=ticks+1
  eq(w.error,"link","CUT the returning link asks for a reload")
  w:retry()
  for _=1,1500 do w:tick();pump();ticks=ticks+1;if (w.ready and not w.transition) or (w.error and w.error~="link") then break end end
  check(w.ready and not w.error,"CUT the reload after a lost link completes")
  eq(servo0(w).mid,w.sent.servo_configurations.servos[0].mid,"CUT after a reload the screen and the snapshot agree")
  -- (7) The flight controller applied the write, but its answer was lost or reached a visit that
  -- had already stopped: what FC RAM holds is unknown, so Discard and a save of the saved value
  -- both write the row.
  local function discardNow(w)
    local from=#q.sent+1
    w.discarded=nil;w:discard(function() w.discarded=true end)
    for _=1,800 do w:tick();pump();ticks=ticks+1;if w.discarded or w.error then break end end
    check(w.discarded,"CUT the discard completes")
    return from
  end
  for _,finish in ipairs({"discard","save"}) do
    w=world();local saved=servo0(w).mid;servo0(w).mid=saved+30;w:touch("servo_configurations")
    w:save(function() w.advanced=true end)
    check(queueRow(w,212,0),"CUT the applied row write is queued ("..finish..")")
    pump()
    check(staleFail(w),"CUT a late status stops the visit before the answer is handled ("..finish..")")
    retry(w)
    local from
    if finish=="discard" then from=discardNow(w) else servo0(w).mid=saved;from=saveNow(w) end
    n,value=rowWrites(from,212,0,2)
    eq(n,1,"CUT "..finish.." after an unhandled answer writes the row");eq(value,saved,"CUT "..finish.." after an unhandled answer writes the saved value")
  end
  w=world();local saved=servo0(w).mid;servo0(w).mid=saved+30;w:touch("servo_configurations");failCommand=212
  w:save(function() w.advanced=true end)
  for _=1,500 do w:tick();pump();ticks=ticks+1;if w.error then break end end
  failCommand=nil;retry(w)
  n,value=rowWrites(discardNow(w),212,0,2)
  eq(n,1,"CUT discard after an unanswered row writes the row");eq(value,saved,"CUT discard after an unanswered row writes the saved value")
  -- (8) Two writes of one row are out, as when an adjustment is set back and changed again before
  -- the first is answered: the first answer must not make the second, cut off, look written.
  local function copy(t) local c={};for k,v in pairs(t) do c[k]=type(v)=='table' and copy(v) or v end;return c end
  w=world()
  local slot=w.data.adjustment_ranges.adjustment_ranges
  local original=slot[3]
  slot[3]=copy(original);w.bus:add(w:rangeJob("adjustment_ranges",3))
  local changed=copy(original);changed.adjStep=(changed.adjStep or 0)+1;slot[3]=changed
  w.bus:add(w:rangeJob("adjustment_ranges",3));w:touch("adjustment_ranges")
  check(queueRow(w,53,2),"CUT the first of two row writes is queued")
  pump()
  check(queueRow(w,53,2),"CUT the second of two row writes is queued")
  check(staleFail(w),"CUT a late status drops the second row write")
  retry(w)
  local from=discardNow(w)
  local wrote=nil
  for i=from,#q.sent do local m=q.sent[i];if m.command==53 and m.payload[1]==2 then wrote=m.payload end end
  local expect=w.math.adjustPayload(2,original)
  check(wrote~=nil and table.concat(wrote,",")==table.concat(expect,","),"CUT discard writes the saved row back after two writes of it")
end
-- Whole-table work is generated one record per pass, with EEPROM last.
w=world()
q.sent = {}
-- Every row differs, so every row is sent; unchanged rows are skipped (contracts).
for _,r in ipairs(w.data.adjustment_ranges.adjustment_ranges) do r.adjStep=(r.adjStep or 0)+1 end
for _,r in ipairs(w.data.mode_ranges.mode_ranges) do r.auxChannelIndex=(r.auxChannelIndex or 0)+1 end
for _,name in ipairs({"mode_ranges","adjustment_ranges","servo_configurations","mixer_input","serial_config"}) do w:touch(name) end
measure("save callback",function() w:save(function() w.completedSave=true end) end)
for _=1,1800 do
  measure("bulk save",function() w:tick() end);pump();ticks=ticks+1
  if w.completedSave or w.error then break end
end
check(w.completedSave and not w.error,"full-table save completes")
local lastWrite
for _,m in ipairs(q.sent) do if m.isWrite then lastWrite=m.command end end
eq(lastWrite,250,"EEPROM follows every indexed write")
local count=0;for _,m in ipairs(q.sent) do if m.command==53 then count=count+1 end end
eq(count,42,"all adjustment slots written exactly once")
-- Per-profile read/write order and restoration.
w=world();q.sent={}
w:profileLoop("rates",3,function(d,i) H.style(d,i+1) end)
for _=1,500 do w:tick();pump();ticks=ticks+1;if w.bus:idle() then break end end
local selected={};local tunes=0
for _,m in ipairs(q.sent) do
  if m.command==210 then selected[#selected+1]=m.payload[1] end
  if m.command==204 then tunes=tunes+1 end
end
eq(table.concat(selected,","),"128,129,130,130","original rate profile restored")
eq(tunes,3,"three rate profiles written")
-- Maximum packed servo table, including bus channels, is still bounded.
local full={26};local fixture=api("servo_configurations").simulatorResponse
for _=1,26 do for i=2,17 do full[#full+1]=fixture[i] end end
local packed
measure("servo decode",function() packed=api("servo_configurations").parse(full) end)
eq(packed.servo_count,26,"maximum servo table parsed")
w.data.servo_configurations=packed;w.data.status.servo_count=22
w.data.serial_config.port_1_function_mask=524288
eq(#w:servos(),4,"bus channels excluded from wizard PWM servos")
w.data.mixer_config.swash_type=5
eq(#w:servos(),3,"90L has two cyclic servos and a tail")
w.data.mixer_config.tail_rotor_mode=1
eq(#w:servos(),2,"motor tail excludes servo 4")
local motorCards=load(PATH.."steps/tail.lua")(w)
eq(#motorCards,2,"motor tail variant stays within Tail step")
-- Actual page bootstrap and scene slices, including every reactive callback.
local historyFiles=assert(loadfile("bin/wizard/history_fixture.lua"))()()
historyFiles:install()
local originalSources={getValue=getValue,getFieldInfo=getFieldInfo,getSourceValue=getSourceValue,model=model}
function getValue() return 8 end
function getFieldInfo(name) if name=="STAT" or name=="SCFG" or name=="RxBt" then return {id=1} end end
function getSourceValue(name) return 8,name=="telem99" or name=="STAT" or name=="SCFG" end
model={getSensor=function(index) if index<99 then return {name="STAT"} end end}

-- The dashboard and the tool own the sensor library through the shared loader; the page must
-- take that instance and leave its caches as they were when the visit ends.
local hostSensors=load("lib/sensors.lua")
local hostRequests,hostResets,hostReads=0,0,0
local hostReset,hostRead=hostSensors.reset,hostSensors.getLiveValue
hostSensors.reset=function(...) hostResets=hostResets+1;return hostReset(...) end
hostSensors.getLiveValue=function(...) hostReads=hostReads+1;return hostRead(...) end
hostSensors.active_paths=hostSensors.active_paths or {}
local hostPaths=hostSensors.active_paths
hostPaths.HOST="host-owned"
_G.rfsuite.require=function(path)
  if path=="lib/sensors.lua" then hostRequests=hostRequests+1;return hostSensors end
end
local page=load(PATH.."page.lua")
local ctx={children={},x=0,y=0,w=480,h=272,requestRebuild=function() end,requestClose=function() end}
page.build(ctx)
for _=1,500 do
  measure("page wakeup",function() page.wakeup(ctx) end);pump();ticks=ticks+1
  ctx.children={};measure("page build",function() page.build(ctx) end)
  measure("page sweep",function() resolve(ctx.children) end)
end
page.onClose()
_G.rfsuite.require=nil
eq(hostRequests,1,"page takes the host's shared sensor library")
check(hostReads>0,"page reads telemetry through the host's sensor library")
eq(hostResets,0,"page never resets the host's sensor library")
check(hostSensors.active_paths==hostPaths and hostPaths.HOST=="host-owned","closing the page keeps the host's sensor caches")
hostSensors.reset,hostSensors.getLiveValue=hostReset,hostRead
check(_G.rfsuite.session.helicopterSetupRecovery=="test-board","external teardown retains a recovery requirement")
_G.rfsuite.session.helicopterSetupRecovery=nil
-- Walk the actual page through its rendered callbacks. Construction and every
-- reactive getter share this measured frame, as they do in the dashboard host.
local frameClosed,frameVisited=false,{}
-- The suite's servo fixture has the tail 120 us off centre; a pilot centres it in step 13.
local centred={};for i,v in ipairs(api("servo_configurations").simulatorResponse) do centred[i]=v end
centred[50],centred[51]=1500 & 255,1500 >> 8
fixtures[120]=centred
local pausedModelChoice=false
local frameCtx={children={},x=0,y=0,w=480,h=272,menu={getCurrentMenuId=function() return "helicopter_setup_page" end},requestRebuild=function() end,
  requestClose=function() frameClosed=true end}
page.build(frameCtx)
for _=1,5000 do
  measure("hosted frame",function()
    page.wakeup(frameCtx)
    frameCtx.children={};page.build(frameCtx);resolve(frameCtx.children)
  end)
  pump();ticks=ticks+5
  if frameClosed then break end
  for _,item in ipairs(frameCtx.children) do
    local active=type(item.active)~="function" or item.active()
    if (item.type=="label" or item.type=="button") and type(item.text)=="string" then
      local number=string.match(item.text,"^(%d+)/19") or rawStepIndex[item.text]
      if number then frameVisited[tonumber(number)]=true end
    end
    -- A switch that answers a question is answered, as the No/Yes buttons were; a setting that
    -- became a switch (it was an Off/On list before) is left as the run found it.
    if active and item.type=="toggle" and item.get and not item.get() and not settingSwitch(frameCtx.children,item) then
      if not pausedModelChoice then ticks=ticks+400;pausedModelChoice=true end
      measure("page input",function() item.set(true) end)
    end
    if active then measure("page input",function() chooseServo(item) end) end
    if active and item.type=="choice" and item.set and
      (item.title==L.modelChecked or item.title=="@i18n(app.modules.helicopter_setup.modelChecked)@") and
      not pausedModelChoice then
      ticks=ticks+400;pausedModelChoice=true
    end
    local answer=item.type=="button" and type(item.text)=="function" and item.text()
    if active and (answer==L.no or answer=="@i18n(app.modules.helicopter_setup.no)@") then
      if not pausedModelChoice then ticks=ticks+400;pausedModelChoice=true end
      measure("page input",item.press)
    end
    if active and item.type=="button" and item.press then
      local caption=type(item.text)=="function" and item.text() or item.text
      local key=type(caption)=="string" and string.match(caption,"^@i18n%(app%.modules%.helicopter_setup%.([%w_]+)%)@$")
      local shown=type(item.visible)~="function" or item.visible()
      if shown and (key=="servoTestUp" or key=="answerUp" or caption==L.servoTestUp or caption==L.answerUp) then
        measure("page input",item.press)
      end
      if key=="continue" or (key=="nextStep" or key=="saveContinue") or key=="finish" or key=="completeSetup" or
        caption==L.continue or caption==L.nextStep or caption==L.saveContinue or caption==L.finish or caption==L.completeSetup then
        measure("page input",item.press)
      end
    end
  end
  -- Input/continuations can invalidate the model before EdgeTX releases the old
  -- native tree. Sweep it before allowing the next page build to replace it.
  measure("retained page sweep",function() resolve(frameCtx.children) end)
end
fixtures[120]=nil
check(pausedModelChoice,"actual page includes a four-second input pause")
check(frameClosed,"actual rendered page completes the whole wizard")
local frameCount=0;for _ in pairs(frameVisited) do frameCount=frameCount+1 end
eq(frameCount,19,"actual page callbacks visit all nineteen steps")
page.onClose()
local storedHistory=load(PATH.."history_store.lua").new("test-board")
storedHistory:load()
eq(storedHistory.mask,(1<<19)-1,"actual complete run persists every validated step")
-- The host builds only when asked (ui/home.lua coalesces requests to one build per pass). Walked
-- that way, a card move shows the loading scene in one build, not two: the request the controller
-- makes once the new cards are set is dropped while the loading scene is shown, and the publish
-- request always passes. BENCH counts the same on the simulator.
do
  local scheduled=load(PATH.."page.lua")
  local pending=true
  local sctx={children={},x=0,y=0,w=480,h=272,menu={getCurrentMenuId=function() return "helicopter_setup_page" end},
    requestRebuild=function() pending=true end,requestClose=function() end}
  local loadingRun,maxLoadingRun,scenes,builds,presses,paused=0,0,0,0,0,false
  local hint="@i18n(app.modules.helicopter_setup.loadingHint)@"
  for _=1,3000 do
    scheduled.wakeup(sctx)
    if pending then
      pending=false;sctx.children={};scheduled.build(sctx);builds=builds+1
      local loading=false
      for _,item in ipairs(sctx.children) do if item.text==hint then loading=true end end
      if loading then loadingRun=loadingRun+1;if loadingRun>maxLoadingRun then maxLoadingRun=loadingRun end
      elseif loadingRun>0 or scenes==0 then loadingRun=0;scenes=scenes+1 end
    end
    resolve(sctx.children)
    pump();ticks=ticks+5
    if scenes>1 and presses>=12 then break end
    for _,item in ipairs(sctx.children) do
      local active=type(item.active)~="function" or item.active()
      if active and item.type=="toggle" and item.get and not item.get() and not settingSwitch(sctx.children,item) then
        if not paused then ticks=ticks+400;paused=true end
        item.set(true)
      end
      local caption=item.type=="button" and (type(item.text)=="function" and item.text() or item.text)
      local key=type(caption)=="string" and string.match(caption,"^@i18n%(app%.modules%.helicopter_setup%.([%w_]+)%)@$")
      if active and item.press and (key=="no" or caption==L.no) then
        if not paused then ticks=ticks+400;paused=true end
        item.press()
      end
      if active and item.press and (key=="continue" or (key=="nextStep" or key=="saveContinue") or key=="completeSetup" or
        caption==L.continue or caption==L.nextStep or caption==L.saveContinue or caption==L.completeSetup) then
        presses=presses+1;item.press();break
      end
    end
  end
  scheduled.onClose()
  _G.rfsuite.session.helicopterSetupRecovery=nil
  check(presses>=12,"scheduled walk moves through twelve cards ("..presses..")")
  check(scenes>=12,"scheduled walk publishes a scene after each move ("..scenes..")")
  eq(maxLoadingRun,1,"a card move shows the loading scene in one build")
end
-- The same host-like walk with the radio's free memory dropping below the stop level: the page
-- reads it after the next published scene, and the walk ends on the stop screen.
do
  local savedFree=getAvailableMemory
  local guarded=load(PATH.."page.lua")
  local pending=true
  local gctx={children={},x=0,y=0,w=480,h=272,menu={getCurrentMenuId=function() return "helicopter_setup_page" end},
    requestRebuild=function() pending=true end,requestClose=function() end}
  local presses,lowered,stopSeen,after,gpaused=0,nil,false,0,false
  getAvailableMemory=function() return 900*1024 end
  for _=1,3000 do
    guarded.wakeup(gctx)
    if pending then
      pending=false;gctx.children={};guarded.build(gctx)
      for _,item in ipairs(gctx.children) do
        if item.text=="@i18n(app.modules.helicopter_setup.memoryStop)@" then stopSeen=true end
      end
    end
    resolve(gctx.children)
    pump();ticks=ticks+5
    if stopSeen then after=after+1;if after>100 then break end end
    if presses>=4 and not lowered then lowered=presses;getAvailableMemory=function() return 200*1024 end end
    for _,item in ipairs(gctx.children) do
      local active=type(item.active)~="function" or item.active()
      if active and item.type=="toggle" and item.get and not item.get() and not settingSwitch(gctx.children,item) then
        if not gpaused then ticks=ticks+400;gpaused=true end
        item.set(true)
      end
      local caption=item.type=="button" and (type(item.text)=="function" and item.text() or item.text)
      local key=type(caption)=="string" and string.match(caption,"^@i18n%(app%.modules%.helicopter_setup%.([%w_]+)%)@$")
      if active and item.press and key=="no" then
        if not gpaused then ticks=ticks+400;gpaused=true end
        item.press()
      end
      if active and item.press and (key=="continue" or (key=="nextStep" or key=="saveContinue") or key=="completeSetup") then
        presses=presses+1;item.press();break
      end
    end
  end
  guarded.onClose()
  _G.rfsuite.session.helicopterSetupRecovery=nil
  getAvailableMemory=savedFree
  check(lowered~=nil and stopSeen,"the page shows the stop screen once free memory falls below the stop level")
  check(lowered and presses<=lowered+1,"no card is reached after the stop ("..presses.."/"..tostring(lowered)..")")
end
historyFiles:restore()
getValue,getFieldInfo,getSourceValue,model=originalSources.getValue,originalSources.getFieldInfo,originalSources.getSourceValue,originalSources.model

-- Follow all 19 steps with explicit positive physical answers. No simulator or
-- radio events are synthesized; these are calls into the actual page controller.
w=world();q.sent={};w.requestClose=function() w.closed=true end
w.checks=setmetatable({},{__index=function() return true end})
w.data.mode_ranges.mode_ranges[1]={id=0,auxChannelIndex=0,range={start=1800,["end"]=2100}}
local visited={}
for _=1,3000 do
  w:tick();pump();ticks=ticks+5
  if w.ready and w.cards and not w.transition and not w.error then
    if w.step==13 then for _,s in pairs(w.data.servo_configurations.servos) do s.mid=s.mid>1040 and 1520 or 760 end end
    visited[w.step]=true;w:next()
  end
  if w.closed or w.error then break end
end
check(w.closed and not w.error,"complete 19-step walk exits")
local visitedCount=0;for _ in pairs(visited) do visitedCount=visitedCount+1 end
eq(visitedCount,19,"all nineteen steps visited in order")
eq(q.sent[#q.sent].command,99,"exit finishes with arming command")
eq(q.sent[#q.sent].payload[1],0,"arming availability restored only on exit")
-- ACK alone is insufficient: disappearance of the status flag blocks edits.
w=world();w.holds={};w:hold("mixer",1,0)
local unlocked=api("status").parse(status());unlocked.arming_disable_flags=0
w:acceptStatus(unlocked)
check(w.error and not w.locked and next(w.holds)==nil,"arming-lock readback failure stops bench work")
w=world();w.checks.gyro1=true;w.step=17;w:navigate(18,1)
check(w.checks.gyro1==nil,"returning to a physical check requires a fresh answer")
local originalId=_G.rfsuite.session.mcu_id
_G.rfsuite.session.mcu_id="different-board"
check(not w:allowed(),"a different board cannot inherit a visit")
_G.rfsuite.session.mcu_id=originalId
w.requestClose=function() w.closed=true end
_G.rfsuite.session.fblConnected=false
local queuedBefore=#q.messages
w:back()
check(not w.closed and w.active and w.disconnectExit,"link loss explains physical cleanup before EXIT")
eq(#q.messages,queuedBefore,"disconnected exit sends no unguarded MSP")
w:leaveDisconnected()
check(w.closed and not w.active,"confirmed physical power-off permits EXIT after link loss")
_G.rfsuite.session.fblConnected=true
local mutation
for i=1,#arg do if arg[i]=="--mutation" then mutation=arg[i+1] end end
local function contractWorld()
  local v=world()
  -- Negative controls inject the former defect only into contract fixtures.
  if mutation=="rx-ids" then
    local original=v.receiverProtocols
    v.receiverProtocols=function(self)
      local entries=original(self)
      for _,e in ipairs(entries) do if e[2]=="FBUS" then e[1]=16 end end
      return entries
    end
  elseif mutation=="mode-flag" then v.modeActive=function() return true end
  elseif mutation=="governor-headspeed" then
    local loop=v.profileLoop
    v.profileLoop=function(self,kind,count,apply,indexes,loaded)
      local edit=apply
      if apply and kind=="pid" then edit=function(d,index) apply(d,index);d.governor_headspeed=0 end end
      return loop(self,kind,count,edit,indexes,loaded)
    end
  elseif mutation=="rpm-custom-off" then
    local read=v.read
    v.read=function(self,name,after,optional,payload)
      if name=="rpm_filter_v2" then
        local accept=after
        after=function(d,err)
          for i=1,16 do d["notch_source_"..i]=0 end
          accept(d,err)
        end
      end
      return read(self,name,after,optional,payload)
    end
  elseif mutation=="battery-slots" then
    local send=v.sendDirty
    v.sendDirty=function(self,name,from)
      if name~="battery_config" then return send(self,name,from) end
      -- Negative control: the old array-only builder lost the parsed capacity slots.
      local d={}
      for key,value in pairs((from or self.data)[name]) do if key~="batteryCapacity_5" then d[key]=value end end
      self:write(name,d)
    end
  elseif mutation=="esc-family" then
    local family=load("lib/esc_params.lua").families[9]
    local escFamily=v.escFamily
    v.escFamily=function(self)
      return self.data.esc_sensor_config.protocol==0 and family or escFamily(self)
    end
  elseif mutation=="esc-incomplete" then
    local add=v.bus.add
    v.bus.add=function(self,job)
      if job.api=="esc_parameters_yge" and not job.write and job.after then
        local after=job.after
        job.after=function(block,err)
          if block and not err then
            block._complete=true
            for key in pairs(block._present) do block._present[key]=true end
          end
          after(block,err)
        end
      end
      return add(self,job)
    end
  elseif mutation and mutation~="bulk-read" and mutation~="history-early" and mutation~="stale-status" and mutation~="retry-stale"
    and mutation~="pitch-discard" and mutation~="back-commit" and mutation~="stale-blades"
    and mutation~="shared-timeout-probe" and mutation~="cleanup-unlock" and mutation~="drop-stale-edit"
    and mutation~="block-unchecked" and mutation~="first-range-only" then error("Unknown negative control: "..mutation) end
  return v
end
local contractCases=assert(loadfile("bin/wizard/contracts.lua"))()({
  world=contractWorld,load=load,H=H,L=L,q=q,check=check,eq=eq,pump=pump,measure=measure,api=api,stepNames=steps,
  settingSwitch=settingSwitch,chooseServo=chooseServo,
  fixtures=fixtures,advance=function(value) ticks=ticks+value end,
  beginWorld=beginWorld,mutation=mutation,
  setServoCount=function(count) statusServoCount=count end,
  setRebootRequired=function(value) rebootRequired=value;fixtures[101]=status() end,
  setLegacyMixer=function(value) legacyMixer=value end,
  setFailCommand=function(value) failCommand=value end,
  ignoreReboot=function(value) ignoreReboot=value end,
  lock=function(value) lockDisabled=value;fixtures[101]=status() end,
  setRecordFault=function(value) recordFault=value end,
  view=view,diagrams=diagrams,resolve=resolve
})
-- Logging: the wizard's own lines through lib/log.lua (shown under Session Logs) at INFO, and none
-- at all at OFF.
do
  local saved = _G.rfsuite.Log
  _G.rfsuite.preferences = { general = { debug_level = "info" } }
  local Log = load("lib/log.lua")
  Log.attachSink()
  -- emitf is where a line's message is formatted; emit is counted as well, so a quiet level
  -- that still built a wizard message shows here. Other modules' lines are not counted.
  local TAG = "rfsuite.helicopter_setup"
  local emitf, emit, built = Log.emitf, Log.emit, 0
  Log.emitf = function(tag, ...) if tag == TAG then built = built + 1 end; return emitf(tag, ...) end
  Log.emit = function(tag, ...) if tag == TAG then built = built + 1 end; return emit(tag, ...) end
  local function lines(from, to, level, msg)
    local n = 0
    for i = from, to or #_G.rfsuite.log_sink do
      local e = _G.rfsuite.log_sink[i]
      if e.tag == TAG and (level == nil or e.level == level) and (msg == nil or e.msg == msg) then n = n + 1 end
    end
    return n
  end
  local function drive(lw, n) for _ = 1, n do lw:tick(); pump(); ticks = ticks + 1 end end
  local function settle(lw)
    for _ = 1, 4000 do lw:tick(); pump(); ticks = ticks + 1; if not lw.transition or lw.error then break end end
    drive(lw, 2)
  end
  local function walk()
    local lw = beginWorld()
    settle(lw)
    local marks = { ready = #_G.rfsuite.log_sink + 1 }
    lw:startStep(1, true); drive(lw, 3)
    marks.step = #_G.rfsuite.log_sink + 1
    lw:next(); drive(lw, 2)
    marks.refused = #_G.rfsuite.log_sink + 1
    lw.checks.unplugged, lw.checks.blades = true, true
    lw:field("governor_config", "gov_spoolup_time", (lw.data.governor_config.gov_spoolup_time or 0) + 1)
    lw:save(); settle(lw)
    marks.saved = #_G.rfsuite.log_sink + 1
    -- A flight controller hint replaces "Saved" on the status line without changing the message.
    load(PATH .. "feedback.lua").attach(lw, load("lib/system_state.lua"),
      { getLiveValue = function(source) return source == "system_config" and (1 << 12) or 0 end })
    for _ = 1, 60 do lw:tick(); lw:pollSystemState(); pump(); ticks = ticks + 1 end
    marks.hint = #_G.rfsuite.log_sink + 1
    lw:field("governor_config", "gov_spoolup_time", (lw.data.governor_config.gov_spoolup_time or 0) + 1)
    failCommand = 250; lw:save(); settle(lw); failCommand = nil
    return lw, marks
  end
  local start = #_G.rfsuite.log_sink + 1
  local lw, marks = walk()
  eq(lines(start, marks.ready - 1, "info", "load start"), 1, "LOG load start at info")
  eq(lines(start, marks.ready - 1, "info", "load ready"), 1, "LOG load ready at info")
  eq(lines(marks.ready, marks.step - 1, "info", "step sensors card 1"), 1, "LOG step change at info")
  eq(lines(marks.step, marks.refused - 1, "info", "message confirmCheck"), 1, "LOG refusal names the label key")
  eq(lines(marks.refused, marks.saved - 1, "info", "save governor_config"), 1, "LOG save names the written block")
  eq(lines(marks.refused, marks.saved - 1, "info", "save ok"), 1, "LOG save result at info")
  eq(lines(marks.saved, marks.hint - 1, "info", "message fcUnsaved"), 1, "LOG a telemetry hint on the status line is logged")
  check(lw.error ~= nil, "LOG failed save control: the EEPROM write failed")
  eq(lines(marks.saved, nil, "info", "error eeprom_write: error"), 1, "LOG failed save names the API")
  eq(lines(marks.saved, nil, "info", "save ok"), 0, "LOG failed save reports no success")
  local keyed, translated = 0, 0
  for i = start, #_G.rfsuite.log_sink do
    local e = _G.rfsuite.log_sink[i]
    local key = e.tag == TAG and string.match(e.msg, "^message (.*)$")
    if key and L[key] ~= nil then keyed = keyed + 1 elseif key and key ~= "?" then translated = translated + 1 end
  end
  check(keyed >= 3, "LOG status lines were written: " .. keyed)
  eq(translated, 0, "LOG status lines carry label keys, never label text")
  check(built > 0, "LOG counting control: the walk at info built its lines")
  -- A status line built from a template is named by the template's key, and a refused tail pin
  -- move records the firmware's result beside it.
  local tw = beginWorld()
  settle(tw)
  tw.step = 6
  tw.data.mixer_config.tail_rotor_mode = 1; tw.startTail = 1
  tw.data.tail_motor_output = { output = 0, result = 0 }
  tw.commit, tw.validate, tw.onLive = nil, nil, nil
  tw.cards = load(PATH .. "steps/swash.lua")(tw)
  check(tw.dirty.tail_motor_output == true, "LOG tail pin control: the move is pending")
  local pinReply = fixtures[0x5F14]; fixtures[0x5F14] = { 0, 3 }
  local pinMark = #_G.rfsuite.log_sink + 1
  tw:save(); settle(tw)
  fixtures[0x5F14] = pinReply
  check(tw.tailPinRefused == 1, "LOG tail pin control: the firmware refused the move")
  eq(lines(pinMark, nil, "warn", "tail pin refused, result 3"), 1, "LOG a refused tail pin names the firmware result")
  eq(lines(pinMark, nil, "info", "message tailPinRefused"), 1, "LOG a formatted status line names its template key")
  eq(lines(pinMark, nil, "info", "message ?"), 0, "LOG no status line is logged without its key")
  -- At OFF the same walk reaches neither emit nor emitf: no message is formatted.
  _G.rfsuite.preferences.general.debug_level = "off"
  built = 0
  start = #_G.rfsuite.log_sink + 1
  lw = walk()
  check(lw.error ~= nil, "LOG quiet walk control: the EEPROM write failed")
  eq(built, 0, "LOG nothing is built at off")
  eq(lines(start), 0, "LOG nothing is written at off")
  Log.detachSink()
  Log.emitf, Log.emit = emitf, emit
  _G.rfsuite.Log, _G.rfsuite.preferences = saved, nil
end
-- A link that does not answer when the page opens, and one lost reply later on.
do
  local session = _G.rfsuite.session
  local function run(lw, n)
    for _ = 1, n or 1000 do lw:tick(); pump(); ticks = ticks + 1; if lw.ready or lw.error then break end end
  end
  local function writes()
    local n = 0
    for _, m in ipairs(q.sent) do if m.isWrite then n = n + 1 end end
    return n
  end
  -- The board's identity never arrived: nothing is sent, and the page says so.
  local identity = session.mcu_id
  session.mcu_id = nil
  local dead = beginWorld()
  run(dead, 20)
  check(dead.suspended == true, "DEAD an unusable link at entry suspends the visit")
  check(not dead.recoveryRequired, "DEAD no identity is no record of an interrupted visit")
  eq(writes(), 0, "DEAD nothing is written")
  check(not dead.ready and not dead.error, "DEAD no error screen while nothing was tried")
  -- The identity arrives: the page reads on by itself, with no Retry to press.
  session.mcu_id = identity
  run(dead)
  check(dead.ready and not dead.error, "DEAD the visit loads once the link answers")
  -- Back on a dead link with nothing written leaves at once.
  session.mcu_id = nil
  local gone = beginWorld()
  run(gone, 20)
  local closed = 0
  gone.requestClose = function() closed = closed + 1 end
  gone:back()
  eq(closed, 1, "DEAD Back leaves when nothing was written")
  check(gone.disconnectExit == nil and gone.cleanPhysicalExit == true, "DEAD no power-off demand when nothing was written")
  session.mcu_id = identity
  -- After a write the power-off demand stands (control of the two checks above).
  local written = world()
  check(written.bus.wrote == true, "DEAD a loaded visit has written")
  session.mcu_id = nil
  written:tick()
  closed = 0
  written.requestClose = function() closed = closed + 1 end
  written:back()
  eq(closed, 0, "DEAD after a write Back does not leave")
  check(written.disconnectExit == true, "DEAD after a write the power-off demand stands")
  session.mcu_id = identity
  -- No request is sent twice: a reply carries no reference to the request it answers.
  local once = beginWorld()
  local asked = {}
  for _ = 1, 1000 do
    once:tick()
    local m = q.messages[1]
    if m then asked[m.maxRetries or 0] = true end
    pump(); ticks = ticks + 1
    if once.ready or once.error then break end
  end
  check(once.ready, "ONCE the load finished")
  check(asked[0] and not asked[1], "ONCE nothing of the load is sent twice")
  -- Only a reading that is just shown may go unanswered.
  local polled = world()
  polled:pollReply({ api = "attitude" }, nil, "max_retries")
  check(polled.error == nil, "POLL a lost attitude ends nothing")
  polled.step, polled.pollJob, polled.lastPoll, polled.pollIndex = 11, nil, nil, 0
  polled:poll()
  check(polled.pollJob and polled.pollJob.optional == false or polled.pollJob == nil, "POLL a status poll is not optional")
  -- Back on a load that failed before anything was written waits for no reply.
  local failing = beginWorld()
  failCommand = 119
  run(failing, 40)
  failCommand = nil
  check(failing.error ~= nil, "DEAD failed load control")
  check(not failing.bus.wrote, "DEAD nothing was written before the failure")
  closed = 0
  failing.requestClose = function() closed = closed + 1 end
  q.sent = {}
  failing:back()
  for _ = 1, 5 do pump() end
  eq(closed, 1, "DEAD Back on an unwritten failed load leaves")
  eq(#q.sent, 0, "DEAD and sends nothing")
  -- A late status during a calibration pauses the controls; a held output still ends the visit.
  local calibrating = world()
  calibrating.calibrationAt = ticks
  calibrating.statusAt = ticks - 301
  q.messages = {}
  calibrating:tick()
  check(not calibrating.error, "CAL a late status during a calibration is no error")
  check(calibrating.statusWaiting == true, "CAL the controls pause for the status")
  local holding = world()
  holding.trial = { api = "board_auto_align", due = ticks + 1000, untilAt = ticks + 10000 }
  holding.statusAt = ticks - 301
  q.messages = {}
  holding:tick()
  check(holding.error ~= nil, "CAL a running wiring or alignment test still fails closed on a late status")
end
-- A held rotary between two refreshes: EdgeTX bills those callbacks to the refresh before them.
do
  local Log = load("lib/log.lua")
  local savedLog, savedPrefs = _G.rfsuite.Log, _G.rfsuite.preferences
  _G.rfsuite.Log, _G.rfsuite.preferences = Log, { general = { debug_level = "trace" } }
  local emitf, lines = Log.emitf, 0
  Log.emitf = function(tag, level, fmt, ...)
    if string.find(fmt, "edit ", 1, true) then lines = lines + 1 end
    return emitf(tag, level, fmt, ...)
  end
  local printed = print
  print = function() end
  local spin = world()
  print = printed
  check(spin.logTrace == true, "ROTARY trace control: the page traces")
  lines = 0
  spin.statusAt = ticks
  local row = spin:n("battery_config", "batteryCapacity", "x", 0, 20000)
  local value = 1000
  local used = 0
  debug.sethook(function() used = used + 1 end, "", 1)
  for _ = 1, 30 do value = value + 10; row.set(value) end
  debug.sethook()
  eq(spin.data.battery_config.batteryCapacity, value, "ROTARY every detent took the value")
  eq(lines, 1, "ROTARY one trace line between two ticks")
  check(used < 6000, "ROTARY thirty detents stay far below the 20000 of a call: " .. used)
  spin:tick()
  lines = 0
  value = value + 10; row.set(value)
  eq(lines, 1, "ROTARY the next tick traces again")
  -- The same on the way that waits for a fresh status.
  spin:tick()
  lines = 0
  spin.statusAt = ticks - 301
  for _ = 1, 30 do spin:applyEdit(function() end) end
  eq(lines, 1, "ROTARY one trace line while edits wait for a status")
  spin.pendingEdit, spin.pendingEditDropped, spin.statusQueued = nil, nil, nil
  spin.statusAt = ticks
  Log.emitf = emitf
  _G.rfsuite.Log, _G.rfsuite.preferences = savedLog, savedPrefs
end
-- An ESC this page can program is configured half-duplex by an ordinary edit, never a hidden write.
do
  local function setup(target)
    local lw = world()
    local c = lw.data.esc_sensor_config
    c.protocol, c.half_duplex, c.pin_swap = 1, 0, 0
    lw.data.board_info = target and { target_name = target } or nil
    lw.saved.esc_sensor_config = { protocol = 1, half_duplex = 0, pin_swap = 0 }
    lw.dirty.esc_sensor_config, lw.rebootPending = nil, nil
    lw.step = 11
    lw.statusAt = ticks
    return lw, c
  end
  local function protocolRow(lw)
    local cards = { load(PATH .. "steps/motor.lua")(lw)[2] }
    for _, card in ipairs(cards) do
      for _, row in ipairs(card.rows or {}) do
        if row.label == L.protocol and row.set then return row end
      end
    end
  end
  do
    -- The numbers are ESC_SENSOR_PROTO_* in the firmware, and each name has to sit on its own.
    local lw = setup("STM32F7X2")
    local expected = {"BLHeli32","Hobbywing V4","Hobbywing V5","Scorpion","Kontronik","OMPHobby","ZTW","APD","OpenYGE","FLYROTOR","Graupner","XDFLY","FBUS","SRXL2"}
    local byNumber = {}
    for _, value in ipairs(lw:telemetryProtocols()) do byNumber[value[1]] = value[2] end
    for number, name in ipairs(expected) do eq(byNumber[number], name, "HALF protocol " .. number .. " is " .. name) end
    eq(byNumber[16], nil, "HALF Goosky is not offered to an FC that does not store it")
    lw.data.esc_sensor_config.protocol = 16
    local stored = {}
    for _, value in ipairs(lw:telemetryProtocols()) do stored[value[1]] = value[2] end
    eq(stored[16], "Goosky", "HALF a stored Goosky keeps its name")
    lw.data.esc_sensor_config.protocol = 9
  end
  local function choose(lw, protocol)
    local row = protocolRow(lw)
    check(row ~= nil, "HALF the type row is found")
    for i, value in ipairs(lw:telemetryProtocols()) do
      if value[1] == protocol then row.set(i); return end
    end
    check(false, "HALF protocol " .. protocol .. " is offered")
  end
  local lw, c = setup("STM32F7X2")
  q.sent = {}
  choose(lw, 9)
  eq(c.protocol, 9, "HALF the type is chosen")
  eq(c.half_duplex, 1, "HALF a programmable ESC is configured half-duplex")
  eq(c.pin_swap, 1, "HALF pin swap on this MCU")
  check(lw.dirty.esc_sensor_config == true and lw.rebootPending == true, "HALF an ordinary edit, saved with the restart")
  for _ = 1, 5 do lw.statusAt = ticks; lw:tick(); pump(); ticks = ticks + 1 end
  local wroteConfig = false
  for _, m in ipairs(q.sent) do if m.command == api("esc_sensor_config").writeCommand then wroteConfig = true end end
  check(not wroteConfig, "HALF nothing is written before Save")
  -- Back to an ESC this page cannot program before saving: the wiring is what it was.
  choose(lw, 2)
  eq(c.half_duplex, 0, "HALF the round trip takes half-duplex back")
  eq(c.pin_swap, 0, "HALF the round trip takes pin swap back")
  local f4, cf = setup("STM32F405")
  choose(f4, 9)
  eq(cf.half_duplex, 1, "HALF F4 half-duplex")
  eq(cf.pin_swap, 0, "HALF no pin swap on F4")
  local unknown, cu = setup(nil)
  choose(unknown, 9)
  eq(cu.pin_swap, 1, "HALF a missing board record does not skip the swapped wiring")
  -- Controls: an ESC this page cannot program keeps its wiring, and half-duplex already on stays as set.
  local plain, cp = setup("STM32F7X2")
  choose(plain, 2)
  eq(cp.half_duplex, 0, "HALF an ESC this page cannot program keeps half-duplex off")
  local set, cs = setup("STM32F7X2")
  cs.half_duplex, cs.pin_swap = 1, 0
  choose(set, 9)
  eq(cs.pin_swap, 0, "HALF half-duplex already on keeps its pin swap")
  -- What detection reports, and the button for an ESC saved without half-duplex.
  local found, cd = setup("STM32F7X2")
  cd.protocol = 9
  check(found:escTelemetryOnly() == true, "HALF telemetry only is recognised")
  found:escUseHalfDuplex()
  eq(cd.half_duplex, 1, "HALF the button sets half-duplex")
  check(found:escTelemetryOnly() == false, "HALF half-duplex is no longer telemetry only")
  cd.protocol = 2
  check(found:escTelemetryOnly() == false, "HALF no such claim for an ESC this page cannot program")
  q.sent = {}
end
-- A card's entry is queued behind the release of the card before. The step menu opened, or a jump with
-- staged changes asked about, before that entry runs takes it with it: nothing is held behind the menu or the
-- question. Closing the menu runs the card's entry again.
do
  local function settle(lw)
    for _ = 1, 200 do lw:tick(); pump(); ticks = ticks + 1; if lw.bus:idle() and not lw.buildRequested then break end end
  end
  local function prepared()
    local lw = world()
    settle(lw)
    local entered = 0
    lw.cards[lw.card].enter = function() entered = entered + 1; lw:holdAxes(1, 500) end
    lw.statusAt = ticks
    lw:navigate(lw.step, lw.card)
    lw:tick(); ticks = ticks + 1
    return lw, function() return entered end
  end
  local lw, entered = prepared()
  check(not lw.bus:idle() and entered() == 0, "ENTRY control: the card's entry is queued, not run yet")
  lw:openStepMenu()
  settle(lw)
  check(lw.stepMenu == true, "ENTRY control: the step menu is open")
  eq(entered(), 0, "ENTRY a queued entry does not run behind the step menu")
  check(next(lw.holds) == nil, "ENTRY nothing is held behind the step menu")
  lw:closeStepMenu()
  settle(lw)
  eq(entered(), 1, "ENTRY closing the step menu runs the card's entry")
  check(next(lw.holds) ~= nil, "ENTRY and its hold is set again")
  lw:release(); settle(lw)
  lw, entered = prepared()
  lw:openStepMenu()
  lw.dirty.test = true
  lw:jumpToStep(lw.step == 1 and 2 or 1)
  settle(lw)
  check(lw.confirmExit == true, "ENTRY control: the jump asks about the staged change")
  eq(entered(), 0, "ENTRY a queued entry does not run behind the jump's question")
  check(next(lw.holds) == nil, "ENTRY nothing is held behind the jump's question")
  -- Nothing of this world stays queued: a later check counts the controllers still reachable.
  q.messages, q.sent = {}, {}
end
-- While an ESC read or write runs, neither the step menu nor a jump leaves the visit its replies belong to.
do
  local lw = world()
  lw.escBusy = true
  lw:openStepMenu()
  check(lw.stepMenu == nil, "ESC the step menu does not open while an ESC operation runs")
  lw.escBusy = nil
  lw:openStepMenu()
  check(lw.stepMenu == true, "ESC control: it opens once the operation is over")
  local step = lw.step
  lw.escBusy = true
  lw.statusAt = ticks
  lw:jumpToStep(step == 1 and 2 or 1)
  check(lw.step == step and lw.stepMenu == true, "ESC a jump waits for the ESC operation")
  lw.escBusy = nil
  -- Nothing of this world stays queued: a later check counts the controllers still reachable.
  q.messages, q.sent = {}, {}
end
-- A switch whose edit waits for a fresh status follows the latest input: back to the value the row holds
-- calls the waiting edit off, also across a rebuild, and a flip without a value flips the waiting one.
do
  local function settle(lw)
    for _ = 1, 200 do lw:tick(); pump(); ticks = ticks + 1; if lw.bus:idle() and not lw.buildRequested then break end end
  end
  local function toggleOf(lw)
    local job = view.new(lw, { w = 480, h = 272 }, diagrams)
    while not job.done do job:step() end
    for _, item in ipairs(job.children) do if item.type == "toggle" then return item end end
  end
  local lw = world()
  settle(lw)
  lw.cards, lw.card = { lw:cardDef("T", "d", { lw:check("probe", "Probe") }) }, 1
  local item = toggleOf(lw)
  check(item ~= nil, "SWITCH control: the card draws a switch")
  lw.statusAt = ticks - 301
  item.set(true)
  check(lw.pendingEdit ~= nil and not lw.checks.probe, "SWITCH control: an edit waits for a fresh status")
  item.set(false)
  settle(lw)
  check(not lw.checks.probe, "SWITCH on then off while the status is pending leaves it off")
  lw.checks.probe = nil
  lw.statusAt = ticks - 301
  item = toggleOf(lw)
  item.set(true)
  item = toggleOf(lw)                          -- a rebuild in between makes the switch anew
  item.set(false)
  settle(lw)
  check(not lw.checks.probe, "SWITCH on, a rebuild, then off while pending leaves it off")
  -- Two rows of the same label are two switches: each one's input is its own.
  lw.cards, lw.card = { lw:cardDef("T", "d", { lw:check("probeA", "Probe"), lw:check("probeB", "Probe") }) }, 1
  local function toggles()
    local job = view.new(lw, { w = 480, h = 272 }, diagrams)
    while not job.done do job:step() end
    local found = {}
    for _, it in ipairs(job.children) do if it.type == "toggle" then found[#found + 1] = it end end
    return found
  end
  lw.statusAt = ticks - 301
  local pair = toggles()
  check(#pair == 2, "SWITCH control: two switches of the same label are drawn")
  pair[1].set(true)
  pair[2].set(false)                           -- the second row is off already: nothing to do for it
  settle(lw)
  check(lw.checks.probeA == true and not lw.checks.probeB, "SWITCH a second switch of the same label leaves the first one's edit")
  -- Both switches turned on while the status is pending: each keeps its own edit, and both apply.
  lw.checks.probeA, lw.checks.probeB = nil, nil
  lw.statusAt = ticks - 301
  pair = toggles()
  pair[1].set(true)
  pair[2].set(true)
  check(not lw.checks.probeA and not lw.checks.probeB, "SWITCH control: two switch edits wait for a fresh status")
  settle(lw)
  check(lw.checks.probeA == true and lw.checks.probeB == true, "SWITCH two switches turned on while pending both apply")
  -- One of two waiting switch edits called off: the other one still applies.
  lw.checks.probeA, lw.checks.probeB = nil, nil
  lw.statusAt = ticks - 301
  pair = toggles()
  pair[1].set(true)
  pair[2].set(true)
  pair[1].set(false)
  check(lw.pendingEdit ~= nil, "SWITCH one of two waiting edits called off keeps the other waiting")
  settle(lw)
  check(not lw.checks.probeA and lw.checks.probeB == true, "SWITCH one of two waiting switches called off leaves the other's edit")
  lw.cards, lw.card = { lw:cardDef("T", "d", { lw:check("probe", "Probe") }) }, 1
  lw.checks.probe = nil
  lw.statusAt = ticks - 301
  item = toggleOf(lw)
  item.set(true)
  item.set(nil)                                -- a flip: from the waiting on, that is off
  settle(lw)
  check(not lw.checks.probe, "SWITCH a flip while an edit waits flips the waiting value")
  check(lw.switchEdit == nil, "SWITCH nothing of the switch is kept once the status has answered")
  -- Nothing of this world stays queued: a later check counts the controllers still reachable.
  q.messages, q.sent = {}, {}
end
print("Source contracts: "..#contractCases.." scenario groups")
for name,count in pairs(worst) do print(string.format("BUDGET %-12s %d / 14000",name,count)) end
if arg[1]=="--export" then
  local function json(v)
    if type(v)=="string" then return '"'..string.gsub(string.gsub(string.gsub(v,'\\','\\\\'),'"','\\"'),'\n','\\n')..'"' end
    if type(v)=="number" or type(v)=="boolean" then return tostring(v) end
    if type(v)~="table" then return "null" end
    local parts={};local array=#v>0
    for k,x in pairs(v) do parts[#parts+1]=(array and "" or json(tostring(k))..":")..json(x) end
    return (array and "[" or "{")..table.concat(parts,",")..(array and "]" or "}")
  end
  local file=assert(io.open(arg[2],"w"));file:write(json(exported));file:close()
end
-- The radio fonts have no em dash or ellipsis glyph: such a character draws as a gap.
for _,locale in ipairs({"en","de"}) do
  local file=assert(io.open("src/rfsuite/i18n/"..locale..".lua","rb"));local text=file:read("a");file:close()
  local first,_,indent=string.find(text,"\n([ ]*)helicopter_setup = {")
  local last=first and string.find(text,"\n"..(indent or "").."}",first+1,true)
  local block=last and string.sub(text,first,last) or ""
  check(#block>1000,"I18N "..locale.." wizard strings found")
  check(not string.find(block,"\226\128\148",1,true) and not string.find(block,"\226\128\166",1,true),
    "I18N "..locale.." wizard strings use glyphs the radio fonts have")
end
check(uncachedStepLoads>0,"STEP files are read past the tool's chunk cache")
-- A card set rebuilt on the same step runs the held chunk again and reads nothing from the card.
check(stepBuilds > uncachedStepLoads, string.format("STEP rebuilds on the same step reuse the held file (%d builds, %d reads)", stepBuilds, uncachedStepLoads))
do
  -- A table held here on purpose is the control: it must survive the same collections.
  local held = setmetatable({}, { __mode = "k" }); local control = {}; held[control] = true
  collectgarbage("collect"); collectgarbage("collect")
  local alive = 0; for _ in pairs(stepCards) do alive = alive + 1 end
  check(held[control] == true, "STEP collectability control: a held table survives the collections")
  -- A few controllers of this file stay reachable to its end, each with the cards of its current step; every
  -- other build must be gone. With the step file read past the cache, nothing else keeps that code alive.
  check(uncachedStepLoads >= 20 and alive <= 5, string.format("STEP cards of left steps are collectable (%d builds, %d alive)", stepBuilds, alive))
  -- The same bound for the loaded chunks: each of those controllers holds its current step's chunk only.
  local chunks = 0; for _ in pairs(stepChunks) do chunks = chunks + 1 end
  check(uncachedStepLoads >= 20 and chunks <= 5, string.format("STEP chunks of left steps are collectable (%d reads, %d alive)", uncachedStepLoads, chunks))
end
-- One controller step by step: a rebuild on the same step runs the held chunk again, a step change
-- reads the next file, and from then on only the current step's chunk is held.
do
  local cw = world()
  local function settle()
    for _ = 1, 100 do
      if not cw.buildRequested and cw.bus:idle() then return true end
      cw:tick(); pump(); ticks = ticks + 1
    end
    return false
  end
  -- A chunk is only ever put in a weak table here, from inside a helper: a local of this block that
  -- still referred to one would keep it alive through the collections.
  local function current() return cw.stepChunk and loadedChunk[cw.stepChunk.chunk] end
  local function mark(t) local c = current(); if c then t[c] = true end end
  local function holds(t) local c = current(); return c ~= nil and t[c] == true end
  local function count(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end
  local function collect() collectgarbage("collect"); collectgarbage("collect") end
  local departed = setmetatable({}, { __mode = "k" })
  local kept = setmetatable({}, { __mode = "k" })
  check(settle() and current() ~= nil and cw.stepChunk.key == steps[cw.step],
    "CHUNK the controller holds the chunk of its current step")
  mark(departed)
  local reads, builds, from = uncachedStepLoads, stepBuilds, cw.step
  cw.buildRequested = true
  check(settle() and uncachedStepLoads == reads and stepBuilds == builds + 1 and holds(departed),
    string.format("CHUNK a rebuild on the same step runs the held chunk (%d reads, %d builds)",
      uncachedStepLoads - reads, stepBuilds - builds))
  -- Control: the departed step's record, still reachable from the controller, keeps its chunk.
  cw.retainedStepChunk = cw.stepChunk
  cw:navigate(from + 1, 1)
  check(settle() and uncachedStepLoads == reads + 1 and cw.step == from + 1 and cw.stepChunk.key == steps[from + 1]
    and not holds(departed), "CHUNK a step change reads the next step's file")
  mark(kept)
  collect()
  check(count(departed) == 1, "CHUNK control: a departed chunk the controller still reaches survives the collections")
  cw.retainedStepChunk = nil
  collect()
  check(count(departed) == 0, "CHUNK the departed step's chunk is collectable")
  check(holds(kept) and stepChunks[loadedChunk[cw.stepChunk.chunk]] ~= nil, "CHUNK the current step's chunk stays held")
end
print(string.format("Wizard: %d assertions, %d failures",assertions,failures))
if failures>0 then os.exit(1) end
