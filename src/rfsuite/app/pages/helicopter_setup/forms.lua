local M = {}
local AUX_KEYS={"aux1","aux2","aux3"}
function M.attach(w, PortLabels)
  M.protocols(w)
  function w:channelNumber(aux)
    local raw=aux<3 and self.data.rx_map[AUX_KEYS[aux+1]] or nil
    return raw and raw+1 or aux+6
  end
  function w:n(api, key, label, lo, hi, reboot, live, divisor)
    return { kind = "number", label = label, min = lo, max = hi, divisor = divisor,
      get = function() return self.data[api][key] end,
      set = function(v) self:field(api, key, v, reboot, live) end }
  end
  function w:c(api, key, label, values, reboot, live, offset)
    offset = offset or 0
    return { kind = "choice", label = label, values = values, allowUnset = offset > 0,
      get = function() return self.data[api][key] - offset + 1 end,
      set = function(v) self:field(api, key, v + offset - 1, reboot, live) end }
  end
  function w:button(label, press, enabled) return { kind = "button", label = label, press = press, enabled = enabled } end
  function w:value(label, get) return { kind = "value", label = label, get = get } end
  -- Sends the pilot to another Suite page where the host offers it; leaving releases the wizard,
  -- so an unsaved change is settled first.
  function w:openSuitePage(menuId)
    if next(self.dirty) then self.message = self.L.saveFirst; return end
    if type(self.openPage) ~= "function" then return end
    if self.logInfo then self:log("info", "leaving for %s", menuId) end
    self.leaveTarget = menuId
    self:close()
  end
  -- Where a stick is now: a direction and its travel, or centre (rc_command, -500..500).
  local stickWords = { [1] = { "dirRight", "dirLeft" }, [2] = { "dirForward", "dirBack" },
    [3] = { "dirRight", "dirLeft" }, [4] = { "dirUp", "dirDown" } }
  function w:stickNow(axis)
    local command = self.data.rc_command and self.data.rc_command.commands[axis]
    if type(command) ~= "number" then return "--" end
    local percent = math.floor(math.abs(command) / 5 + 0.5)
    if percent < 5 then return self.L.stickCentre end
    return string.format(self.L.stickNow, self.L[stickWords[axis][command > 0 and 1 or 2]], math.min(percent, 100))
  end
  -- A yes/no answer is a toggle button, not a list: the page gets no wakeup while a native
  -- list is open, so a running test would outlive its status window behind it.
  function w:check(key, label)
    return { kind = "toggle", label = label, values = { self.L.no, self.L.yes },
      get = function() return self.checks[key] and 2 or 1 end,
      set = function(v)
        self.checks[key] = v == 2
        if self.logTrace then self:log("trace", "answer %s %s", key, tostring(v == 2)) end
        -- Answering clears the reminder that asked for the answer.
        if v == 2 and self.message == self.L.confirmCheck then self.message = self.L.ready end
      end }
  end
  function w:cardDef(title, detail, rows, enter, art)
    return { title = title, detail = detail, rows = rows, enter = enter, art = art }
  end
  -- A feature the firmware reads at boot asks for a restart when the bit really changes.
  function w:feature(bit, enabled, reboot)
    local f = self.data.feature_config
    local before = f.enabledFeatures
    if enabled then f.enabledFeatures = f.enabledFeatures | (1 << bit)
    else f.enabledFeatures = f.enabledFeatures & (~(1 << bit)) end
    self:touch("feature_config", reboot and f.enabledFeatures ~= before or nil)
  end
  function w:port(label, bit)
    local ids, values = {}, {}
    for i = 1, 12 do
      local p = "port_" .. i .. "_"
      local id, mask = self.data.serial_config[p .. "identifier"], self.data.serial_config[p .. "function_mask"]
      if id and id ~= 20 and (mask == 0 or (mask & bit) ~= 0) then
        local name = id==30 and "SOFTSERIAL1" or id==31 and "SOFTSERIAL2" or id==40 and "LPUART1" or "UART" .. (id + 1)
        local printed = PortLabels.label(self.data.board_info and self.data.board_info.board_design, id,
          self.data.board_info and self.data.board_info.board_name)
        ids[#ids + 1] = i; values[#values + 1] = printed and (printed .. " [" .. name .. "]") or name
      end
    end
    if #ids == 0 then values[1] = self.L.noPort end
    return { kind = "choice", label = label, values = values, allowUnset = true,
      get = function()
        for n, i in ipairs(ids) do
          if (self.data.serial_config["port_" .. i .. "_function_mask"] & bit) ~= 0 then return n end
        end; return 0
      end,
      set = function(v)
        if not ids[v] then return end
        -- The one that has it already, unless a second one has it, too: then the choice says which.
        local holders = 0
        for i = 1, 12 do if ((self.data.serial_config["port_" .. i .. "_function_mask"] or 0) & bit) ~= 0 then holders = holders + 1 end end
        if holders == 1 and (self.data.serial_config["port_"..ids[v].."_function_mask"] & bit) ~= 0 then return end
        for i = 1, 12 do
          local key = "port_" .. i .. "_function_mask"
          if self.data.serial_config[key] then self.data.serial_config[key] = self.data.serial_config[key] & (~bit) end
        end
        local key = "port_" .. ids[v] .. "_function_mask"
        self.data.serial_config[key] = self.data.serial_config[key] | bit
        if self.logDebug then self:log("debug", "port %s takes function %s", ids[v], bit) end
        self:touch("serial_config", true)
      end }
  end
  function w:input(axis, key, label, lo, hi, divisor)
    return { kind = "number", label = label, min = lo, max = hi, divisor = divisor,
      get = function() return self.data.mixer_input.inputs[axis][key] end,
      set = function(v) self.data.mixer_input.inputs[axis][key] = v; self:touch("mixer_input", false, true) end }
  end
  function w:invertInput(axis)
    local r = self.data.mixer_input.inputs[axis]; r.rate = -r.rate; self:touch("mixer_input", false, true)
    if self.logDebug then self:log("debug", "input %s reversed, rate %s", axis, r.rate) end
  end
  -- The reverse button says whether the axis is reversed now; a getter, so a press shows at once.
  function w:reversalLabel(axis)
    local normal, reversed = self.L.wrongReverse, self.L.wrongReverse .. "  (" .. self.L.reversed .. ")"
    return function() return self.data.mixer_input.inputs[axis].rate < 0 and reversed or normal end
  end
  function w:ack(key)
    if not self.checks[key] then self.message = self.L.confirmCheck; return false end
    return true
  end
end
-- Explicit wire IDs keep sparse/versioned protocol menus safe.
function M.protocols(w)
  function w:apiAtLeast(minor)
    local major, value = string.match(tostring(self:session().apiVersion or ""), "(%d+)%.(%d+)")
    return tonumber(major or 0) > 12 or tonumber(major or 0) == 12 and tonumber(value or 0) >= minor
  end
  function w:enum(api, key, label, entries, reboot)
    local values = {}; for i, e in ipairs(entries) do values[i] = e[2] end
    return { kind = "choice", label = label, values = values, allowUnset = true,
      get = function()
        for i,e in ipairs(entries) do if e[1] == self.data[api][key] then return i end end
        return 0
      end,
      set = function(v) if entries[v] then self:field(api, key, entries[v][1], reboot) end end }
  end
  function w:receiverProtocols()
    local e = {{9,"CRSF / ELRS"},{2,"S.BUS"},{0,"DSM/1024"},{1,"DSM/2048"},{10,"SRXL"},{13,"SRXL2"},
      {14,"GHOST"},{3,"SUMD"},{4,"SUMH"},{7,"IBUS"},{5,"XBUS B"},{6,"XBUS RJ01"},{8,"Jeti EXBUS"},{12,"F.PORT"}}
    if self:apiAtLeast(10) then
      -- From API 12.10 the firmware detects FBUS or F.Port2 speed on either id, so only FBUS
      -- is offered; id 16 stays listed, as FBUS, only while the FC still stores it.
      local stored = (self.data.rx_config or {}).serialrx_provider
      e[#e+1]={15,"S.BUS2"}
      if stored == 16 then e[#e+1]={16,"FBUS"} end
      e[#e+1]={17,"FBUS"}
    elseif self:apiAtLeast(7) then
      e[#e+1]={15,"S.BUS2"}; e[#e+1]={16,"F.PORT2"}; e[#e+1]={17,"FBUS"}
    end
    if self:apiAtLeast(8) then e[#e+1]={18,"XBUS A"} end
    if self:apiAtLeast(9) then e[#e+1]={19,"IBUS2"} end
    return e
  end
  function w:motorProtocols()
    -- The usual heli ESC protocols first. DShot600 follows with the rest: it is fussy about
    -- long, noisy ESC leads.
    local e = {{0,"PWM"},{5,"DSHOT150"},{6,"DSHOT300"},{7,"DSHOT600"},{8,"PROSHOT"},
      {1,"ONESHOT125"},{2,"ONESHOT42"},{3,"MULTISHOT"}}
    local disabled = 9
    if self:apiAtLeast(8) then e[#e+1]={9,"CASTLE"}; disabled=10 end
    if self:apiAtLeast(10) then e[#e+1]={10,"SRXL2"}; disabled=11 end
    e[#e+1]={disabled,self.L.off}; return e
  end
  function w:telemetryProtocols()
    local names = {self.L.off,"BLHeli32","Hobbywing V4","Hobbywing V5","Scorpion","Kontronik","OMPHobby", "ZTW",
      "APD","OpenYGE","FLYROTOR","Graupner"}
    if self:apiAtLeast(8) then names[#names+1]="XDFLY" end
    if self:apiAtLeast(9) then names[#names+1]="FBUS" end
    if self:apiAtLeast(10) then names[#names+1]="SRXL2" end
    local e={}; for i,n in ipairs(names) do e[i]={i-1,n} end
    -- Listed only while the FC stores it: API 12.10 does not say the firmware has Goosky, and a
    -- Goosky ESC reads the same on BLHeli32.
    if (self.data.esc_sensor_config or {}).protocol == 16 then e[#e+1]={16,"Goosky"} end
    return e
  end
end

return M
