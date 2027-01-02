-- Lua allows at most 200 locals to be active at once in a function, a file's own top level (its main
-- chunk) included (MAXVARS in lparser.c). Two pull requests that each add a top-level local can both
-- compile on their own and still merge into a file that does not. So every Lua file under src/ is compiled
-- with extra locals declared ahead of everything else: below WARN_FREE free places it is named, below
-- MIN_FREE the check is red, while there is still room left.
--
-- A local declared first stays active to the end of the chunk, so the locals added at the top measure
-- the tightest point of the file, wherever that is: a local inside a do ... end block stops counting at
-- the block's end, and the peak can sit inside one. Locals inside a function count for that function.
--
-- What to do when a file is named: put a new helper into the module that owns the feature, or inside the
-- function or the do ... end block that uses it.
--
-- Nothing is run: load() only compiles. From the repository root:
--   lua5.3 bin/core/verify_main_chunk_locals.lua [--self-test]
-- Exit status: 0 green (also with warnings), 1 red, 2 no source files found.

local WARN_FREE, MIN_FREE = 20, 5

-- How many more top-level locals `source` takes, counted up to WARN_FREE, and what the compiler says to one
-- more; nil and the reason where it does not compile as it is.
local function room(source, name)
  local function compiles(extra)
    return load(string.rep("local _ = 0\n", extra) .. source, "=" .. name, "t")
  end
  if compiles(WARN_FREE) then return WARN_FREE end
  local ok, err = compiles(0)
  if not ok then return nil, err end
  local free = -1
  repeat
    free = free + 1
    ok, err = compiles(free + 1)
  until not ok
  return free, string.gsub(string.gsub(err, "^.-:%d+: ", ""), " near .*$", "")
end

-- "ok", "warn" or "red", and what to print for the last two.
local function judge(source, name)
  local free, err = room(source, name)
  if not free then return "red", "does not compile: " .. tostring(err) end
  if free >= WARN_FREE then return "ok" end
  return free < MIN_FREE and "red" or "warn", string.format(
    "room for %d more top-level locals, then %s (warning below %d, red below %d); move helpers into the function or a do ... end block that uses them",
    free, err, WARN_FREE, MIN_FREE)
end

local function selfTest()
  local function locals(n) return string.rep("local a = 1\n", n) end
  local nested = "local function f()\n" .. locals(190) .. "end\n"
  local cases = {
    { "one over the limit", locals(201), "red", "too many local variables" },
    { "the limit itself", locals(200), "red", "room for 0 " },
    { "one under the red border", locals(196), "red", "room for 4 " },
    { "on the red border", locals(195), "warn", "room for 5 " },
    { "one under the warning border", locals(181), "warn", "room for 19 " },
    { "on the warning border", locals(180), "ok" },
    { "the locals of nested functions do not count", nested .. nested, "ok" },
    { "a return at the end", locals(190) .. "return a\n", "warn", "room for 10 " },
    { "the peak inside a block", locals(150) .. "do\n" .. locals(40) .. "end\nlocal b = 1\n", "warn", "room for 10 " },
    { "another limit met first", "print(" .. string.rep("1,", 251) .. "1)\n", "red", "registers" },
    { "a file that is not Lua", "local = 1\n", "red", "does not compile" },
  }
  local failures = 0
  for _, case in ipairs(cases) do
    local level, text = judge(case[2], "planted")
    if level ~= case[3] or (case[4] and not string.find(text, case[4], 1, true)) then
      failures = failures + 1
      print(string.format("FAIL self-test, %s: %s, %s", case[1], level, tostring(text)))
    end
  end
  print(string.format("self-test: %d planted files, %d failures", #cases, failures))
  return failures == 0
end

-- git names the files on every system, where a plain `find` is another program on Windows. A tree
-- exported without its .git falls back on `find`.
local function sources()
  local list
  for _, command in ipairs({ 'git -c core.quotepath=off ls-files -c -o --exclude-standard "src/*.lua"', "find src -name '*.lua'" }) do
    list = {}
    local pipe = io.popen(command)
    if pipe then
      for path in pipe:lines() do list[#list + 1] = path end
      if not pipe:close() then list = {} end        -- a list cut short is none
    end
    if #list > 0 then break end
  end
  table.sort(list)
  return list
end

if arg[1] == "--self-test" then os.exit(selfTest() and 0 or 1) end

local list = sources()
if #list == 0 then
  print("FAIL no source files found: run from the repository root")
  os.exit(2)
end
local count = { ok = 0, warn = 0, red = 0 }
for _, path in ipairs(list) do
  local file = io.open(path, "rb")
  local level, text = "red", "cannot be read"
  if file then
    level, text = judge(file:read("a"), path)
    file:close()
  end
  count[level] = count[level] + 1
  if level ~= "ok" then
    print(string.format("%s %s: %s", level == "red" and "FAIL" or "WARN", path, text))
    -- On GitHub a warning of a green job shows on the pull request only in this form.
    if level == "warn" and os.getenv("GITHUB_ACTIONS") then print(string.format("::warning file=%s::%s", path, text)) end
  end
end
print(string.format("top-level locals: %d files, %d with less than %d places free, %d red", #list, count.warn + count.red, WARN_FREE, count.red))
if count.red > 0 then os.exit(1) end
