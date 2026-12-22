local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

local MASTER = { id = "M", title = "주간회의", start = "2026-11-04", rrule = "FREQ=WEEKLY", updated = "2026-01-01T00:00:00Z" }

local function start(master, others)
  local dir = H.tmpdir()
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = { master or MASTER } }))
  if others then
    H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = others }))
  end
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.o.lines = 60 -- cell height is fixed, so enlarge the window so years/occurrences up to the date after editing (weeks later) get expanded
    vim.cmd("Calendric")
    vim.cmd("Calendric goto 2026-11-25")
    vim.notify = function(msg) _G.last_msg = msg end
    -- The scope picker uses _G.scope (1=this occurrence only 2=following 3=all). The override confirmation is answered with y/n in the dialog
    vim.ui.select = function(items, o, cb)
      _G.prompts = (_G.prompts or 0) + 1
      cb(items[_G.scope], _G.scope)
    end
  ]], dir))
  return dir
end

local function titles_on(d)
  return child.lua_get(string.format([[vim.tbl_map(function(e) return e.title end, require("calendric").session.model:events_on(require("calendric.date").parse_iso(%q)))]], d))
end

local function file(dir, name)
  return vim.json.decode(H.read(dir .. "/default/" .. name))
end

-- Change fields in the edit float and save
local function edit_save(fields)
  child.lua(string.format([[
    local buf = vim.api.nvim_get_current_buf()
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    for k, v in pairs(%s) do
      for i, l in ipairs(lines) do
        if l:match("^" .. k .. ":") then lines[i] = k .. ": " .. v end
      end
    end
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  ]], vim.inspect(fields)))
  child.cmd("write")
end

T["occurrence expansion: a recurring event shows across weeks with the ↻ mark"] = function()
  start()
  eq(titles_on("2026-11-04"), { "주간회의" })
  eq(titles_on("2026-12-02"), { "주간회의" })
  eq(titles_on("2026-11-05"), {})
  eq(titles_on("2026-10-28"), {}) -- before the start
  assert(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("↻주간회의", 1, true))
  child.stop()
end

T["delete: this occurrence only → exdate, undo"] = function()
  local dir = start()
  child.lua([[_G.scope = 1]])
  child.type_keys("x")
  eq(titles_on("2026-11-25"), {})
  eq(titles_on("2026-12-02"), { "주간회의" })
  eq(file(dir, "recurring.json").events[1].exdate, { "2026-11-25" })
  child.type_keys("u")
  eq(titles_on("2026-11-25"), { "주간회의" })
  eq(file(dir, "recurring.json").events[1].exdate, nil)
  child.stop()
end

T["delete: this and following occurrences → UNTIL; deleting from the first occurrence deletes all"] = function()
  local dir = start()
  child.lua([[_G.scope = 2]])
  child.type_keys("x")
  eq(titles_on("2026-11-18"), { "주간회의" })
  eq(titles_on("2026-11-25"), {})
  eq(titles_on("2026-12-02"), {})
  eq(file(dir, "recurring.json").events[1].rrule, "FREQ=WEEKLY;UNTIL=20261124")
  child.type_keys("u")
  eq(titles_on("2026-12-02"), { "주간회의" })
  child.cmd("Calendric goto 2026-11-04")
  child.type_keys("x") -- starting from the first occurrence deletes everything
  eq(titles_on("2026-11-18"), {})
  eq(file(dir, "recurring.json").events[1].deleted, true) -- tombstone
  child.stop()
end

