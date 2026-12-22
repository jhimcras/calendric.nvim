local eq = MiniTest.expect.equality
local H = require("helpers")
local editor = require("calendric.editor")

local T = MiniTest.new_set()

local function roundtrip(ev)
  local f = assert(editor.parse(editor.serialize(ev)))
  return editor.apply(ev, f, "Asia/Seoul")
end

T["round trip: all-day event"] = function()
  local ev = H.event({ title = "Sprint 42 뮌가 이슈", start = "2026-11-02", ["end"] = "2026-11-05", color = "red", tags = { "work", "jira" }, desc = "첫 줄\n둘째 줄", calendar = "default" })
  eq(roundtrip(ev), ev)
end

T["round trip: timed event (with/without end time)"] = function()
  local ev = H.event({ start = "2026-11-02T13:00", ["end"] = "2026-11-02T14:00", all_day = false, tz = "Asia/Seoul", calendar = "default" })
  eq(roundtrip(ev), ev)
  eq(editor.serialize(ev)[4], "time:  13:00-14:00")
  local pt = H.event({ start = "2026-11-02T13:00", all_day = false, tz = "Asia/Seoul", calendar = "default" })
  eq(roundtrip(pt), pt)
  eq(editor.serialize(pt)[4], "time:  13:00")
end

