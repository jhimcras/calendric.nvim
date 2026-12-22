local eq = MiniTest.expect.equality
local H = require("helpers")
local date = require("calendric.date")
local search = require("calendric.search")
local model = require("calendric.model")

local T = MiniTest.new_set()

local function with_opts(o, fn)
  local saved = { ic = vim.o.ignorecase, sc = vim.o.smartcase }
  vim.o.ignorecase, vim.o.smartcase = o.ic, o.sc
  local ok, err = pcall(fn)
  vim.o.ignorecase, vim.o.smartcase = saved.ic, saved.sc
  assert(ok, err)
end

T["compile: ignorecase / smartcase"] = function()
  with_opts({ ic = false, sc = false }, function()
    eq(search.compile("abc")("ABC"), false)
  end)
  with_opts({ ic = true, sc = false }, function()
    eq(search.compile("abc")("xABCx"), true)
    eq(search.compile("Abc")("xabcx"), true)
  end)
  with_opts({ ic = true, sc = true }, function()
    eq(search.compile("abc")("ABC"), true) -- lowercase only: ignored
    eq(search.compile("Abc")("abc"), false) -- contains uppercase: case-sensitive
    eq(search.compile("Abc")("xAbcx"), true)
    eq(search.compile("a\\Sc")("abc"), true) -- uppercase in an escape does not affect smartcase
  end)
  with_opts({ ic = true, sc = true }, function()
    eq(search.compile("Ä")("ä"), false) -- a non-ASCII uppercase letter also makes it case-sensitive
    eq(search.compile("Ä")("Ä"), true)
    eq(search.compile("ä")("Ä"), true)
  end)
  with_opts({ ic = false, sc = false }, function()
    eq(search.compile("^회.*의$")("회의"), true) -- vim regex
    eq(search.compile("[")("a[b"), true) -- an invalid regex becomes a substring search
  end)
end

T["matches: title / description / tags"] = function()
  local m = search.compile("jira")
  eq(search.matches(m, { title = "jira 이슈" }), true)
  eq(search.matches(m, { title = "a", desc = "see jira ticket" }), true)
  eq(search.matches(m, { title = "a", tags = { "work", "jira" } }), true)
  eq(search.matches(m, { title = "a", desc = "b", tags = { "work" } }), false)
end

T["matches: location"] = function()
  local m = search.compile("301")
  eq(search.matches(m, { title = "회의", location = "3층 301호" }), true)
  eq(search.matches(m, { title = "회의", location = "302호" }), false)
end

local function fill()
  local store = H.store()
  assert(store:add(H.event({ id = "A", title = "회의 준비", start = "2025-03-02" })))
  assert(store:add(H.event({ id = "B", title = "점심", desc = "회의 후", start = "2026-11-03" })))
  assert(store:add(H.event({ id = "C", title = "독서", tags = { "회의록" }, start = "2026-11-10" })))
  assert(store:add(H.event({ id = "D", title = "주간 회의", start = "2026-11-04", rrule = "FREQ=WEEKLY;COUNT=3" })))
  assert(store:add(H.event({ id = "E", title = "회의 2028", start = "2028-01-05" })))
  assert(store:add(H.event({ id = "F", title = "무관", start = "2026-11-05" })))
  return store
end

T["find: all year files + one entry per recurring master, sorted by date"] = function()
  local store = fill()
  local m = model.new()
  local list = search.find(store, m, "회의")
  eq(vim.tbl_map(function(e) return e.id end, list), { "A", "B", "D", "C", "E" })
end

