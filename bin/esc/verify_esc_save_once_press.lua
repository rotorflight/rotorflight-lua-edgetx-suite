-- A run of its own of bin/esc/verify_esc_save_once.lua: the press of Save.
ESC_SAVE_PART = "press"
assert(loadfile("bin/esc/verify_esc_save_once.lua"))(table.unpack(arg))