T["editing another field preserves a multiline title"] = function()
  local ev = H.event({ title = "A\nB", start = "2026-11-02" })
  local lines = editor.serialize(ev)
  eq(lines[1], "title: A B")
  lines[4] = "location: Room 410"
  local got = editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul")
  eq({ got.title, got.location }, { "A\nB", "Room 410" })
  lines[1] = "title: New title"
  eq(editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul").title, "New title")
end

T["editing another field preserves surrounding title whitespace"] = function()
  local ev = H.event({ title = " Alpha ", start = "2026-11-02" })
  local lines = editor.serialize(ev)
  lines[4] = "location: Room 410"
  local got = editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul")
  eq({ got.title, got.location }, { " Alpha ", "Room 410" })
end

T["location: round trip verbatim (` # `, commas, backslashes), empty means none, line breaks shown on one line"] = function()
  for _, loc in ipairs({ "3층 회의실", "Room # 2, Bldg A", "C:\\share\\a" }) do
    local ev = H.event({ start = "2026-11-02T13:00", ["end"] = "2026-11-02T14:00", all_day = false, tz = "Asia/Seoul", location = loc, calendar = "default" })
    eq(editor.serialize(ev)[5], "location: " .. loc)
    eq(roundtrip(ev), ev)
  end
  local ev = H.event({ start = "2026-11-02", calendar = "default" })
  eq(editor.serialize(ev)[4], "location: ")
  eq(roundtrip(ev), ev)
  eq(assert(editor.parse({ "title: a", "start: 2026-11-02", "location:   " })).location, nil)
  -- Clearing the line removes the location
  local with = H.event({ start = "2026-11-02", location = "x", calendar = "default" })
  local lines = editor.serialize(with)
  lines[4] = "location: "
  eq(editor.apply(with, assert(editor.parse(lines)), "Asia/Seoul").location, nil)
  -- An externally written location with line breaks is one line in the edit buffer
  eq(editor.serialize(H.event({ start = "2026-11-02", location = "A\nB" }))[4], "location: A B")
  -- Editing another field keeps the line breaks; editing the location line itself replaces it
  local ml = H.event({ start = "2026-11-02", location = "Building A\nRoom 410", calendar = "default" })
  local ml_lines = editor.serialize(ml)
  ml_lines[1] = "title: Site visit revised"
  local got = editor.apply(ml, assert(editor.parse(ml_lines)), "Asia/Seoul")
  eq({ got.title, got.location }, { "Site visit revised", "Building A\nRoom 410" })
  ml_lines[4] = "location: Building B Room 410"
  eq(editor.apply(ml, assert(editor.parse(ml_lines)), "Asia/Seoul").location, "Building B Room 410")
end

T["round trip: calendar names with non-ASCII, spaces, dots"] = function()
  for _, cal in ipairs({ "개인", "my cal", "work.old" }) do
    local ev = H.event({ start = "2026-11-02", calendar = cal })
    eq(roundtrip(ev), ev)
  end
end

T["calendar names that are unsafe as paths are rejected"] = function()
  for _, cal in ipairs({ "a/b", "a\\b", "..", "a..b", ".git", "a\1b", "a\0b" }) do
    local f, err = editor.parse({ "title: a", "start: 2026-11-02", "calendar: " .. cal })
    eq({ f, err }, { nil, "invalid calendar: " .. cal })
  end
end

T["all-day/timed distinction and tz"] = function()
  local f = assert(editor.parse({ "title: a", "start: 2026-11-02", "time: 9:05" }))
  eq({ f.all_day, f.start }, { false, "2026-11-02T09:05" })
  eq(editor.apply({}, f, "Asia/Seoul").tz, "Asia/Seoul")
  local g = assert(editor.parse({ "title: a", "start: 2026-11-02", "time:  # all-day" }))
  eq(g.all_day, true)
  eq(editor.apply({ tz = "UTC" }, g, "Asia/Seoul").tz, nil)
end

T["existing timed events keep their tz (including floating), all-day → timed uses the local tz"] = function()
  local fl = H.event({ start = "2026-12-10T10:00", ["end"] = "2026-12-10T11:00", all_day = false, title = "TitleProbe" })
  local f = assert(editor.parse(editor.serialize(fl)))
  f.title = "TitleProbe Renamed"
  local ev = editor.apply(fl, f, "Asia/Seoul")
  eq({ ev.title, ev.tz, ev.start }, { "TitleProbe Renamed", nil, "2026-12-10T10:00" })
  local sz = H.event({ start = "2026-12-10T10:00", all_day = false, tz = "Asia/Seoul" })
  eq(editor.apply(sz, assert(editor.parse(editor.serialize(sz))), "UTC").tz, "Asia/Seoul")
  local ad = H.event({ start = "2026-12-10" })
  local g = assert(editor.parse({ "title: a", "start: 2026-12-10", "time: 9:00" }))
  eq(editor.apply(ad, g, "Asia/Seoul").tz, "Asia/Seoul")
end

T["comments and # in titles"] = function()
  local f = assert(editor.parse({ "title: fix #12", "start: 2026-11-02   # start", "color: red # c" }))
  eq({ f.title, f.start, f.color }, { "fix #12", "2026-11-02", "red" })
end

T["# in tags is kept; only a whitespace-delimited # starts a comment"] = function()
  local f = assert(editor.parse({ "title: a", "start: 2026-11-02", "tags: #urgent, c#, work" }))
  eq(f.tags, { "#urgent", "c#", "work" })
  local g = assert(editor.parse({ "title: a", "start: 2026-11-02", "tags: a, b # note", "color: red#" }))
  eq({ g.tags, g.color }, { { "a", "b" }, "red#" })
  local ev = H.event({ tags = { "#urgent", "c#", "room # 3", "x" }, calendar = "default" })
  eq(roundtrip(ev), ev)
end

T["editing another field preserves whitespace around a location and tags"] = function()
  local ev = H.event({ start = "2026-11-02", location = " Room 204 ", tags = { " Sales EMEA ", "work", "\tx, y ", "work " }, calendar = "default" })
  local lines = editor.serialize(ev)
  lines[1] = "title: Beta"
  local want = vim.deepcopy(ev)
  want.title = "Beta"
  eq(editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul"), want)
  -- Edited values are trimmed as usual; the other tags keep their whitespace
  lines[4] = "location:  Room 205 "
  lines[6] = "tags:  Sales EMEA,  new , x\\, y"
  local got = editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul")
  eq({ got.location, got.tags }, { "Room 205", { " Sales EMEA ", "new", "\tx, y " } })
  -- Clearing the lines removes the values
  lines[4], lines[6] = "location: ", "tags: "
  got = editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul")
  eq({ got.location, got.tags }, { nil, nil })
end

T["tags: a comma or backslash inside a tag survives the edit buffer"] = function()
  local ev = H.event({ tags = { "Sales, EMEA", "review", "a\\b", "x\\" }, calendar = "default" })
  eq(roundtrip(ev), ev)
  local f = assert(editor.parse({ "title: a", "start: 2026-11-02", "tags: Sales\\, EMEA, C:\\path, b" }))
  eq(f.tags, { "Sales, EMEA", "C:\\path", "b" })
end

T["calendar: a name with ' # ' is kept verbatim"] = function()
  local ev = H.event({ calendar = "Team # Ops" })
  eq(assert(editor.parse(editor.serialize(ev))).calendar, "Team # Ops")
  eq(roundtrip(ev), ev)
end

T["rrule: UNTIL before the start date is refused"] = function()
  local f, err = editor.parse({ "title: a", "start: 2026-12-09", "rrule: FREQ=WEEKLY;UNTIL=20200101" })
  eq(f, nil)
  assert(err:find("UNTIL", 1, true), err)
  eq(select(1, editor.parse({ "title: a", "start: 2026-12-09", "rrule: FREQ=DAILY;UNTIL=20261201" })), nil)
  eq(assert(editor.parse({ "title: a", "start: 2026-12-09", "rrule: FREQ=DAILY;UNTIL=20261209" })).rrule, "FREQ=DAILY;UNTIL=20261209")
  -- A UTC UNTIL may fall on the previous UTC date for a zone ahead of UTC (Seoul 08:00 = 23:00Z the day before)
  assert(editor.parse({ "title: a", "start: 2026-12-09", "time: 08:00", "rrule: FREQ=DAILY;UNTIL=20261208T235959Z" }))
end

T["errors: missing required fields, invalid values"] = function()
  local function bad(lines, pat)
    local f, err = editor.parse(lines)
    eq(f, nil)
    assert(err:find(pat, 1, true), err)
  end
  bad({ "start: 2026-11-02" }, "title is required")
  bad({ "title: a" }, "start is required")
  bad({ "title: a", "start: 2026-02-30" }, "invalid start date")
  bad({ "title: a", "start: 2026-11-02", "end: 2026-13-01" }, "invalid end date")
  bad({ "title: a", "start: 2026-11-05", "end: 2026-11-02" }, "before start")
  bad({ "title: a", "start: 2026-11-02", "time: 25:00" }, "invalid time")
  bad({ "title: a", "start: 2026-11-02", "time: 14:00-13:00" }, "before start")
  bad({ "title: a", "start: 2026-11-02", "foo: 1" }, "invalid line")
end

T["edit float: :w saves, q cancels"] = function()
  local dir = H.tmpdir()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir))
  child.type_keys("a")
  eq(child.bo.filetype, "calendric-edit")
  eq(child.api.nvim_buf_get_lines(0, 0, 3, false)[2], "start: 2026-11-24")
  -- Invalid input: not saved, buffer kept
  child.cmd("write")
  eq(child.bo.filetype, "calendric-edit")
  assert(child.lua_get("_G.last_msg"):find("title is required", 1, true))
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: 회의" })
  child.cmd("write")
  eq(child.bo.filetype, "calendric")
  eq(child.lua_get([[vim.tbl_count(require("calendric").session.model.events)]]), 1)
  assert(H.read(dir .. "/default/2026.json"):find("회의", 1, true))
  -- Cancel with q
  child.type_keys("a", "q")
  eq(child.bo.filetype, "calendric")
  eq(child.lua_get([[vim.tbl_count(require("calendric").session.model.events)]]), 1)
  -- Edit
  child.type_keys("i")
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: 회의2" })
  child.cmd("write")
  eq(child.lua_get([[vim.tbl_values(require("calendric").session.model.events)[1].title]]), "회의2")
  -- Location: set on the location line, saved to the file
  child.type_keys("i")
  eq(child.api.nvim_buf_get_lines(0, 3, 4, false)[1], "location: ")
  child.api.nvim_buf_set_lines(0, 3, 4, false, { "location: 3층 # 301호" })
  child.cmd("write")
  eq(vim.json.decode(H.read(dir .. "/default/2026.json")).events[1].location, "3층 # 301호")
  child.stop()
