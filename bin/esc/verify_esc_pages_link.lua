-- The second half of bin/esc/verify_esc_pages.lua, a run of its own: a short loss of the link before Save, and answers that come
-- late, behind the choice of another ESC.
ESC_PAGES_PART = "link"
assert(loadfile("bin/esc/verify_esc_pages.lua"))(table.unpack(arg))
