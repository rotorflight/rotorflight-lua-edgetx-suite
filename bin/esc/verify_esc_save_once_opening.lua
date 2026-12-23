-- A run of its own of bin/esc/verify_esc_save_once.lua: the way to the first read.
ESC_SAVE_PART = "opening"
assert(loadfile("bin/esc/verify_esc_save_once.lua"))(table.unpack(arg))