end

T["edit float: a validation error is a plain message without hit-enter, the float stays"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], H.tmpdir()))
  child.type_keys("a")
  pcall(child.type_keys, ":w<CR>") -- the error message itself sets v:errmsg
  eq(child.api.nvim_get_mode(), { mode = "n", blocking = false })
  eq(child.bo.filetype, "calendric-edit")
  local msgs = child.cmd_capture("messages")
  assert(msgs:find("title is required", 1, true), msgs)
  eq(msgs:find("BufWriteCmd", 1, true), nil)
  child.stop()
end

T["edit float: ZZ / :wq / :x close only the float, the calendar and split windows stay"] = function()
  local dir = H.tmpdir()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("vsplit")
    vim.cmd("Calendric")
  ]], dir))
  for i, keys in ipairs({ "ZZ", ":wq<CR>", ":x<CR>" }) do
    child.type_keys("a")
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: t" .. i })
    child.type_keys(keys)
    eq(#child.api.nvim_list_wins(), 2)
    eq(child.bo.filetype, "calendric")
    eq(child.lua_get([[vim.tbl_count(require("calendric").session.model.events)]]), i)
  end
  child.stop()
end

T["cursorline is kept after editing ends (save/cancel)"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.go.cursorline = true
  ]], H.tmpdir()))
  for _, how in ipairs({ "write", "q" }) do
    child.lua(string.format([[
      local s = require("calendric").session
      local b, w = require("calendric.editor").open(s, nil)
      _G.float_cl = vim.wo[w].cursorline
      vim.api.nvim_buf_set_lines(b, 0, -1, false, { "title: x", "start: 2026-11-02" })
      if %q == "write" then vim.cmd("write") else vim.api.nvim_feedkeys("q", "x", false) end
    ]], how))
    eq(child.lua_get([[vim.wo[require("calendric").session.win].cursorline]]), false)
    eq(child.lua_get([[vim.api.nvim_get_current_win() == require("calendric").session.win]]), true)
    eq(child.lua_get("_G.float_cl"), false)
  end
  child.stop()
end

T["new event: on a week/day view time slot, the cursor time is prefilled as the start time"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], H.tmpdir()))
  local function open_lines(view, slot)
    return child.lua(string.format([[
      local s = require("calendric").session
      s.view, s.cursor.date, s.cursor.slot = %q, "2026-11-04", %s
      local b, w = require("calendric.editor").open(s, nil)
      local lines = vim.api.nvim_buf_get_lines(b, 0, 4, false)
      vim.api.nvim_win_close(w, true)
      return lines
    ]], view, slot or "nil"))
  end
  eq(open_lines("week", 810), { "title: ", "start: 2026-11-04", "end:   2026-11-04", "time:  13:30" })
  eq(open_lines("day", 540), { "title: ", "start: 2026-11-04", "end:   2026-11-04", "time:  09:00" })
  -- Positions without time info (all-day area slot=nil) and the month view stay all-day events
  eq(open_lines("week", nil)[4], "location: ")
  eq(open_lines("month", 810)[4], "location: ")
  child.stop()
end

