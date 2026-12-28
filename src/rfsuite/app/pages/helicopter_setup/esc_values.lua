-- What a read ESC parameter block says in plain words: the model and the BEC voltage set in the ESC.
-- Loaded once per read. A value that cannot be named for certain is left out, never guessed.
local ESC_TOOLS = "app/pages/setup/esc_motors/esc_tools/escmfg/"
return function(w, family, block)
  local values = { model = block.model_name or block.esc_type or block.esc_model, firmware = block.firmware_version }
  if family.api == "esc_parameters_yge" then
    local tool = w:loadModule(ESC_TOOLS .. "yge/init.lua")
    local model = tool.escModels and tool.escModels[block.esc_type]
    if model then values.model = model.name end
    -- 103547 is what YGE writes as 1.03547.
    if (values.firmware or 0) > 0 then values.firmware = string.format("%.5f", values.firmware / 100000) end
    -- An Opto has no BEC; its field stands for nothing.
    if block._present and block._present.lv_bec_voltage and block.lv_bec_voltage > 0
      and not (model and string.find(model.name, "Opto", 1, true)) then
      values.bec = string.format("%.1f V", block.lv_bec_voltage / 10)
    end
  elseif block._supported and block._supported.bec_voltage then
    -- The byte counts the entries of a list that belongs to the hardware. For one the tool does not know, no voltage is said.
    for name, profile in pairs(w.bus.apis[family.api].PROFILES or {}) do
      if profile == block._profile and name ~= "default" then
        local tables = w:loadModule(ESC_TOOLS .. "hw5/profile.lua").PROFILES[name]
        local list = tables and tables.tables and tables.tables.bec_voltage
        local text = list and list[(block.bec_voltage or -1) + 1]
        if text then values.bec = string.gsub(text, "V$", " V") end
      end
    end
  end
  -- A Hobbywing fills its field up with spaces, in front as well.
  if type(values.firmware) == "string" then values.firmware = string.match(values.firmware, "^%s*(.-)%s*$") end
  return values
end
