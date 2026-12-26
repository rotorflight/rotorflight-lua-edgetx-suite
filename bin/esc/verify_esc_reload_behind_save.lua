-- Reload pressed while a 4-way ESC (AM32, BLHeli_S, Bluejay) is saved, at places from the press to the end of the read behind it: the
-- page never stays on "Saving", and the next Save goes out. A run of its own of bin/esc/verify_esc_pages.lua.
ESC_PAGES_PART = "reload"
assert(loadfile("bin/esc/verify_esc_pages.lua"))(table.unpack(arg))