T["even if external settings turn on cursorline at WinEnter/InsertLeave, the calendar and edit windows keep it off"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    vim.api.nvim_create_autocmd({ "InsertLeave", "WinEnter" }, { callback = function() vim.wo.cursorline = true end })
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.cmd("split | wincmd p")
    vim.api.nvim_exec_autocmds("InsertLeave", { buffer = 0 })
    local s = require("calendric").session
    _G.cal = { vim.wo[s.win].cursorline }
    local b, w = require("calendric.editor").open(s, nil)
    vim.api.nvim_exec_autocmds("InsertLeave", { buffer = 0 })
    _G.float_cl = vim.wo[w].cursorline
    vim.api.nvim_feedkeys("q", "x", false)
    _G.cal[2] = vim.wo[s.win].cursorline
  ]], H.tmpdir()))
  eq(child.lua_get("_G.cal"), { false, false })
  eq(child.lua_get("_G.float_cl"), false)
  child.stop()
end

T["the edit float is placed inside the split window where calendric is open"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  for _, split in ipairs({ "vert", "" }) do
    child.lua(string.format([[
      require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
      vim.cmd("only")
      vim.cmd("%s Calendric")
      local s = require("calendric").session
      local b, w = require("calendric.editor").open(s, nil)
      local p, c = vim.fn.win_screenpos(s.win), vim.fn.win_screenpos(w)
      local sh, sw = vim.api.nvim_win_get_height(s.win), vim.api.nvim_win_get_width(s.win)
      local fh, fw = vim.api.nvim_win_get_height(w), vim.api.nvim_win_get_width(w)
      -- outer rectangle including the border
      _G.inside = c[1] - 1 >= p[1] and c[2] - 1 >= p[2] and c[1] + fh <= p[1] + sh - 1 + 1 and c[2] + fw <= p[2] + sw - 1 + 1
      vim.api.nvim_feedkeys("q", "x", false)
      vim.cmd("only")
    ]], H.tmpdir(), split))
    eq(child.lua_get("_G.inside"), true)
  end
  child.stop()
end

T["<CR> on the color line of the edit float: enter the value via the color preview picker"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    local s = require("calendric").session
    _G.eb, _G.ew = require("calendric.editor").open(s, nil)
    vim.api.nvim_win_set_cursor(_G.ew, { 5, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    local pw = vim.api.nvim_get_current_win()
    local pb = vim.api.nvim_win_get_buf(pw)
    _G.picker = pw ~= _G.ew
    _G.marks = #vim.api.nvim_buf_get_extmarks(pb, -1, 0, -1, {})
    vim.api.nvim_win_set_cursor(pw, { 2, 0 })
    _G.name = vim.api.nvim_buf_get_lines(pb, 1, 2, false)[1]:match("%%S+")
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  ]], H.tmpdir()))
  eq(child.lua_get("_G.picker"), true)
  eq(child.lua_get("_G.marks") > 0, true)
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.ew"), true)
  eq(child.lua_get("vim.api.nvim_buf_get_lines(_G.eb, 4, 5, false)[1]"), "color: " .. child.lua_get("_G.name"))
  child.stop()
end

T["skip_weekend: round trip, no/false, invalid values"] = function()
  local ev = H.event({ start = "2026-11-02", skip_weekend = true, calendar = "default" })
  eq(roundtrip(ev), ev)
  local f = assert(editor.parse({ "title: a", "start: 2026-11-02", "skip_weekend: no" }))
  eq(f.skip_weekend, nil)
  eq(assert(editor.parse({ "title: a", "start: 2026-11-02", "skip_weekend: yes # skip weekends" })).skip_weekend, true)
  eq(editor.parse({ "title: a", "start: 2026-11-02", "skip_weekend: maybe" }), nil)
end

T["skip_weekend: weekend+holiday / weekend / no skip round trip and compatibility"] = function()
  local ev = H.event({ start = "2026-11-02", skip_weekend = "weekend+holiday", calendar = "default" })
  eq(roundtrip(ev), ev)
  local function parse(v)
    return assert(editor.parse({ "title: a", "start: 2026-11-02", "skip_weekend: " .. v })).skip_weekend
  end
  eq(parse("weekend"), true)
  eq(parse("weekend+holiday"), "weekend+holiday")
  eq(parse("no skip"), nil)
  eq(parse(""), nil)
end

T["<CR> on the skip_weekend line: a picker opens and the chosen value goes into the line"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    local s = require("calendric").session
    _G.eb, _G.ew = require("calendric.editor").open(s, nil)
    vim.api.nvim_win_set_cursor(_G.ew, { 9, 0 })
    _G.line = vim.api.nvim_buf_get_lines(_G.eb, 8, 9, false)[1]
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    local pw = vim.api.nvim_get_current_win()
    _G.picker = pw ~= _G.ew
    vim.api.nvim_win_set_cursor(pw, { 2, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  ]], H.tmpdir()))
  eq(child.lua_get("_G.line"), "skip_weekend: ")
  eq(child.lua_get("_G.picker"), true)
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.ew"), true)
  eq(child.lua_get("vim.api.nvim_buf_get_lines(_G.eb, 8, 9, false)[1]"), "skip_weekend: weekend+holiday")
  child.stop()
end