T["find: excludes hidden calendars"] = function()
  local store = fill()
  store:set_hidden("default", true)
  eq(#search.find(store, model.new(), "회의"), 0)
end

T["find: a plain word pattern skips unread year files without a hit (\\u escapes and loaded files still searched)"] = function()
  local dir = H.tmpdir()
  local function file(year, body)
    H.write(dir .. "/default/" .. year .. ".json", '{"version":1,"year":' .. year .. ',"events":[' .. body .. "]}")
  end
  file(2024, '{"id":"A","title":"Plan Review","start":"2024-03-01"}')
  file(2025, '{"id":"B","title":"lunch","start":"2025-03-01"}')
  file(2026, '{"id":"C","title":"\\u0050lan review","start":"2026-03-01"}') -- "Plan review" with an escaped P
  local store = H.store({ dir = dir })
  with_opts({ ic = true, sc = true }, function()
    local ids = function(list)
      return vim.tbl_map(function(e) return e.id end, list)
    end
    eq(ids(search.find(store, model.new(), "Plan review")), { "C" }) -- smartcase: case-sensitive like the event match
    eq(ids(search.find(store, model.new(), "plan review")), { "A", "C" })
    eq(store.files.default[2025], nil) -- no hit in the raw text: not decoded or cached
    eq(ids(search.find(store, model.new(), "l.nch")), { "B" }) -- regex pattern: every file is read
    eq(ids(search.find(store, model.new(), "lunch")), { "B" }) -- already loaded file
  end)
end

T["step: n/N wrap around (off-screen years, next occurrence of recurring events)"] = function()
  local store = fill()
  local m = model.new()
  local list = search.find(store, m, "회의")
  local function fwd(from)
    return date.format(search.step(m, list, date.parse_iso(from), 1))
  end
  local function back(from)
    return date.format(search.step(m, list, date.parse_iso(from), -1))
  end
  eq(fwd("2026-11-01"), "2026-11-03")
  eq(fwd("2026-11-03"), "2026-11-04") -- first occurrence of the recurring event
  eq(fwd("2026-11-04"), "2026-11-10") -- C (11/10) before 11/11
  eq(fwd("2026-11-10"), "2026-11-11") -- next occurrence of the recurring event
  eq(fwd("2026-11-18"), "2028-01-05") -- off-screen year
  eq(fwd("2028-01-05"), "2025-03-02") -- wrap around
  eq(back("2026-11-03"), "2025-03-02")
  eq(back("2025-03-02"), "2028-01-05") -- backward wrap around
  eq(back("2026-11-18"), "2026-11-11")
end

T["step: multi-day events whose start date is excluded go to the first shown day"] = function()
  local store = H.store()
  assert(store:add(H.event({ id = "X", title = "needle", start = "2026-11-24", ["end"] = "2026-11-25", exdate = { "2026-11-24" } })))
  local m = model.new()
  local list = search.find(store, m, "needle")
  eq(date.format(search.step(m, list, date.parse_iso("2026-11-23"), 1)), "2026-11-25")
end

T["step: when only a finite recurring event matches, backward wrap goes to the last valid occurrence"] = function()
  local m = model.new()
  local function step(ev, from, dir)
    return date.format(search.step(m, { ev }, date.parse_iso(from), dir))
  end
  local ev = H.event({ id = "R", title = "Weeklyneedle", start = "2026-11-04", rrule = "FREQ=WEEKLY;COUNT=4" })
  eq(step(ev, "2026-11-04", -1), "2026-11-25") -- wrap: last occurrence
  eq(step(ev, "2026-11-25", -1), "2026-11-18")
  eq(step(ev, "2026-11-25", 1), "2026-11-04") -- forward wrap
  ev.exdate = { "2026-11-04", "2026-11-25" } -- excluded occurrences are not wrap targets either
  eq(step(ev, "2026-11-11", -1), "2026-11-18")
  eq(step(ev, "2026-11-18", 1), "2026-11-11")
  ev.exdate, ev.rrule = nil, "FREQ=WEEKLY;UNTIL=20261120"
  eq(step(ev, "2026-11-04", -1), "2026-11-18")
  ev.rrule = "FREQ=WEEKLY" -- endless recurrence: backward wrap goes to the start date
  eq(step(ev, "2026-11-04", -1), "2026-11-04")
end

T["first_day/step: a recurring event with no occurrence has no date (not its start date)"] = function()
  local m = model.new()
  -- start 11-10 is off the rule and UNTIL ends before the first occurrence 11-25
  local ev = H.event({ id = "E", title = "Emptyneedle", start = "2026-11-10", rrule = "FREQ=MONTHLY;BYMONTHDAY=25;UNTIL=20261124" })
  eq(search.first_day(m, ev), nil)
  eq(search.step(m, { ev }, date.parse_iso("2026-11-01"), 1), nil)
  eq(search.step(m, { ev }, date.parse_iso("2026-12-01"), -1), nil)
end

T["step: weekend-skipping recurring events skip hidden weekend occurrences"] = function()
  local m = model.new()
  local function step(ev, from, dir)
    return date.format(search.step(m, { ev }, date.parse_iso(from), dir))
  end
  -- Daily from Friday 2026-12-04, 4 times: 12/04 Fri, 12/05 Sat, 12/06 Sun, 12/07 Mon
  local ev = H.event({ id = "W", title = "Weekendneedle", start = "2026-12-04", rrule = "FREQ=DAILY;COUNT=4", skip_weekend = true })
  eq(step(ev, "2026-12-03", 1), "2026-12-04")
  eq(step(ev, "2026-12-04", 1), "2026-12-07")
  eq(step(ev, "2026-12-07", -1), "2026-12-04")
  eq(step(ev, "2026-12-07", 1), "2026-12-04") -- forward wrap
  eq(step(ev, "2026-12-04", -1), "2026-12-07") -- backward wrap: last shown occurrence
  ev.start = "2026-12-05" -- if the first occurrence is on a weekend, the first shown occurrence
  eq(date.format(search.first_day(m, ev)), "2026-12-07")
  ev.start, ev.skip_weekend = "2026-12-04", nil -- control: shown on weekends too
  eq(step(ev, "2026-12-04", 1), "2026-12-05")
end

T["step: recurring occurrences go to the date in the display time zone"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  local function step(ev, from, dir)
    return date.format(search.step(m, { ev }, date.parse_iso(from), dir))
  end
  -- UTC 12/03 18:30, 12/04 18:30 → Seoul 12/04 03:30, 12/05 03:30
  local ev = H.event({ id = "U", title = "Utcneedle", start = "2026-12-03T18:30", ["end"] = "2026-12-03T19:00", tz = "UTC", rrule = "FREQ=DAILY;COUNT=2" })
  eq(step(ev, "2026-12-02", 1), "2026-12-04")
  eq(step(ev, "2026-12-04", 1), "2026-12-05")
  eq(step(ev, "2026-12-05", -1), "2026-12-04")
  eq(step(ev, "2026-12-05", 1), "2026-12-04") -- forward wrap
  eq(step(ev, "2026-12-04", -1), "2026-12-05") -- backward wrap: last occurrence
  eq(date.format(search.first_day(m, ev)), "2026-12-04")
  ev.tz = "Asia/Seoul" -- control: the event and display time zone are the same
  eq(step(ev, "2026-12-02", 1), "2026-12-03")
  eq(step(ev, "2026-12-03", 1), "2026-12-04")
end

T["step: finds distant occurrences"] = function()
  local m = model.new()
  local function step(ev, from, dir)
    return date.format(search.step(m, { ev }, date.parse_iso(from), dir))
  end
  local ev = H.event({ id = "Y", title = "Yearneedle", start = "2026-12-04", rrule = "FREQ=YEARLY" })
  eq(step(ev, "2026-12-04", 1), "2027-12-04")
  eq(step(ev, "2027-12-04", -1), "2026-12-04")
  ev.rrule = "FREQ=YEARLY;INTERVAL=10" -- 3653 days later
  eq(step(ev, "2026-12-04", 1), "2036-12-04")
  eq(step(ev, "2036-12-04", -1), "2026-12-04")
  ev.rrule = "FREQ=YEARLY;INTERVAL=11" -- 4018 days later: beyond 10 years too
  eq(step(ev, "2026-12-04", 1), "2037-12-04")
  eq(step(ev, "2037-12-04", -1), "2026-12-04")
  ev.rrule = "FREQ=YEARLY;INTERVAL=100;BYMONTH=2;BYMONTHDAY=29" -- leap day only every 400 years (2400 after 2000)
  ev.start = "2000-02-29"
  eq(step(ev, "2000-02-29", 1), "2400-02-29")
  eq(step(ev, "2400-02-29", -1), "2000-02-29")
  ev.rrule = "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30" -- never occurs: no date even after searching the whole cycle
  eq(search.step(m, { ev }, date.parse_iso("2000-01-01"), 1), nil)
end

T["step: next occurrence of a 12-year recurrence (FB-20261215-02)"] = function()
  local m = model.new()
  local function step(ev, from, dir)
    return date.format(search.step(m, { ev }, date.parse_iso(from), dir))
  end
  local ev = H.event({ id = "cycle-audit", title = "CycleAudit", start = "2026-12-16", rrule = "FREQ=YEARLY;INTERVAL=12;COUNT=2" })
  eq(step(ev, "2026-12-15", 1), "2026-12-16")
  eq(step(ev, "2026-12-16", 1), "2038-12-16")
  eq(step(ev, "2038-12-16", 1), "2026-12-16") -- wrap after the last occurrence
  eq(step(ev, "2038-12-16", -1), "2026-12-16")
  eq(step(ev, "2026-12-16", -1), "2038-12-16") -- backward wrap: last occurrence
  ev.rrule = "FREQ=YEARLY;INTERVAL=12;UNTIL=20381231"
  eq(step(ev, "2026-12-16", 1), "2038-12-16")
  ev.rrule = "FREQ=YEARLY;INTERVAL=2;COUNT=2"
  eq(step(ev, "2026-12-16", 1), "2028-12-16")
end

-- ===== Session =====
local child = MiniTest.new_child_neovim()

local function start(preload, recurring)
  local dir = H.tmpdir()
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = preload or {} }))
  H.write(dir .. "/default/2027.json", vim.json.encode({ version = 1, year = 2027, events = { { id = "Z", title = "회의 먼 미래", start = "2027-06-15", updated = "x" } } }))
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = recurring or { { id = "R", title = "주간 회의", start = "2026-11-04", rrule = "FREQ=WEEKLY;COUNT=4", updated = "x" } } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
    vim.o.ignorecase, vim.o.smartcase = true, true
    vim.ui.input = function(o, cb) cb(_G.input) end
  ]], dir))
  return dir
