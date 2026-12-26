-- A run of its own of bin/esc/verify_esc_save_once.lua: another Save right behind one that was stopped.
ESC_SAVE_PART = "again"
assert(loadfile("bin/esc/verify_esc_save_once.lua"))(table.unpack(arg))