T["<CR> on the todo line: a picker opens and the chosen value goes into the line"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    local s = require("calendric").session
    _G.eb, _G.ew = require("calendric.editor").open(s, nil)
    vim.api.nvim_win_set_cursor(_G.ew, { 10, 0 })
    _G.line = vim.api.nvim_buf_get_lines(_G.eb, 9, 10, false)[1]
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    local pw = vim.api.nvim_get_current_win()
    _G.picker = pw ~= _G.ew
    _G.initial = vim.api.nvim_win_get_cursor(pw)[1]
    vim.api.nvim_win_set_cursor(pw, { 1, 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  ]], H.tmpdir()))
  eq(child.lua_get("_G.line"), "todo:  ")
  eq({ child.lua_get("_G.picker"), child.lua_get("_G.initial") }, { true, 3 })
  eq(child.lua_get("vim.api.nvim_get_current_win() == _G.ew"), true)
  eq(child.lua_get("vim.api.nvim_buf_get_lines(_G.eb, 9, 10, false)[1]"), "todo:  open")
  child.stop()
end

T["exdate: round trip for regular events, sorted/deduplicated, invalid values, refused and preserved for recurring events"] = function()
  local ev = H.event({ start = "2026-11-02", ["end"] = "2026-11-08", exdate = { "2026-11-04", "2026-11-06" }, calendar = "default" })
  eq(roundtrip(ev), ev)
  local f = assert(editor.parse({ "title: a", "start: 2026-11-02", "exdate: 2026-11-06, 2026-11-04,2026-11-06" }))
  eq(f.exdate, { "2026-11-04", "2026-11-06" })
  eq(editor.parse({ "title: a", "start: 2026-11-02", "exdate: 2026-13-01" }), nil)
  eq(editor.parse({ "title: a", "start: 2026-11-02", "rrule: daily", "exdate: 2026-11-04" }), nil)
  local h = assert(editor.parse({ "title: a", "start: 2026-11-02", "exdate:" }))
  eq(editor.apply(ev, h, "Asia/Seoul").exdate, nil)
  local rec = H.event({ start = "2026-11-02", rrule = "FREQ=DAILY;COUNT=9", exdate = { "2026-11-04" }, calendar = "default" })
  eq(roundtrip(rec), rec)
end

T["event picker float: move in the centered float, then pick with <CR>"] = function()
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    local s = require("calendric").session
    local w = vim.api.nvim_get_current_win()
    _G.cfg = vim.api.nvim_win_get_config(select(2, require("calendric.editor").pick_item({ "a", "b", "c" }, { "a", "b", "c" }, "Select event", function(x) _G.got = x end, w)))
    vim.api.nvim_feedkeys("j", "x", false)
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
  ]], H.tmpdir()))
  eq(child.lua_get("_G.cfg.relative"), "win")
  eq(child.lua_get("_G.got"), "b")
  child.stop()
end

T["todo line: open/done round trip, empty = not a TODO"] = function()
  local open = H.event({ done = false, calendar = "default" })
  eq(roundtrip(open), open)
  eq(vim.tbl_contains(editor.serialize(open), "todo:  open"), true)
  local done = H.event({ done = true, calendar = "default" })
  eq(roundtrip(done), done)
  eq(vim.tbl_contains(editor.serialize(done), "todo:  done"), true)
  eq(roundtrip(H.event({ calendar = "default" })).done, nil)
  eq(assert(editor.parse({ "title: a", "start: 2026-11-02", "todo: [ ]" })).done, false)
  eq(assert(editor.parse({ "title: a", "start: 2026-11-02", "todo: [x]" })).done, true)
  eq(editor.apply(done, assert(editor.parse({ "title: a", "start: 2026-11-02", "todo:" })), "Asia/Seoul").done, nil)
  eq(select(1, editor.parse({ "title: a", "start: 2026-11-02", "todo: maybe" })), nil)
end

T["quick add: a malformed time is refused, not mixed into an all-day title"] = function()
  for _, t in ipairs({ "9:5", "9:", "9:5-10:00", "123:00" }) do
    local f, err = editor.parse_quick("2026-12-11 " .. t .. " short")
    eq(f, nil)
    assert(err:find("invalid time", 1, true), err)
  end
  eq(editor.parse_quick("2026-12-11 9:05 short").start, "2026-12-11T09:05")
  eq(editor.parse_quick("2026-12-11 short 9:5").title, "short 9:5")
end

T["quick add: `next {weekday}` date"] = function()
  local restore = H.mock_today(2026, 12, 9) -- Wednesday
  local f = editor.parse_quick("next friday 9:00 Foo")
  local g = editor.parse_quick("Next Friday..13 Bar")
  local _, err = editor.parse_quick("next xyz Foo")
  restore()
  eq({ f.start, f.title }, { "2026-12-11T09:00", "Foo" })
  eq({ g.start, g["end"], g.title }, { "2026-12-11", "2026-12-13", "Bar" })
  eq(err, "invalid date: next xyz")
end

T["quick add: an MM-DD range end with an earlier month is in the next year"] = function()
  local f = editor.parse_quick("2026-12-30..01-02 Wrap")
  eq({ f.start, f["end"] }, { "2026-12-30", "2027-01-02" })
  eq(editor.parse_quick("2027-12-30..02-29 x")["end"], "2028-02-29")
  eq(editor.parse_quick("2026-11-30..12-02 x")["end"], "2026-12-02")
  eq(select(2, editor.parse_quick("2026-11-05..11-02 x")), "end is before start")
