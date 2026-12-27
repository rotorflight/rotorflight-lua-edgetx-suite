-- A run of its own of bin/esc/verify_esc_save_once.lua: the answers of the selection, and another ESC chosen.
ESC_SAVE_PART = "select"
assert(loadfile("bin/esc/verify_esc_save_once.lua"))(table.unpack(arg))