end

local function cur()
  return child.lua_get([[require("calendric").session.cursor.date]])
end

T["/ N: wraps to the last sparse occurrence of an UNTIL recurrence"] = function()
  start(nil, { { id = "R", title = "CycleAudit", start = "2026-12-16", rrule = "FREQ=YEARLY;INTERVAL=12;UNTIL=20601231", updated = "x" } })
  child.lua([[_G.input = "CycleAudit"]])
  child.type_keys("/")
  eq(cur(), "2026-12-16")
  child.type_keys("N")
  eq(cur(), "2050-12-16")
  child.stop()
end

T["/ N: wraps to the last local occurrence of a UTC UNTIL recurrence"] = function()
  start({ { id = "A", title = "Midnight", start = "2026-12-16", updated = "x" } }, {
    { id = "R", title = "Midnight", start = "2026-12-17T00:00", tz = "Asia/Seoul",
      rrule = "FREQ=DAILY;UNTIL=20261216T160000Z", updated = "x" },
  })
  child.lua([[_G.input = "Midnight"]])
  child.type_keys("/")
  eq(cur(), "2026-12-16")
  child.type_keys("N")
  eq(cur(), "2026-12-17")
  child.stop()
end

local function search_marks()
  local ns = child.api.nvim_create_namespace("calendric")
  local n = 0
  for _, m in ipairs(child.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    if m[4].hl_group == "CalendricSearch" then
      n = n + 1
    end
  end
  return n
end

T["/ n N: moves to matching event dates (including off-screen years, wrap around)"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-10", updated = "x" } })
  child.lua([[_G.input = "회의"]])
  child.type_keys("/")
  eq(cur(), "2026-11-25") -- next (last) occurrence of the recurring event
  child.type_keys("n")
  eq(cur(), "2027-06-15")
  eq(child.lua_get([[require("calendric").session.loaded[2027] == true]]), true) -- off-screen year loaded
  child.type_keys("n") -- wrap: first
  eq(cur(), "2026-11-04")
  child.type_keys("N") -- wrap: last
  eq(cur(), "2027-06-15")
  child.type_keys("N", "N", "N", "N") -- 11/25 11/18 11/11 11/10
  eq(cur(), "2026-11-10")
  child.type_keys("N")
  eq(cur(), "2026-11-04")
  child.type_keys("?") -- backward search: already before the first, so wrap around
  eq(cur(), "2027-06-15")
  child.type_keys("n") -- n after ? keeps the backward direction
  eq(cur(), "2026-11-25")
  child.stop()
end

T["/ N: when only a recurring event matches, wrap backward from the first to the last occurrence"] = function()
  start()
  child.cmd("Calendric goto 2026-11-25")
  child.lua([[_G.input = "주간"]])
  child.type_keys("/")
  eq(cur(), "2026-11-04") -- wrap: first occurrence
  child.type_keys("N")
  eq(cur(), "2026-11-25")
  child.type_keys("N")
  eq(cur(), "2026-11-18")
  child.type_keys("N")
  eq(cur(), "2026-11-11")
  child.type_keys("N")
  eq(cur(), "2026-11-04")
  child.stop()
end

T["no match: does not move, shows a message"] = function()
  start()
  child.lua([[_G.input = "zzzz"]])
  child.type_keys("/")
  eq(cur(), "2026-11-24")
  assert(child.lua_get("_G.last_msg"):find("not found", 1, true))
  child.stop()
end

T["match highlight (CalendricSearch) and clearing with :nohlsearch"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-24", updated = "x" } })
  eq(search_marks(), 0)
  child.lua([[_G.input = "회의"]])
  child.type_keys("/")
  assert(search_marks() >= 2) -- lunch meeting + recurring occurrences
  child.type_keys(":nohlsearch<CR>")
  child.lua([[vim.wait(100)]])
  eq(search_marks(), 0)
  child.stop()
end

T["cleared highlight stays off after a search in another buffer; a new calendar search shows it again"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-24", updated = "x" } })
  child.lua([[_G.input = "회의"]])
  child.type_keys("/")
  assert(search_marks() >= 2)
  child.type_keys(":nohlsearch<CR>")
  child.lua([[vim.wait(100)]])
  eq(search_marks(), 0)
  local cal = child.api.nvim_get_current_win()
  child.cmd("vnew")
  child.api.nvim_buf_set_lines(0, 0, -1, false, { "start", "TextNeedle" })
  child.type_keys("/TextNeedle<CR>")
  eq(child.v.hlsearch, 1)
  child.cmd("close")
  child.api.nvim_set_current_win(cal)
  child.lua([[require("calendric.render").draw(require("calendric").session)]])
  eq(search_marks(), 0)
  child.type_keys("gw")
  eq(search_marks(), 0)
  child.type_keys("gm")
  child.type_keys("/")
  assert(search_marks() >= 1) -- the next match (2027-06-15) is highlighted again
  child.stop()
end

T["match highlight follows 'ignorecase' changed during a search (n redraws it)"] = function()
  start({ { id = "A", title = "Alpha", start = "2026-11-25", updated = "x" }, { id = "B", title = "alpha", start = "2026-11-26", updated = "x" } })
  child.lua([[vim.o.ignorecase, vim.o.smartcase = false, false]])
  child.lua([[_G.input = "Alpha"]])
  child.type_keys("/")
  eq(cur(), "2026-11-25")
  eq(search_marks(), 1) -- case-sensitive: Alpha only
  child.lua([[vim.o.ignorecase = true]])
  child.type_keys("n")
  eq(cur(), "2026-11-26")
  eq(search_marks(), 2) -- the event n arrived at is highlighted too
  child.stop()
end

T[":Calendric search → quickfix"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-10", updated = "x" } })
  child.cmd("Calendric search 회의")
  local qf = child.fn.getqflist()
  eq(#qf, 3) -- lunch meeting, weekly meeting (one master entry), far future
  assert(qf[1].text:find("2026-11-04", 1, true) and qf[1].text:find("주간 회의", 1, true))
  assert(qf[2].text:find("2026-11-10", 1, true))
  assert(qf[3].text:find("2027-06-15", 1, true))
  eq(child.fn.getqflist({ title = 1 }).title, "Calendric: 회의")
  -- n works with the same search
  child.cmd("wincmd p")
  child.type_keys("n")
  eq(cur(), "2026-11-25")
  child.stop()
end

T["<CR> in quickfix: focuses the calendar and moves to the entry's date"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-10", updated = "x" } })
  child.cmd("Calendric search 회의")
  child.cmd("2") -- second entry (2026-11-10)
  child.type_keys("<CR>")
  eq(cur(), "2026-11-10")
  eq(child.lua_get("vim.api.nvim_get_current_win() == require('calendric').session.win"), true)
  child.cmd("copen")
  child.cmd("3")
  child.type_keys("<CR>")
  eq(cur(), "2027-06-15")
  child.stop()
end

T["<CR> in quickfix: an event of a calendar hidden after building the list does not move and notifies"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-10", updated = "x" } })
  child.cmd("Calendric search 회의")
  local qf_win = child.api.nvim_get_current_win()
  child.lua([[local s = require("calendric").session; s.store:set_hidden("default", true); s.model.cache = {}]])
  child.cmd("2")
  child.type_keys("<CR>")
  eq(cur(), "2026-11-24")
  eq(child.api.nvim_get_current_win(), qf_win)
  assert(child.lua_get("_G.last_msg"):find("hidden", 1, true))
  -- Searching again while hidden finds 0 (only a message); after showing again it moves
  child.cmd("Calendric search 회의")
  assert(child.lua_get("_G.last_msg"):find("pattern not found", 1, true))
  child.lua([[local s = require("calendric").session; s.store:set_hidden("default", false); s.model.cache = {}]])
  child.cmd("Calendric search 회의")
  child.cmd("2")
  child.type_keys("<CR>")
  eq(cur(), "2026-11-10")
  child.stop()
end

T["<CR> in quickfix: an event moved or deleted after building the list goes to its current date or notifies"] = function()
  start({ { id = "B", title = "점심 회의", start = "2026-11-10", updated = "x" } })
  child.cmd("Calendric search 회의")
  local qf_win = child.api.nvim_get_current_win()
  child.lua([[local s = require("calendric").session
    local ev = vim.deepcopy(s.store:get("B")); ev.start = "2026-11-11"; assert(s.store:update(ev))]])
  child.cmd("2")
  child.type_keys("<CR>")
  eq(cur(), "2026-11-11")
  child.cmd("copen")
  child.lua([[assert(require("calendric").session.store:remove("B"))]])
  child.cmd("2")
  child.type_keys("<CR>")
  eq(cur(), "2026-11-11")
  eq(child.api.nvim_get_current_win(), qf_win)
  assert(child.lua_get("_G.last_msg"):find("no longer exists", 1, true))
  child.stop()
end

T["quickfix: recurring events show the date of the first non-excluded occurrence and move to it"] = function()
  for _, c in ipairs({ { { "2026-12-03" }, "2026-12-10" }, { nil, "2026-12-03" } }) do
    local dir = start()
    H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = {
      { id = "R", title = "Review", start = "2026-12-03", all_day = true, rrule = "FREQ=WEEKLY;COUNT=3", exdate = c[1], updated = "x" },
    } }))
    child.cmd("Calendric reload")
    child.cmd("Calendric search Review")
    local qf = child.fn.getqflist()
    eq(#qf, 1)
    assert(qf[1].text:find(c[2], 1, true), qf[1].text)
    child.type_keys("<CR>")
    eq(cur(), c[2])
    eq(child.lua_get([[require("calendric").session.model:events_on(require("calendric.date").parse_iso(...))[1].title]], { c[2] }), "Review")
    child.stop()
  end
end

T["n / N take a count"] = function()
  start({
    { id = "a", title = "Meet", start = "2026-12-23", updated = "x" },
    { id = "b", title = "Meet", start = "2026-12-24", updated = "x" },
    { id = "c", title = "Meet", start = "2026-12-25", updated = "x" },
  }, {})
  child.lua([[_G.input = "Meet"]])
  child.type_keys("/")
  eq(cur(), "2026-12-23")
  child.type_keys("2n")
  eq(cur(), "2026-12-25")
  child.type_keys("2N")
  eq(cur(), "2026-12-23")
  child.type_keys("4n") -- wraps around
  eq(cur(), "2026-12-24")
  child.type_keys("n")
  eq(cur(), "2026-12-25")
  child.stop()
end

T["n: a count past the year 9999 wraps around to the first occurrence"] = function()
  start(nil, { { id = "R", title = "Yearly", start = "2026-12-23", rrule = "FREQ=YEARLY;INTERVAL=1000", updated = "x" } })
  child.lua([[_G.input = "Yearly"]])
  child.type_keys("/")
  eq(cur(), "2026-12-23")
  child.type_keys("7n")
  eq(cur(), "9026-12-23")
  child.type_keys("n")
  eq(cur(), "2026-12-23")
  child.stop()
end

return T