end

T["time line notes the event tz and the display-zone time when the tz differs"] = function()
  local ny = H.event({ title = "NYcall", start = "2026-12-24T20:00", ["end"] = "2026-12-24T21:30", all_day = false, tz = "America/New_York", calendar = "default" })
  eq(editor.serialize(ny, "Asia/Seoul")[4], "time:  20:00-21:30  # EST (America/New_York) = 2026-12-25 10:00-11:30 KST")
  -- The note is a comment: saving keeps the time in the event's tz
  local f = assert(editor.parse(editor.serialize(ny, "Asia/Seoul")))
  eq(editor.apply(ny, f, "Asia/Seoul"), ny)
  -- Same tz / floating / all-day / no zone given: unchanged
  local kst = H.event({ start = "2026-11-02T13:00", ["end"] = "2026-11-02T14:00", all_day = false, tz = "Asia/Seoul", calendar = "default" })
  eq(editor.serialize(kst, "Asia/Seoul")[4], "time:  13:00-14:00")
  eq(editor.serialize(H.event({ start = "2026-11-02T13:00", all_day = false }), "Asia/Seoul")[4], "time:  13:00")
  eq(editor.serialize(ny)[4], "time:  20:00-21:30")
  -- End on another display date shows that date
  local late = H.event({ start = "2026-12-24T09:00", ["end"] = "2026-12-24T11:00", all_day = false, tz = "America/New_York" })
  eq(editor.serialize(late, "Asia/Seoul")[4], "time:  09:00-11:00  # EST (America/New_York) = 2026-12-24 23:00-2026-12-25 01:00 KST")
  -- The abbreviation follows the event time (DST), not the current time
  local summer = H.event({ start = "2026-07-15T21:00", ["end"] = "2026-07-15T22:00", all_day = false, tz = "America/New_York" })
  eq(editor.serialize(summer, "Asia/Seoul")[4], "time:  21:00-22:00  # EDT (America/New_York) = 2026-07-16 10:00-11:00 KST")
  eq(editor.serialize(H.event({ start = "2026-07-16T10:00", all_day = false, tz = "Asia/Seoul" }), "America/New_York")[4], "time:  10:00  # KST (Asia/Seoul) = 2026-07-15 21:00 EDT")
end

T["a date-only event marked all_day=false opens without a time and keeps its interval"] = function()
  local ev = H.event({ start = "2026-12-22", all_day = false, calendar = "default" })
  eq(vim.list_slice(editor.serialize(ev, "Asia/Seoul"), 2, 4), { "start: 2026-12-22", "end:   2026-12-22", "location: " })
  eq({ roundtrip(ev).start, roundtrip(ev)["end"] }, { "2026-12-22", nil })
  -- Adding a time makes it an ordinary timed event in the local tz
  local f = assert(editor.parse({ "title: a", "start: 2026-12-22", "time: 9:00" }))
  local timed = editor.apply(ev, f, "Asia/Seoul")
  eq({ timed.start, timed.all_day, timed.tz }, { "2026-12-22T09:00", false, "Asia/Seoul" })
  -- A time on the end only is not shown, but kept while the dates are unchanged
  local e = H.event({ start = "2026-12-22", ["end"] = "2026-12-23T10:00", all_day = false, calendar = "default" })
  eq(vim.list_slice(editor.serialize(e), 2, 4), { "start: 2026-12-22", "end:   2026-12-23", "location: " })
  eq({ roundtrip(e).start, roundtrip(e)["end"] }, { "2026-12-22", "2026-12-23T10:00" })
end

T["a timed event with a date-only end opens in the editor and the details, and keeps its end"] = function()
  for stop, want in pairs({ ["2026-12-22"] = "13:00 KST", ["2026-12-23"] = "2026-12-22 13:00-2026-12-23 13:00 KST" }) do
    local ev = H.event({ start = "2026-12-22T13:00", ["end"] = stop, all_day = false, tz = "Asia/Seoul", calendar = "default" })
    eq(vim.list_slice(editor.serialize(ev, "UTC"), 3, 4)[1], "end:   " .. stop)
    eq(editor.serialize(ev)[4], "time:  13:00")
    eq(roundtrip(ev), ev)
    local m = require("calendric.model").new({ display_tz = "Asia/Seoul" })
    m:add(ev)
    eq(require("calendric.view.day").detail(m, H.store(), ev, { local_tz = "Asia/Seoul", extra_timezones = { "UTC" } })[2], want)
  end
end