-- Titles of open float windows
local function float_titles()
  return child.lua_get([[(function()
    local o = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      local c = vim.api.nvim_win_get_config(w)
      if c.relative ~= "" then
        o[#o + 1] = c.title and c.title[1] and c.title[1][1] or ""
      end
    end
    return o
  end)()]])
end

T["delete: all occurrences + linked overrides are deleted together after confirmation"] = function()
  local dir = start(MASTER, { { id = "O", title = "바뀐회의", start = "2026-11-12", parent = "M", recurrence_id = "2026-11-11", updated = "x" } })
  child.lua([[_G.scope = 3]])
  child.type_keys("x")
  eq(float_titles(), { " Delete " }) -- override confirmation dialog
  eq(child.lua_get("_G.prompts"), 1)
  child.type_keys("y")
  eq(float_titles(), {})
  eq(titles_on("2026-11-12"), {})
  eq(titles_on("2026-11-25"), {})
  child.type_keys("u")
  eq(titles_on("2026-11-12"), { "바뀐회의" })
  eq(titles_on("2026-11-25"), { "주간회의" })
  child.type_keys("x", "<Esc>") -- <Esc>: deletes nothing
  eq(float_titles(), {})
  eq(titles_on("2026-11-12"), { "바뀐회의" })
  eq(titles_on("2026-11-25"), { "주간회의" })
  child.type_keys("x", "n")
  eq(titles_on("2026-11-12"), { "바뀐회의" }) -- No: the override is kept
  eq(titles_on("2026-11-25"), {})
  child.stop()
end

T["delete: overrides moved to other years are also deleted after confirmation, undo restores"] = function()
  local dir = start(MASTER)
  H.write(dir .. "/default/2028.json", vim.json.encode({ version = 1, year = 2028, events = {
    { id = "O", title = "옮긴회의", start = "2028-01-06", parent = "M", recurrence_id = "2026-11-11", updated = "x" },
  } }))
  child.lua([[_G.scope = 3]])
  child.type_keys("x", "y")
  eq(child.lua_get("_G.prompts"), 1) -- scope picker (the override confirmation is a dialog)
  local function live()
    local o = {}
    for _, e in ipairs(file(dir, "2028.json").events) do
      if not e.deleted then o[#o + 1] = e.id end
    end
    return o
  end
  eq(live(), {})
  child.type_keys("u")
  eq(live(), { "O" })
  child.stop()
end

T["edit: this occurrence only → exdate + override event (in the year file of the edited start date)"] = function()
  local dir = start()
  child.lua([[_G.scope = 1]])
  child.type_keys("i")
  eq(child.lua_get([[vim.bo.filetype]]), "calendric-edit")
  assert(not table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("FREQ", 1, true)) -- no rrule when editing an occurrence
  edit_save({ title = "변경회의", start = "2027-01-06", ["end"] = "2027-01-06" })
  eq(titles_on("2026-11-25"), {})
  eq(titles_on("2027-01-06"), { "변경회의", "주간회의" }) -- the original occurrence on the same day + the override
  local m = file(dir, "recurring.json").events[1]
  eq(m.exdate, { "2026-11-25" })
  local o = file(dir, "2027.json").events[1]
  eq({ o.title, o.parent, o.recurrence_id, o.rrule }, { "변경회의", "M", "2026-11-25", nil })
  child.type_keys("u")
  eq(titles_on("2026-11-25"), { "주간회의" })
  eq(titles_on("2027-01-06"), { "주간회의" })
  child.stop()
end

T["edit: this and following occurrences → master UNTIL + split off a new recurring event"] = function()
  local dir = start()
  child.lua([[_G.scope = 2]])
  child.type_keys("i")
  eq(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):match("rrule: ([^\n]*)"), "FREQ=WEEKLY")
  edit_save({ title = "새회의", start = "2026-11-26", ["end"] = "2026-11-26" })
  eq(titles_on("2026-11-18"), { "주간회의" })
  eq(titles_on("2026-11-25"), {})
  eq(titles_on("2026-11-26"), { "새회의" })
  eq(titles_on("2026-12-03"), { "새회의" })
  local evs = file(dir, "recurring.json").events
  eq(#evs, 2)
  local by = {}
  for _, e in ipairs(evs) do
    by[e.title] = e
  end
  eq(by["주간회의"].rrule, "FREQ=WEEKLY;UNTIL=20261124")
  eq(by["새회의"].rrule, "FREQ=WEEKLY")
  eq(by["새회의"].start, "2026-11-26")
  child.type_keys("u")
  eq(titles_on("2026-12-03"), {})
  eq(titles_on("2026-12-02"), { "주간회의" })
  child.stop()
end

T["edit: all occurrences → edit the master"] = function()
  local dir = start()
  child.lua([[_G.scope = 3]])
  child.type_keys("i")
  edit_save({ title = "전체변경" })
  eq(titles_on("2026-11-04"), { "전체변경" })
  eq(titles_on("2026-12-09"), { "전체변경" })
  eq(file(dir, "recurring.json").events[1].title, "전체변경")
  child.stop()
end

T["edit buffer: the rrule field creates a recurring event (aliases), invalid values are errors"] = function()
  local dir = start()
  child.type_keys("a")
  edit_save({ title = "매일", start = "2026-11-30", ["end"] = "2026-11-30", rrule = "weekdays" })
  eq(titles_on("2026-12-01"), { "매일" })
  eq(titles_on("2026-12-05"), {}) -- Saturday excluded
  local found
  for _, e in ipairs(file(dir, "recurring.json").events) do
    found = found or (e.title == "매일" and e.rrule)
  end
  eq(found, "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
  local editor = require("calendric.editor")
  eq(select(1, editor.parse({ "title: a", "start: 2026-11-02", "rrule: FREQ=HOURLY" })), nil)
  eq(editor.parse({ "title: a", "start: 2026-11-02", "rrule: monthly" }).rrule, "FREQ=MONTHLY")
  child.stop()
end

T["reload: R / :Calendric reload re-reads external changes"] = function()
  local dir = start()
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = { vim.tbl_extend("force", MASTER, { title = "바뀜" }) } }))
  child.type_keys("R")
  eq(titles_on("2026-11-25"), { "바뀜" })
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = { vim.tbl_extend("force", MASTER, { title = "또바뀜" }) } }))
  child.cmd("Calendric reload")
  eq(titles_on("2026-11-25"), { "또바뀜" })
  child.stop()