T["details: line breaks in tags are folded, descriptions split at any line break"] = function()
  local day = require("calendric.view.day")
  local ev = H.event({ start = "2026-12-22", tags = { "a\nb", "c\r\nd" }, desc = "one\r\ntwo\rthree\nfour\r\n", calendar = "default" })
  local m = require("calendric.model").new()
  m:add(ev)
  local lines = day.detail(m, H.store(), ev, { local_tz = "Asia/Seoul" })
  eq(vim.list_slice(lines, #lines - 6), { "tags: a b, c d", "──────────", "one", "two", "three", "four", "" })
  eq(vim.list_slice((day.panel_lines(m, { ev }, 40)), 2), { "one", "two", "three", "four", "" })
end

T["a CRLF description is edited without ^M and kept as is when unchanged"] = function()
  local ev = H.event({ desc = "one\r\ntwo\r\n", calendar = "default" })
  local lines = editor.serialize(ev)
  eq(vim.list_slice(lines, #lines - 2), { "one", "two", "" })
  eq(roundtrip(ev), ev)
  lines[#lines - 1] = "2"
  eq(editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul").desc, "one\n2\n")
end

T["quick add: a time range may have spaces around the dash"] = function()
  for _, t in ipairs({ "13:00 - 14:00", "13:00 -14:00", "13:00- 14:00", "13:00-14:00" }) do
    local f = assert(editor.parse_quick("2026-12-22 " .. t .. " Lunch"))
    eq({ f.start, f["end"], f.title }, { "2026-12-22T13:00", "2026-12-22T14:00", "Lunch" })
  end
  for _, title in ipairs({ "- Lunch", "- 14 people", "-Lunch" }) do
    local f = assert(editor.parse_quick("2026-12-22 13:00 " .. title))
    eq({ f.start, f["end"], f.title }, { "2026-12-22T13:00", nil, title })
  end
  -- Invalid second times are errors, as without spaces
  eq(select(2, editor.parse_quick("2026-12-22 13:00 - 25:00 Lunch")), "invalid time: 13:00 - 25:00")
  eq(select(2, editor.parse_quick("2026-12-22 13:00 - 12:00 Lunch")), "end is before start")
end

local child = MiniTest.new_child_neovim()

-- Calendar on 2026-12-22 with files { [path] = events }. vim.ui.select records its prompt and picks _G.answer
local function start(files, opts)
  local dir = H.tmpdir()
  for name, events in pairs(files or {}) do
    H.write(dir .. "/" .. name .. ".json", vim.json.encode({ version = 1, events = events }))
  end
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 12, 22) end
    require("calendric").setup(vim.tbl_extend("force", { storage = { dir = %q }, timezone = "Asia/Seoul" }, %s))
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
    vim.ui.select = function(items, o, cb)
      _G.prompts = _G.prompts or {}
      table.insert(_G.prompts, o.prompt)
      cb(vim.tbl_contains(items, _G.answer) and _G.answer or nil)
    end
  ]], dir, vim.inspect(opts or {})))
  return dir
end

-- Open the editor with key on date d, set the fields and save, answering a prompt with answer. Returns the prompts
local function save(d, key, fields, answer)
  child.lua("_G.prompts, _G.answer = {}, ...", { answer })
  if child.bo.filetype ~= "calendric-edit" then
    child.cmd("Calendric goto " .. d)
    child.type_keys(key)
  end
  local lines = child.api.nvim_buf_get_lines(0, 0, -1, false)
  for i, l in ipairs(lines) do
    local k = l:match("^([%w_]+):")
    lines[i] = k and fields[k] and (k .. ": " .. fields[k]) or l
  end
  child.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  child.cmd("write")
  return child.lua_get("_G.prompts")
end

T["saving to a calendar that does not exist asks first; declining keeps the edit window"] = function()
  local dir = start({ ["default/2026"] = { H.event({ id = "a", title = "Plan", start = "2026-12-22" }) } }, { calendars = { work = { name = "Office" } } })
  eq(save("2026-12-22", "i", { calendar = "wrok" }, "Cancel"), { "Calendar 'wrok' does not exist and will be created." })
  eq(child.bo.filetype, "calendric-edit")
  eq(vim.tbl_contains(child.api.nvim_buf_get_lines(0, 0, -1, false), "calendar: wrok"), true)
  eq(vim.uv.fs_stat(dir .. "/wrok"), nil)
  -- A display name is pointed out
  eq(save("2026-12-22", "i", { calendar = "Office" }, "Cancel"), { "Calendar 'Office' does not exist (it is the display name of 'work') and will be created." })
  -- A calendar known only from the settings needs no confirmation
  eq(save("2026-12-22", "i", { calendar = "work" }), {})
  eq(child.bo.filetype, "calendric")
  eq(#save("2026-12-22", "i", { calendar = "new" }, "Save"), 1)
  eq(child.bo.filetype, "calendric")
  eq(vim.uv.fs_stat(dir .. "/new/2026.json") ~= nil, true)
  child.stop()
end

T["the default calendar is created in an empty store without asking"] = function()
  local dir = start({}, { default_calendar = "main" })
  eq(save("2026-12-22", "a", { title = "First" }), {})
  eq(vim.uv.fs_stat(dir .. "/main/2026.json") ~= nil, true)
  child.stop()
end

T["saving an event shown on no date asks first"] = function()
  local none = "The event would not be shown on any date."
  local dir = start({ ["default/2026"] = { H.event({ id = "a", title = "Plan", start = "2026-12-22" }) } })
  -- Weekend only + skip_weekend
  eq(save("2026-12-26", "a", { title = "Sat", skip_weekend = "weekend" }, "Cancel"), { none })
  eq(child.bo.filetype, "calendric-edit")
  -- Reaching into Monday it is shown
  eq(save("2026-12-26", "a", { ["end"] = "2026-12-28" }), {})
  -- The only date excluded
  eq(save("2026-12-22", "i", { exdate = "2026-12-22" }, "Save"), { none })
  eq(child.bo.filetype, "calendric")
  eq(vim.json.decode(H.read(dir .. "/default/2026.json")).events[1].exdate, { "2026-12-22" })
  child.stop()
end

T["saving a recurring event shown on no date asks first, endless rules included"] = function()
  start()
  local never = "The event would not be shown on any date in the 10 years from its first occurrence."
  eq(save("2026-12-26", "a", { title = "Sat", rrule = "weekly", skip_weekend = "weekend" }, "Cancel"), { never })
  eq(save("2026-12-26", "a", { rrule = "FREQ=WEEKLY;COUNT=2" }, "Cancel"), { never })
  -- Some later occurrence is on a weekday
  eq(save("2026-12-26", "a", { rrule = "yearly" }), {})
  child.stop()
end

T["a weekend hidden only by the view setting does not count as shown on no date"] = function()
  start({}, { hide_weekend = true })
  eq(save("2026-12-25", "a", { title = "Sat", start = "2026-12-26", ["end"] = "2026-12-26" }), {})
  child.stop()
end

T["skip_weekend = weekend+holiday: the holidays of a year not loaded yet count"] = function()
  start({ ["holidays/2031"] = { H.event({ id = "h", title = "H", start = "2031-01-01" }) } })
  eq(save("2026-12-22", "a", { title = "x", start = "2031-01-01", ["end"] = "2031-01-01", skip_weekend = "weekend" }), {})
  eq(save("2026-12-22", "a", { title = "x", start = "2031-01-01", ["end"] = "2031-01-01", skip_weekend = "weekend+holiday" }, "Cancel"), { "The event would not be shown on any date." })
  child.stop()
end

T["apply: a blank description is kept when unchanged and dropped when edited or new"] = function()
  local function save(desc, change)
    local ev = { id = "a", title = "Old", start = "2026-12-14", all_day = true, desc = desc }
    local lines = editor.serialize(ev, "Asia/Seoul")
    lines[1] = "title: New"
    if change then
      local sep = vim.fn.index(lines, "---") + 1
      lines = vim.list_extend(vim.list_slice(lines, 1, sep), change)
    end
    local out = editor.apply(ev, assert(editor.parse(lines)), "Asia/Seoul")
    eq(out.title, "New")
    return out.desc
  end
  for _, desc in ipairs({ " \r\n\t", "First\r\nSecond", "\n", "  ", "" }) do
    eq(save(desc), desc)
  end
  eq(save(nil), nil)
  eq(save(" \r\n\t", {}), nil) -- the description lines were deleted
  eq(save(" \r\n\t", { "" }), nil)
  eq(save("First\r\nSecond", { "" }), nil)
  eq(save(nil, { " ", "" }), nil)
end

T["apply: times typed in another display zone are converted to the local zone"] = function()
  local function add(base, f, zone, display)
    local ev = editor.apply(base, f, zone, display)
    return { ev.tz, ev.start, ev["end"] }
  end
  local function timed(s, e, extra)
    return vim.tbl_extend("force", { title = "x", all_day = false, start = s, ["end"] = e }, extra or {})
  end
  local SEOUL, NY = "Asia/Seoul", "America/New_York"
  eq(add({}, timed("2026-12-22T10:00", "2026-12-22T11:00"), SEOUL, NY), { SEOUL, "2026-12-23T00:00", "2026-12-23T01:00" })
  eq(add({}, timed("2026-12-22T10:00", "2026-12-22T11:00"), SEOUL, SEOUL), { SEOUL, "2026-12-22T10:00", "2026-12-22T11:00" })
  -- An all-day event given a time; existing timed events (also floating ones) are untouched
  eq(add({ id = "a", all_day = true, start = "2026-12-22" }, timed("2026-12-22T10:00"), SEOUL, NY), { SEOUL, "2026-12-23T00:00" })
  eq(add({ id = "a", tz = "UTC", start = "2026-12-22T09:00" }, timed("2026-12-22T10:00"), SEOUL, NY), { "UTC", "2026-12-22T10:00" })
  eq(add({ id = "a", start = "2026-12-22T09:00" }, timed("2026-12-22T10:00"), SEOUL, NY), { nil, "2026-12-22T10:00" })
  -- Rules and exception dates refer to the start date: keep the display zone if that would change
  local rule = { rrule = "FREQ=WEEKLY;BYDAY=TU" }
  eq(add({}, timed("2026-12-22T10:00", nil, rule), SEOUL, NY), { NY, "2026-12-22T10:00" })
  eq(add({}, timed("2026-12-22T08:00", nil, rule), SEOUL, NY), { SEOUL, "2026-12-22T22:00" })
  eq(add({}, timed("2026-12-22T10:00", "2026-12-24T10:00", { exdate = { "2026-12-23" } }), SEOUL, NY), { NY, "2026-12-22T10:00", "2026-12-24T10:00" })
  -- The second 01:30 of the New York autumn transition cannot be written in New York wall-clock time
  eq(add({}, timed("2026-11-01T06:30"), NY, "UTC"), { "UTC", "2026-11-01T06:30" })
end

return T