end

T["recurring.json external change watch → model/screen update"] = function()
  local dir = start()
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = { vim.tbl_extend("force", MASTER, { title = "외부변경", updated = "2099-01-01T00:00:00Z" }) } }))
  local ok = vim.wait(3000, function()
    return titles_on("2026-11-25")[1] == "외부변경"
  end, 50)
  eq(ok, true)
  assert(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("외부변경", 1, true))
  child.stop()
end

T["toggle_done: T checks/unchecks a TODO, only that occurrence of a recurring one, undo with u"] = function()
  local dir = start(vim.tbl_extend("force", MASTER, { done = false }), {
    { id = "A", title = "할일", start = "2026-11-24", all_day = true, done = false, updated = "2026-01-01T00:00:00Z" },
    { id = "B", title = "일반", start = "2026-11-26", all_day = true, updated = "2026-01-01T00:00:00Z" },
  })
  local function buf_text()
    return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end
  local function done_of(id)
    return child.lua_get(string.format([[require("calendric").session.model.events[%q].done]], id))
  end
  -- Regular TODO event
  child.cmd("Calendric goto 2026-11-24")
  eq(buf_text():find("☐ 할일", 1, true) ~= nil, true)
  child.type_keys("T")
  eq(file(dir, "2026.json").events[1].done, true)
  eq(buf_text():find("☒ 할일", 1, true) ~= nil, true)
  child.type_keys("T")
  eq(done_of("A"), false)
  child.type_keys("u")
  eq({ done_of("A"), file(dir, "2026.json").events[1].done }, { true, true })
  -- Not a TODO: nothing changes
  child.cmd("Calendric goto 2026-11-26")
  child.type_keys("T")
  eq(done_of("B"), vim.NIL)
  eq(child.lua_get("_G.last_msg"), "calendric: no TODO events on 2026-11-26")
  -- Recurring TODO: only the occurrence under the cursor is checked
  child.cmd("Calendric goto 2026-11-25")
  child.type_keys("T")
  eq(file(dir, "recurring.json").events[1].exdate, { "2026-11-25" })
  local ov = vim.tbl_filter(function(e) return e.parent == "M" end, file(dir, "2026.json").events)
  eq({ #ov, ov[1].recurrence_id, ov[1].done, ov[1].rrule }, { 1, "2026-11-25", true, nil })
  eq(done_of("M@2026-12-02"), false)
  child.stop()
end

T["toggle_done: blocked in visual mode with a message (the selection is not partially toggled)"] = function()
  local dir = start(nil, {
    { id = "A", title = "할일A", start = "2026-11-24", all_day = true, done = false, updated = "2026-01-01T00:00:00Z" },
    { id = "C", title = "할일C", start = "2026-11-26", all_day = true, done = true, updated = "2026-01-01T00:00:00Z" },
  })
  child.cmd("Calendric goto 2026-11-24")
  child.type_keys("v", "l", "l", "T")
  eq(child.lua_get([[require("calendric").session.vis ~= nil]]), true)
  eq(child.lua_get([[{ require("calendric").session.model.events.A.done, require("calendric").session.model.events.C.done }]]), { false, true })
  eq(vim.tbl_map(function(e) return e.done end, file(dir, "2026.json").events), { false, true })
  eq(child.lua_get("_G.last_msg"), "calendric: toggle_done is not available in visual mode")
  child.stop()
end

T["edit: all occurrences with a moved start shifts exdate and override recurrence_id (no revived/duplicated occurrence)"] = function()
  local dir = start(vim.tbl_extend("force", MASTER, { start = "2026-12-14", rrule = "FREQ=WEEKLY;COUNT=6", exdate = { "2026-12-21" } }), {
    { id = "O", title = "옮김", start = "2026-12-22", all_day = true, parent = "M", recurrence_id = "2026-12-21", updated = "2026-01-01T00:00:00Z" },
  })
  child.cmd("Calendric goto 2026-12-14")
  child.lua([[_G.scope = 3]])
  child.type_keys("i")
  edit_save({ start = "2026-12-15", ["end"] = "2026-12-15" })
  eq(titles_on("2026-12-15"), { "주간회의" })
  eq(titles_on("2026-12-22"), { "옮김" }) -- the skipped occurrence stays excluded, only the override shows
  eq(titles_on("2026-12-29"), { "주간회의" })
  eq(file(dir, "recurring.json").events[1].exdate, { "2026-12-22" })
  eq(file(dir, "2026.json").events[1].recurrence_id, "2026-12-22")
  child.type_keys("u")
  eq(file(dir, "recurring.json").events[1].exdate, { "2026-12-21" })
  eq(file(dir, "2026.json").events[1].recurrence_id, "2026-12-21")
  eq(titles_on("2026-12-22"), { "옮김" })
  child.stop()
end

T["edit: following occurrences with a moved start shifts the split series' exdate and override recurrence_id"] = function()
  local dir = start(vim.tbl_extend("force", MASTER, { start = "2026-11-04", exdate = { "2026-12-09" } }), {
    { id = "O", title = "옮김", start = "2026-12-10", all_day = true, parent = "M", recurrence_id = "2026-12-09", updated = "2026-01-01T00:00:00Z" },
  })
  child.lua([[_G.scope = 2]])
  child.type_keys("i") -- occurrence of 2026-11-25
  edit_save({ start = "2026-11-26", ["end"] = "2026-11-26" })
  eq(titles_on("2026-12-10"), { "옮김" })
  eq(titles_on("2026-12-09"), {})
  local new
  for _, e in ipairs(file(dir, "recurring.json").events) do
    new = e.id ~= "M" and e or new
  end
  eq(new.exdate, { "2026-12-10" })
  local o = file(dir, "2026.json").events[1]
  eq({ o.parent, o.recurrence_id }, { new.id, "2026-12-10" })
  child.stop()
end

T["following from the real first occurrence (start off the rule) acts as all; a truncation leaving no occurrence removes the master"] = function()
  -- The start 11-10 is not on the rule, so the first occurrence is 11-25
  local OFF = { id = "M", title = "월간", start = "2026-11-10", rrule = "FREQ=MONTHLY;BYMONTHDAY=25", updated = "x" }
  local dir = start(OFF)
  child.lua([[_G.scope = 2]])
  child.type_keys("x")
  eq(titles_on("2026-12-25"), {})
  eq(file(dir, "recurring.json").events[1].deleted, true)
  child.stop()
  -- Earlier occurrences all excluded: the truncated master would have none, so it is removed (delete)
  local EX = vim.tbl_extend("force", MASTER, { exdate = { "2026-11-04", "2026-11-11", "2026-11-18" } })
  dir = start(EX)
  child.lua([[_G.scope = 2]])
  child.type_keys("x")
  eq(titles_on("2026-12-02"), {})
  eq(file(dir, "recurring.json").events[1].deleted, true)
  child.stop()
  -- ... and (edit) only the new series remains
  dir = start(EX)
  child.lua([[_G.scope = 2]])
  child.type_keys("i")
  edit_save({ title = "새회의" })
  eq(titles_on("2026-12-02"), { "새회의" })
  local live = vim.tbl_filter(function(e)
    return not e.deleted
  end, file(dir, "recurring.json").events)
  eq(#live, 1)
  eq(live[1].title, "새회의")
  child.stop()
end

T["a following-scope change removing the master also handles overrides of earlier occurrences"] = function()
  local EX = vim.tbl_extend("force", MASTER, { exdate = { "2026-11-04", "2026-11-11", "2026-11-18" } })
  local O = { id = "O", title = "바뀐회의", start = "2026-11-12", all_day = true, parent = "M", recurrence_id = "2026-11-11", updated = "x" }
  local function o(dir)
    return file(dir, "2026.json").events[1]
  end
  -- Delete: the earlier override is asked about with the master; y deletes it, undo restores it
  local dir = start(EX, { O })
  child.lua([[_G.scope = 2]])
  child.type_keys("x")
  eq(float_titles(), { " Delete " })
  child.type_keys("y")
  eq(titles_on("2026-11-12"), {})
  eq(o(dir).deleted, true)
  child.type_keys("u")
  eq(titles_on("2026-11-12"), { "바뀐회의" })
  eq({ o(dir).parent, o(dir).deleted }, { "M", nil })
  -- n keeps it as a standalone event (no link to the removed master), undo relinks it
  child.type_keys("x", "n")
  eq(file(dir, "recurring.json").events[1].deleted, true)
  eq(titles_on("2026-11-12"), { "바뀐회의" })
  eq({ o(dir).parent, o(dir).recurrence_id }, { nil, nil })
  child.type_keys("u")
  eq({ o(dir).parent, o(dir).recurrence_id }, { "M", "2026-11-11" })
  child.stop()
  -- Edit: the earlier override becomes a standalone event, undo relinks it
  dir = start(EX, { O })
  child.lua([[_G.scope = 2]])
  child.type_keys("i")
  edit_save({ title = "새회의" })
  eq(file(dir, "recurring.json").events[1].deleted, true)
  eq(titles_on("2026-11-12"), { "바뀐회의" })
  eq({ o(dir).parent, o(dir).recurrence_id }, { nil, nil })
  child.type_keys("u")
  eq({ o(dir).parent, o(dir).recurrence_id }, { "M", "2026-11-11" })
  eq(file(dir, "recurring.json").events[1].deleted, nil)
  child.stop()
end

T["edit: a start date off the rrule asks first with the first occurrence"] = function()
  local dir = start({ id = "M", title = "Sync", start = "2026-11-24", rrule = "FREQ=WEEKLY;BYDAY=TU;COUNT=3", updated = "2026-01-01T00:00:00Z" })
  child.lua([[
    local pick = vim.ui.select
    vim.ui.select = function(items, o, cb)
      if items[1] ~= "Save" then return pick(items, o, cb) end
      _G.warned = o.prompt
      cb(_G.answer)
    end
  ]])
  -- All occurrences: only the start moves
  child.lua([[_G.scope, _G.answer = 3, "Cancel"]])
  child.cmd("Calendric goto 2026-11-24")
  child.type_keys("i")
  edit_save({ start = "2026-11-25", ["end"] = "2026-11-25" })
  eq(child.lua_get("_G.warned"), "The start date 2026-11-25 does not match the rrule; the first occurrence is 2026-12-01.")
  eq(child.bo.filetype, "calendric-edit")
  eq(file(dir, "recurring.json").events[1].start, "2026-11-24")
  child.lua([[_G.answer = "Save"]])
  child.cmd("write")
  eq(child.bo.filetype, "calendric")
  eq(file(dir, "recurring.json").events[1].start, "2026-11-25")
  -- Editing another field of that event does not ask again
  child.lua([[_G.warned = nil]])
  child.cmd("Calendric goto 2026-12-01")
  child.type_keys("i")
  edit_save({ title = "Renamed" })
  eq(child.lua_get("_G.warned"), vim.NIL)
  eq(file(dir, "recurring.json").events[1].title, "Renamed")
  -- One occurrence moved to another weekday is a single event: no rule to match
  child.lua([[_G.scope = 1]])
  child.type_keys("i")
  edit_save({ start = "2026-12-03", ["end"] = "2026-12-03" })
  eq(child.lua_get("_G.warned"), vim.NIL)
  eq(titles_on("2026-12-03"), { "Renamed" })
  -- New event
  child.cmd("Calendric goto 2026-12-26")
  child.type_keys("a")
  child.lua([[_G.answer = "Cancel"]])
  edit_save({ title = "Weekdays", rrule = "weekdays" })
  eq(child.lua_get("_G.warned"), "The start date 2026-12-26 does not match the rrule; the first occurrence is 2026-12-28.")
  child.stop()
end

return T
