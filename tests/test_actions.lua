local eq = MiniTest.expect.equality
local H = require("helpers")
local editor = require("calendric.editor")
local date = require("calendric.date")

local T = MiniTest.new_set()

T["quick-add syntax parsing"] = function()
  eq(editor.parse_quick("2026-11-02..05 13:00 Sprint 42 뮌가 이슈"), {
    title = "Sprint 42 뮌가 이슈", all_day = false, start = "2026-11-02T13:00", ["end"] = "2026-11-05T13:00",
  })
  eq(editor.parse_quick("2026-11-02 회의"), { title = "회의", all_day = true, start = "2026-11-02" })
  eq(editor.parse_quick("2026-11-02 9:00-10:30 a b").start, "2026-11-02T09:00")
  eq(editor.parse_quick("2026-11-02 9:00-10:30 a b")["end"], "2026-11-02T10:30")
  eq(editor.parse_quick("2026-11-30..2026-12-02 x")["end"], "2026-12-02")
  eq(editor.parse_quick("2026-11-30..12-02 x")["end"], "2026-12-02")
end

T["quick-add treats a midnight end as the next day"] = function()
  local ev = assert(editor.parse_quick("2026-12-31 23:00-00:00 Party"))
  eq(ev.start, "2026-12-31T23:00")
  eq(ev["end"], "2027-01-01T00:00")
  eq(editor.parse_quick("9999-12-31 23:00-00:00 Party"), nil)
end

T["quick-add errors"] = function()
  eq(select(1, editor.parse_quick("")), nil)
  eq(select(1, editor.parse_quick("2026-11-02")), nil) -- no title
  eq(select(1, editor.parse_quick("2026-13-02 x")), nil)
  eq(select(1, editor.parse_quick("2026-11-05..02 x")), nil) -- end < start
  eq(select(1, editor.parse_quick("2026-11-02 25:00 x")), nil)
end

local child = MiniTest.new_child_neovim()

local function start(setup_extra, preload, files)
  local dir = H.tmpdir()
  for name, content in pairs(files or {}) do
    H.write(dir .. "/default/" .. name, content)
  end
  if preload then
    H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = preload }))
  end
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup(vim.tbl_deep_extend("force", { storage = { dir = %q }, timezone = "Asia/Seoul" }, %s))
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir, setup_extra or "{}"))
  return dir
end

local function nevents()
  return child.lua_get([[vim.tbl_count(require("calendric").session.model.events)]])
end

T["commands: add / undo"] = function()
  local dir = start()
  child.cmd("Calendric add 2026-11-24..26 13:00 점심 약속")
  eq(nevents(), 1)
  assert(H.read(dir .. "/default/2026.json"):find("점심 약속", 1, true))
  child.cmd("Calendric add bad")
  eq(nevents(), 1)
  child.type_keys("u")
  eq(nevents(), 0)
  assert(not H.read(dir .. "/default/2026.json"):find("점심", 1, true))
  child.cmd("Calendric add 2026-11-24 a")
  child.cmd("Calendric add 2026-11-24 b")
  child.type_keys("u", "u")
  eq(nevents(), 0)
  child.stop()
end

T["undo loads the history step's file after reloading a different year"] = function()
  local dir = start()
  child.cmd("Calendric add 2030-03-05 Far")
  child.type_keys("R", "u")
  eq(child.lua_get("_G.last_msg"), "calendric: undone")
  assert(not H.read(dir .. "/default/2030.json"):find("Far", 1, true))
  child.type_keys("<C-r>")
  assert(H.read(dir .. "/default/2030.json"):find("Far", 1, true))
  child.stop()
end

T["redo: <C-r> reapplies after undo, cleared on a new change"] = function()
  start()
  child.cmd("Calendric add 2026-11-24 a")
  child.cmd("Calendric add 2026-11-24 b")
  eq(nevents(), 2)
  child.type_keys("u", "u")
  eq(nevents(), 0)
  child.type_keys("<C-r>")
  eq(nevents(), 1)
  child.type_keys("<C-r>")
  eq(nevents(), 2)
  child.type_keys("u")
  eq(nevents(), 1)
  child.cmd("Calendric add 2026-11-24 c")
  child.type_keys("<C-r>")
  eq(nevents(), 2)
  child.stop()
end

T["today: today is centered on screen after moving"] = function()
  start()
  child.lua([[vim.cmd("Calendric goto 2026-03-02") ]])
  child.lua([[require("calendric.actions").today()]])
  local r = child.lua_get([[(function()
    local s = require("calendric").session
    local p = s.locate(require("calendric.cursor").jdn(s.cursor))
    local top = vim.fn.getwininfo(s.win)[1].topline - 1
    return { p.row - top, vim.api.nvim_win_get_height(s.win) }
  end)()]])
  local rel, h = r[1], r[2]
  assert(math.abs(rel - h / 2) <= h / 4, "today not centered: " .. rel .. "/" .. h)
  child.stop()
end

-- Contents and titles of open float windows
local function floats()
  return child.lua_get([[(function()
    local o = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      local c = vim.api.nvim_win_get_config(w)
      if c.relative ~= "" then
        local t = c.title and c.title[1] and c.title[1][1] or ""
        o[#o + 1] = { title = t, lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false) }
      end
    end
    return o
  end)()]])
end

T["delete confirmation dialog: y deletes, n/<Esc> cancels, undo restores"] = function()
  local dir = start("{}", { { id = "A", title = "등산", start = "2026-11-24" } })
  child.lua([[vim.ui.select = function() error("vim.ui.select not expected") end]])
  child.type_keys("x")
  local f = floats()
  eq(#f, 1)
  eq(f[1].title, " Delete ")
  assert(table.concat(f[1].lines, "\n"):find("Delete '등산'?", 1, true), vim.inspect(f[1].lines))
  child.type_keys("n")
  eq(#floats(), 0)
  eq(nevents(), 1)
  child.type_keys("x", "<Esc>")
  eq(#floats(), 0)
  eq(nevents(), 1)
  child.type_keys("x", "y")
  eq(#floats(), 0)
  eq(nevents(), 0)
  assert(not H.read(dir .. "/default/2026.json"):find("등산", 1, true))
  child.type_keys("u")
  eq(nevents(), 1)
  assert(H.read(dir .. "/default/2026.json"):find("등산", 1, true))
  child.stop()
end

T["delete: read-only events on the same date are not offered, the writable one is confirmed directly"] = function()
  local dir = H.tmpdir()
  local hol = vim.json.encode({ version = 1, year = 2026, events = { { id = "H", title = "HolidayMarker", start = "2026-11-24", updated = "x" } } })
  H.write(dir .. "/holidays/2026.json", hol)
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "A", title = "PersonalTask", start = "2026-11-24", updated = "x" },
  } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir))
  child.lua([[vim.ui.select = function() error("vim.ui.select not expected") end]])
  child.type_keys("x")
  local f = floats()
  eq(#f, 1)
  assert(table.concat(f[1].lines, "\n"):find("Delete 'PersonalTask'?", 1, true), vim.inspect(f[1].lines))
  child.type_keys("y")
  eq(child.lua_get([[vim.tbl_keys(require("calendric").session.model.events)]]), { "H" })
  eq(H.read(dir .. "/holidays/2026.json"), hol)
  -- only the read-only event left: nothing to delete
  child.type_keys("x")
  eq(#floats(), 0)
  assert(child.lua_get("_G.last_msg"):find("no editable events", 1, true))
  eq(child.lua_get([[vim.tbl_keys(require("calendric").session.model.events)]]), { "H" })
  child.stop()
end

T["confirm_delete=false: deletes without a prompt"] = function()
  start("{ confirm_delete = false }", { { id = "A", title = "등산", start = "2026-11-24" } })
  child.lua([[vim.ui.select = function() error("no prompt expected") end]])
  child.type_keys("x")
  eq(#floats(), 0)
  eq(nevents(), 0)
  child.stop()
end

T["multiple events: delete after selecting with <Tab>, undo of edits"] = function()
  start("{ confirm_delete = false }", { { id = "A", title = "a", start = "2026-11-24" }, { id = "B", title = "b", start = "2026-11-24" } })
  child.type_keys("<Tab>", "<Tab>", "x")
  eq(child.lua_get([[vim.tbl_keys(require("calendric").session.model.events)]]), { "A" })
  child.stop()
end

T["<Tab>: cycles the event selection only in the month view, does nothing in the week/day views"] = function()
  start("{}", { { id = "A", title = "a", start = "2026-11-24" }, { id = "B", title = "b", start = "2026-11-24" } })
  local function idx() return child.lua_get([[require("calendric").session.cursor.event_idx]]) end
  child.type_keys("<Tab>")
  eq(idx(), 1)
  child.type_keys("<S-Tab>")
  eq(idx(), 2)
  for _, key in ipairs({ "gw", "gd" }) do
    child.type_keys(key)
    local before = { idx(), child.lua_get([[require("calendric").session.cursor.date]]), child.api.nvim_get_current_buf() }
    child.type_keys("<Tab>", "<S-Tab>", "<Tab>")
    eq({ idx(), child.lua_get([[require("calendric").session.cursor.date]]), child.api.nvim_get_current_buf() }, before)
  end
  child.stop()
end

T["count movement: 2j is 2 weeks later, 3k 3 weeks earlier, 3l 3 days later, 2h 2 days earlier, 1 cell without count"] = function()
  start("{}")
  local function cur() return child.lua_get([[require("calendric").session.cursor.date]]) end
  child.type_keys("2j")
  eq(cur(), "2026-12-08")
  child.type_keys("3k")
  eq(cur(), "2026-11-17")
  child.type_keys("3l")
  eq(cur(), "2026-11-20")
  child.type_keys("2h")
  eq(cur(), "2026-11-18")
  child.type_keys("j")
  eq(cur(), "2026-11-25")
  child.stop()
end

T["count movement: ]m [m ]y [y repeat count times from the original day, out-of-range years do not move"] = function()
  start("{}")
  local function cur() return child.lua_get([[require("calendric").session.cursor.date]]) end
  child.type_keys("2]m")
  eq(cur(), "2027-01-24")
  child.type_keys("3[y")
  eq(cur(), "2024-01-24")
  child.type_keys("[m")
  eq(cur(), "2023-12-24")
  child.cmd("Calendric goto 2028-01-31")
  child.type_keys("2]m")
  eq(cur(), "2028-03-31") -- not clamped to Feb 29 on the way
  child.type_keys("2]y")
  eq(cur(), "2030-03-31")
  child.type_keys("9999]y")
  eq(cur(), "2030-03-31")
  child.stop()
end

T["undo / redo: a message tells that a change was undone/redone"] = function()
  start()
  child.cmd("Calendric add 2026-11-24 a")
  child.lua("_G.last_msg = nil")
  child.type_keys("u")
  eq(child.lua_get("_G.last_msg"), "calendric: undone")
  child.type_keys("<C-r>")
  eq(child.lua_get("_G.last_msg"), "calendric: redone")
  child.stop()
end

T["saving to a hidden calendar warns that the event is not shown"] = function()
  start()
  child.lua([[require("calendric").session.store:set_hidden("default", true)]])
  child.cmd("Calendric add 2026-11-24 a")
  eq(nevents(), 1)
  eq(child.lua_get("_G.last_msg"), "calendric: saved to hidden calendar 'default' (gC to show it)")
  child.lua("_G.last_msg = nil")
  child.lua([[require("calendric").session.store:set_hidden("default", false)]])
  child.cmd("Calendric add 2026-11-24 b")
  eq(child.lua_get("_G.last_msg"), vim.NIL)
  child.stop()
end

T["<CR> edit: events of read-only calendars are excluded"] = function()
  local dir = H.tmpdir()
  H.write(dir .. "/work/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "z", title = "Readonly", start = "2026-11-24", updated = "2026-11-01T00:00:00Z" },
  } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", calendars = { work = { readonly = true } } })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir))
  local wins = child.lua_get("#vim.api.nvim_list_wins()")
  child.type_keys("<CR>")
  assert(child.lua_get("_G.last_msg"):find("editable", 1, true))
  eq(child.lua_get("#vim.api.nvim_list_wins()"), wins)
  child.stop()
end

T["moving to a year under an external lock does not block the screen, and events appear once released"] = function()
  local dir = start("{}", {}, {
    ["2031.json"] = vim.json.encode({ version = 1, year = 2031, events = {
      { id = "S", title = "Sync", start = "2031-06-12", updated = "x" },
    } }),
    ["2031.json.lock"] = vim.json.encode({ pid = 1, host = "other", time = os.date("!%Y-%m-%dT%H:%M:%SZ") }),
  })
  local t0 = vim.uv.hrtime()
  child.cmd("Calendric goto 2031-06-12")
  assert((vim.uv.hrtime() - t0) / 1e6 < 300, "goto must not block on lock")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2031-06-12")
  assert(not table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Sync", 1, true))
  assert(child.lua_get("_G.last_msg"):find("waiting", 1, true))
  os.remove(dir .. "/default/2031.json.lock")
  vim.uv.sleep(150)
  child.lua("vim.wait(100, function() return false end)")
  local txt = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  assert(txt:find("Sync", 1, true), txt)
  child.stop()
end

T["saving under an external lock first shows a waiting notice, then saves once when released"] = function()
  local dir = start("{}", {})
  child.lua("_G.msgs = {}; vim.notify = function(msg) _G.msgs[#_G.msgs + 1] = msg end")
  H.write(dir .. "/default/2026.json.lock", vim.json.encode({ pid = 1, host = "other", time = os.date("!%Y-%m-%dT%H:%M:%SZ") }))
  local p = vim.system({ "sh", "-c", "sleep 0.3; rm -f '" .. dir .. "/default/2026.json.lock'" })
  child.cmd("Calendric add 2026-11-25 Locked")
  p:wait()
  assert(vim.tbl_contains(child.lua_get("_G.msgs"), "calendric: waiting for sync lock..."), vim.inspect(child.lua_get("_G.msgs")))
  local _, n = H.read(dir .. "/default/2026.json"):gsub("Locked", "")
  eq(n, 1)
  eq(nevents(), 1)
  child.stop()
end

T["if undo / redo fails due to an external lock, it is kept and can be retried after release"] = function()
  local dir = start("{}", { { id = "K", title = "Keep", start = "2026-11-24", updated = "x" } })
  child.lua([[require("calendric.storage.lock").defaults.timeout_ms = 100]])
  child.cmd("Calendric add 2026-11-24 Undo target")
  eq(nevents(), 2)
  local lockfile = dir .. "/default/2026.json.lock"
  local function locked(key)
    H.write(lockfile, vim.json.encode({ pid = 1, host = "other", time = os.date("!%Y-%m-%dT%H:%M:%SZ") }))
    child.type_keys(key)
    assert(child.lua_get("_G.last_msg"):find("lock timeout", 1, true), child.lua_get("_G.last_msg"))
    os.remove(lockfile)
  end
  locked("u")
  eq(nevents(), 2)
  assert(H.read(dir .. "/default/2026.json"):find("Undo target", 1, true))
  child.type_keys("u")
  eq(nevents(), 1)
  local json = H.read(dir .. "/default/2026.json")
  assert(json:find("Keep", 1, true) and not json:find("Undo target", 1, true), json)
  locked("<C-r>")
  eq(nevents(), 1)
  child.type_keys("<C-r>")
  eq(nevents(), 2)
  assert(H.read(dir .. "/default/2026.json"):find("Undo target", 1, true))
  child.stop()
end

-- Selected dates
local function sel()
  return child.lua_get([[(function()
    local s = require("calendric").session
    local l = vim.tbl_map(require("calendric.date").format, vim.tbl_keys(s.vis and require("calendric.select").cover(s) or {}))
    table.sort(l)
    return l
  end)()]])
end

local function nmarks()
  return child.lua_get([[#vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_sel, 0, -1, {})]])
end

local function ids()
  return child.lua_get([[(function() local l = vim.tbl_keys(require("calendric").session.model.events); table.sort(l); return l end)()]])
end

-- Selection as { "date allday t1-t2" }
local function cover()
  return child.lua_get([[(function()
    local s, l = require("calendric").session, {}
    for j, c in pairs(require("calendric.select").cover(s)) do
      l[#l + 1] = require("calendric.date").format(j):sub(6) .. (c.allday and " all" or "") .. (c.t1 and (" " .. c.t1 .. "-" .. c.t2) or "")
    end
    table.sort(l)
    return l
  end)()]])
end

local function lines()
  return child.api.nvim_buf_get_lines(0, 0, 4, false)
end

T["visual: month view v extends/shrinks the range, ends with the same key/<Esc>"] = function()
  start()
  child.type_keys("v")
  eq(sel(), { "2026-11-24" })
  child.type_keys("2l")
  eq(sel(), { "2026-11-24", "2026-11-25", "2026-11-26" })
  eq(nmarks(), 3)
  child.type_keys("h")
  eq(sel(), { "2026-11-24", "2026-11-25" })
  child.type_keys("2h") -- to the opposite side of the start point
  eq(sel(), { "2026-11-23", "2026-11-24" })
  child.type_keys("v")
  eq(sel(), {})
  child.type_keys("v", "j", "<Esc>")
  eq(sel(), {})
  eq(nmarks(), 0)
  child.stop()
end

T["visual: month view V by week, <C-v> block, switching modes keeps the start point"] = function()
  start()
  child.type_keys("V")
  eq(sel(), { "2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", "2026-11-27", "2026-11-28", "2026-11-29" })
  child.type_keys("k")
  eq(#sel(), 14)
  child.type_keys("h", "<C-v>") -- 11-24 ~ 11-16
  eq(sel(), { "2026-11-16", "2026-11-17", "2026-11-23", "2026-11-24" })
  child.type_keys("v")
  eq(#sel(), 9)
  child.type_keys("gw") -- changing the view ends it
  eq(sel(), {})
  child.stop()
end

T["visual o: keeps the selection and moves the cursor to the other end to adjust that side; normal mode o has no mapping"] = function()
  local function cur()
    return child.lua_get([[(function()
      local c = require("calendric").session.cursor
      return c.date .. (c.slot and (" " .. c.slot) or "")
    end)()]])
  end
  for _, mode in ipairs({ "v", "V", "<C-v>" }) do
    start()
    child.type_keys(mode, "j", "l") -- 11-24 ~ 12-02
    local before = sel()
    child.type_keys("o")
    eq(child.bo.filetype, "calendric")
    eq({ cur(), sel() }, { "2026-11-24", before })
    child.type_keys("o")
    eq({ cur(), sel() }, { "2026-12-02", before })
    if mode == "v" then
      child.type_keys("o", "h")
      eq({ sel()[1], #sel() }, { "2026-11-23", #before + 1 })
      child.type_keys("<Esc>", "v", "2]y", "]y", "o") -- the start point that was off screen becomes visible again
      eq(cur(), "2026-11-23")
      eq(child.lua_get([[require("calendric").session.locate(require("calendric.date").parse_iso("2026-11-23")) ~= nil]]), true)
    end
    child.type_keys("<Esc>")
    eq(child.lua_get([[vim.fn.maparg("o", "n", false, true).buffer or 0]]), 0)
    child.type_keys("a")
    eq(child.bo.filetype, "calendric-edit")
    child.stop()
  end
  for _, view in ipairs({ "week", "day" }) do
    start(string.format("{ slot_minutes = 60, default_view = %q }", view))
    child.type_keys("j", "j", "v", "2j", "o")
    eq({ cur(), cover() }, { "2026-11-24 480", { "11-24 480-660" } })
    child.type_keys("j") -- shrink the upper end
    eq(cover(), { "11-24 540-660" })
    child.type_keys("<Esc>", "gg", "v", "l", "l", "l", "l", "l", "l", "o") -- start point on another week/day (all-day cell)
    eq({ cur(), #cover() }, { "2026-11-24", 7 })
    child.stop()
  end
end

T["visual: with hide_weekend, V/<C-v> exclude weekends, v includes weekends in between"] = function()
  start("{ hide_weekend = true }")
  child.type_keys("V")
  eq(#sel(), 5)
  child.type_keys("<Esc>", "$", "v", "l") -- Fri ~ next Mon
  eq(sel(), { "2026-11-27", "2026-11-28", "2026-11-29", "2026-11-30" })
  child.type_keys("<C-v>")
  eq(#sel(), 10)
  child.stop()
end

T["visual: visual keys only in visual mode, original keymaps restored afterwards"] = function()
  start("{ keymaps = { delete = { 'dd', 'x' } }, visual_keymaps = { visual_change_pick = false } }")
  local function map(lhs)
    return child.lua_get(string.format("vim.fn.maparg(%q, 'n', false, true).nowait or -1", lhs))
  end
  eq({ map("X"), map("d"), map("s") }, { -1, 0, -1 })
  child.type_keys("v")
  eq({ map("X"), map("d"), map("s") }, { 1, 1, -1 })
  child.type_keys("<Esc>")
  eq({ map("X"), map("d"), map("s") }, { -1, 0, -1 })
  child.type_keys("gd")
  eq(child.lua_get([[require("calendric").session.view]]), "day")
  child.stop()
end

local SPANS = {
  { id = "A", title = "a", start = "2026-11-24" },
  { id = "B", title = "b", start = "2026-11-25T10:00", ["end"] = "2026-11-25T11:00" },
  { id = "S", title = "s", start = "2026-11-25", ["end"] = "2026-11-27" },
  { id = "C", title = "c", start = "2026-12-20" },
  { id = "R", title = "r", start = "2026-11-24", rrule = "FREQ=DAILY;COUNT=3" },
}

T["visual d / D: delete fully contained / overlapping without confirmation, one undo restores"] = function()
  start("{}", SPANS) -- does not ask even with confirm_delete = true
  child.lua([[vim.ui.select = function() error("no prompt expected") end]])
  local all = ids()
  child.type_keys("v", "l", "d")
  eq(sel(), {})
  eq(ids(), { "C", "R@2026-11-26", "S" })
  eq(child.lua_get([[require("calendric").session.view]]), "month")
  child.type_keys("u")
  eq(ids(), all)
  child.type_keys("v", "h", "D") -- 11-25 ~ 11-24
  eq(ids(), { "C", "R@2026-11-26" })
  child.type_keys("u")
  eq(ids(), all)
  child.type_keys("d", "<Esc>") -- visual has ended, so this waits for an operator -> cancel
  eq(ids(), all)
  child.stop()
end

T["visual x / X: deletes only the events picked in the picker, kept if cancelled"] = function()
  start("{}", SPANS)
  local all = ids()
  child.type_keys("v", "l", "x")
  local l = child.api.nvim_buf_get_lines(0, 0, -1, false)
  eq(#l, 4) -- A, B, two R occurrences (S excluded)
  child.type_keys("q")
  eq(ids(), all)
  child.type_keys("x")
  child.type_keys("<Space>", "j", "j", "<Space>") -- first and third
  local picked = child.lua_get([[vim.tbl_count(vim.tbl_filter(function(x) return x:find("[x]", 1, true) end, vim.api.nvim_buf_get_lines(0, 0, -1, false)))]])
  eq(picked, 2)
  child.type_keys("<CR>")
  eq(#ids(), #all - 2)
  eq(sel(), {})
  child.type_keys("u")
  eq(ids(), all)
  child.type_keys("v", "X") -- 11-25: includes the overlapping S
  l = child.api.nvim_buf_get_lines(0, 0, -1, false)
  eq(#l, 3)
  for i, line in ipairs(l) do
    if line:find(" s ", 1, true) then
      child.api.nvim_win_set_cursor(0, { i, 0 })
    end
  end
  child.type_keys("<CR>") -- current line if nothing is marked
  eq(vim.tbl_contains(ids(), "S"), false)
  eq(#ids(), #all - 1)
  child.stop()
end

T["keymaps: in normal mode a adds, i edits, e has no mapping. In visual a/i are blocked and user settings take precedence"] = function()
  local event = { { id = "A", title = "a", start = "2026-11-24" } }
  start("{}", event)
  eq(child.lua_get([[vim.fn.maparg("e", "n", false, true).buffer or 0]]), 0)
  child.type_keys("v", "l")
  local before = sel()
  for _, key in ipairs({ "a", "i" }) do
    child.type_keys(key)
    eq({ child.bo.filetype, sel() }, { "calendric", before })
  end
  child.type_keys("<Esc>", "h", "a")
  eq({ child.bo.filetype, lines()[1] }, { "calendric-edit", "title: " })
  child.type_keys("q", "i")
  eq({ child.bo.filetype, lines()[1] }, { "calendric-edit", "title: a" })
  child.stop()
  start("{ visual_keymaps = { visual_add = 'a' } }", event)
  child.type_keys("v", "l", "a")
  eq({ child.bo.filetype, lines()[3] }, { "calendric-edit", "end:   2026-11-25" })
  child.stop()
end

T["visual A/I: filled with the selection's start/end dates, one event per span for multiple spans"] = function()
  start()
  child.lua([[vim.ui.input = function(o, cb) cb("회의") end]])
  child.type_keys("v", "2h", "A")
  eq({ lines()[2], lines()[3], lines()[4]:sub(1, 9) }, { "start: 2026-11-22", "end:   2026-11-24", "location:" })
  child.type_keys("q")
  eq(sel(), {})
  child.type_keys("<C-v>", "j", "h", "I") -- Sat/Sun columns, 2 weeks
  eq(nevents(), 2)
  local got = child.lua_get([[(function()
    local l = {}
    for _, e in pairs(require("calendric").session.model.events) do l[#l + 1] = e.start .. " " .. e["end"] end
    table.sort(l)
    return l
  end)()]])
  eq(got, { "2026-11-21 2026-11-22", "2026-11-28 2026-11-29" })
  child.type_keys("u")
  eq(nevents(), 0)
  child.stop()
end

T["visual c / C: saving replaces all contained / overlapping events (one undo), kept if cancelled"] = function()
  start("{}", SPANS)
  local all = ids()
  child.type_keys("v", "l", "c")
  eq({ lines()[2], lines()[3] }, { "start: 2026-11-24", "end:   2026-11-25" })
  child.type_keys("q")
  eq(ids(), all)
  for _, c in ipairs({ { "c", true }, { "C", false } }) do
    child.cmd("Calendric goto 2026-11-24")
    child.type_keys("v", "l", c[1])
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: new" })
    child.cmd("write")
    local got = ids()
    eq(#got, c[2] and 4 or 3) -- C, R@26, the new event (c also leaves S)
    eq(vim.tbl_contains(got, "A") or vim.tbl_contains(got, "B"), false)
    eq(vim.tbl_contains(got, "S"), c[2])
    child.type_keys("u")
    eq(ids(), all)
  end
  child.stop()
end

T["visual s / S: replaces only the picked contained / overlapping events, just adds if there are none"] = function()
  start("{}", SPANS)
  local all = ids()
  for _, c in ipairs({ { "s", 2 }, { "S", 3 } }) do
    child.cmd("Calendric goto 2026-11-25")
    child.type_keys("v", c[1])
    local l = child.api.nvim_buf_get_lines(0, 0, -1, false)
    eq(#l, c[2]) -- B, R@25 (uppercase includes S)
    child.type_keys("q") -- cancel the picker: no edit window opens and the selection is kept
    eq(child.bo.filetype, "calendric")
    eq(sel(), { "2026-11-25" })
    child.type_keys(c[1])
    for i, line in ipairs(l) do
      if line:find(c[1] == "s" and " b " or " s ", 1, true) then
        child.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
    child.type_keys("<CR>")
    eq({ lines()[2], lines()[3] }, { "start: 2026-11-25", "end:   2026-11-25" })
    eq(sel(), {})
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: new" })
    child.cmd("write")
    local got = ids()
    eq(#got, #all)
    eq(vim.tbl_contains(got, "B"), c[1] == "S")
    eq(vim.tbl_contains(got, "S"), c[1] == "s")
    child.type_keys("u")
    eq(ids(), all)
  end
  child.cmd("Calendric goto 2026-11-10")
  child.type_keys("v", "s")
  eq(child.bo.filetype, "calendric-edit")
  child.type_keys("q") -- once visual ends, the s mapping is gone
  eq(child.lua_get([[vim.fn.maparg("s", "n", false, true).buffer or 0]]), 0)
  child.stop()
end

T["visual s: for a block, deletes the picked events and adds one per span"] = function()
  start("{}", SPANS)
  local all = ids()
  child.lua([[vim.ui.input = function(o, cb) cb("회의") end]])
  child.type_keys("<C-v>", "j", "s", "<CR>") -- 11-24, 12-01: only the first line deleted
  eq(#ids(), #all + 1)
  child.type_keys("u")
  eq(ids(), all)
  child.stop()
end

T["visual: finds events even when the selection reaches off-screen years"] = function()
  local dir = start("{}", { { id = "A", title = "a", start = "2026-11-24" } })
  H.write(dir .. "/default/2027.json", vim.json.encode({ version = 1, year = 2027, events = { { id = "Z", title = "z", start = "2027-06-15", updated = "x" } } }))
  child.type_keys("v", "]y", "]y", "d")
  eq(ids(), {})
  child.stop()
end

T["visual: week view time slot selection (v continuous / V lines / <C-v> block)"] = function()
  start("{ slot_minutes = 60, default_view = 'week' }")
  child.type_keys("j", "j", "v") -- 08:00
  eq(cover(), { "11-24 480-540" })
  child.type_keys("2j")
  eq(cover(), { "11-24 480-660" })
  eq(nmarks(), 3)
  child.type_keys("k")
  eq(nmarks(), 2)
  child.type_keys("2l") -- 11-24 08:00 ~ 11-26 10:00
  eq(cover(), { "11-24 480-1440", "11-25 all 0-1440", "11-26 0-600" })
  child.type_keys("<C-v>")
  eq(cover(), { "11-24 480-600", "11-25 480-600", "11-26 480-600" })
  eq(nmarks(), 6)
  child.type_keys("V")
  eq(#cover(), 7)
  eq(nmarks(), 14)
  child.type_keys("<Esc>", "gg", "v", "h") -- between all-day cells
  eq(cover(), { "11-25 all", "11-26 all" })
  eq(nmarks(), 2)
  child.stop()
end

T["visual: in the week/day views A/c/s fill in the dates and start/end times"] = function()
  for _, view in ipairs({ "week", "day" }) do
    start(string.format("{ slot_minutes = 60, default_view = %q }", view), {
      { id = "B", title = "b", start = "2026-11-24T08:00", ["end"] = "2026-11-24T09:00" },
    })
    child.type_keys("j", "j", "v", "j", "A")
    eq({ lines()[2], lines()[3], lines()[4] }, { "start: 2026-11-24", "end:   2026-11-24", "time:  08:00-10:00" })
    child.type_keys("q")
    child.type_keys("v", "k", "s", "<CR>") -- confirm b in the picker
    eq(lines()[4], "time:  08:00-10:00")
    child.type_keys("q")
    child.type_keys("v", "j", "c")
    eq(lines()[4], "time:  08:00-10:00")
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: new" })
    child.cmd("write")
    eq(nevents(), 1)
    eq(vim.tbl_contains(ids(), "B"), false)
    child.stop()
  end
  start("{ slot_minutes = 60, default_view = 'week' }")
  child.type_keys("j", "j", "v", "l", "A") -- time spanning several days
  eq({ lines()[2], lines()[3], lines()[4] }, { "start: 2026-11-24", "end:   2026-11-25", "time:  08:00-09:00" })
  child.type_keys("q")
  child.lua([[vim.ui.input = function(o, cb) cb("회의") end]])
  child.type_keys("<C-v>", "h", "A") -- block: one per day
  eq(nevents(), 2)
  child.stop()
end

T["visual: in the week/day views d/D/x/X contain/overlap by time, all-day events only via all-day cells"] = function()
  local evs = {
    { id = "A", title = "a", start = "2026-11-24" },
    { id = "B", title = "b", start = "2026-11-24T08:00", ["end"] = "2026-11-24T09:00" },
    { id = "C", title = "c", start = "2026-11-24T09:30", ["end"] = "2026-11-24T11:00" },
  }
  for _, view in ipairs({ "week", "day" }) do
    start(string.format("{ slot_minutes = 60, default_view = %q }", view), evs)
    child.type_keys("j", "j", "v", "j", "d") -- 08:00 ~ 10:00
    eq(ids(), { "A", "C" })
    child.type_keys("u", "v", "k", "D")
    eq(ids(), { "A" })
    child.type_keys("u", "v", "j", "x")
    eq(#child.api.nvim_buf_get_lines(0, 0, -1, false), 1)
    child.type_keys("q", "X")
    eq(#child.api.nvim_buf_get_lines(0, 0, -1, false), 2)
    child.type_keys("q", "<Esc>", "gg", "v", "d")
    eq(ids(), { "B", "C" })
    child.stop()
  end
end

-- Model events as "title start[ end]" (2026- omitted, sorted)
local function events()
  return child.lua_get([[(function()
    local l = {}
    for _, e in pairs(require("calendric").session.model.events) do
      l[#l + 1] = e.title .. " " .. e.start:gsub("^2026%-", "") .. (e["end"] and (" " .. e["end"]:gsub("^2026%-", "")) or "")
    end
    table.sort(l)
    return l
  end)()]])
end

local function goto_day(d)
  child.cmd("Calendric goto 2026-" .. d)
end

T["operator d: ranges per motion in the month view (exclusive / inclusive / linewise / count)"] = function()
  local evs = {}
  for d = 8, 30 do -- 11-16 (Mon)~11-22 (Sun), 11-23 (Mon)~11-29 (Sun), 11-30 (Mon)
    evs[#evs + 1] = { id = string.format("%02d", d), title = "e", start = string.format("2026-11-%02d", d) }
  end
  start("{}", evs)
  child.lua([[vim.ui.select = function() error("no prompt expected") end]])
  local function removed(...)
    goto_day("11-25") -- Wed
    child.type_keys(...)
    local left, out = {}, {}
    for _, id in ipairs(ids()) do
      left[id] = true
    end
    for d = 8, 30 do
      local id = string.format("%02d", d)
      out[#out + 1] = not left[id] and id or nil
    end
    if #out > 0 then
      assert(child.lua_get("_G.last_msg"):find("deleted " .. #out .. " event", 1, true))
      child.type_keys("u")
    end
    eq(#ids(), 23)
    return #out == 0 and "" or out[1] .. "-" .. out[#out] .. " " .. #out
  end
  eq(removed("d", "l"), "25-25 1")
  eq(removed("d", "3", "l"), "25-27 3")
  eq(removed("2", "d", "2", "l"), "25-28 4")
  eq(removed("d", "h"), "24-24 1")
  eq(removed("d", "$"), "25-29 5")
  eq(removed("d", "0"), "23-24 2")
  eq(removed("d", "^"), "23-24 2")
  eq(removed("d", "d"), "23-29 7")
  eq(removed("d", "k"), "16-29 14")
  eq(removed("d", "j"), "23-30 8")
  eq(removed("2", "d", "d"), "23-30 8")
  eq(removed("d", "[", "m"), "08-24 17")
  eq(removed("D", "D"), "23-29 7")
  for _, keys in ipairs({ { "d", "<Esc>" }, { "d", "<C-c>" }, { "d", "D" }, { "d", "G" }, { "d", "g", "g" }, { "d", "[", "x" }, { "d", "z" } }) do
    eq(removed(unpack(keys)), "")
  end
  child.type_keys("l") -- after cancelling, moves as usual
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-26")
  child.stop()
end

T["operator d: counts apply to the month/year motions"] = function()
  local function ev(id, d)
    return { id = id, title = "e", start = d }
  end
  start("{}", { ev("a", "2026-01-31"), ev("b", "2026-03-28"), ev("c", "2026-03-30"), ev("d", "2026-09-24"), ev("e", "2026-09-25"), ev("f", "2026-11-24"), ev("g", "2026-11-25") }, {
    ["2027.json"] = vim.json.encode({ version = 1, year = 2027, events = { ev("h", "2027-01-24"), ev("i", "2027-01-25"), ev("j", "2027-11-24"), ev("k", "2027-11-25") } }),
  })
  local all = ids()
  local function removed(day, ...)
    child.cmd("Calendric goto " .. day)
    child.type_keys(...)
    local left, out = {}, {}
    for _, id in ipairs(ids()) do
      left[id] = true
    end
    for _, id in ipairs(all) do
      out[#out + 1] = not left[id] and id or nil
    end
    if #out > 0 then
      child.type_keys("u")
    end
    eq(ids(), all)
    return table.concat(out)
  end
  eq(removed("2026-11-25", "d", "2", "[", "m"), "ef") -- 09-25 ~ 11-24
  eq(removed("2026-11-25", "2", "d", "]", "m"), "gh") -- 11-25 ~ 2027-01-24
  eq(removed("2026-11-25", "d", "2", "]", "y"), "ghijk") -- 11-25 ~ 2028-11-24
  eq(removed("2026-11-25", "d", "[", "y"), "abcdef") -- 2025-11-25 ~ 11-24
  eq(removed("2026-01-31", "d", "2", "]", "m"), "abc") -- 01-31 ~ 03-30 (no clamping to 02-28 on the way)
  child.stop()
end

T["operator d / D: fully contained / overlapping, does not cross hidden weekends"] = function()
  start("{ hide_weekend = true }", {
    { id = "A", title = "a", start = "2026-11-27", ["end"] = "2026-11-28" }, -- Fri-Sat
    { id = "B", title = "b", start = "2026-11-26", ["end"] = "2026-12-01" }, -- Thu-next Tue
  })
  goto_day("11-27")
  child.type_keys("d", "l")
  eq(ids(), { "A", "B" })
  child.type_keys("d", "d")
  eq(ids(), { "A", "B" })
  child.type_keys("D", "l")
  eq(ids(), {})
  child.type_keys("u", "D", "D")
  eq(ids(), {})
  child.type_keys("u", "c", "l")
  eq({ lines()[2], lines()[3] }, { "start: 2026-11-27", "end:   2026-11-27" })
  child.stop()
end

T["operator c / C: opens filled with the range and replaces on save"] = function()
  start("{}", SPANS)
  local all = ids()
  for _, c in ipairs({ { "c", true }, { "C", false } }) do
    goto_day("11-25")
    child.type_keys(c[1], "l")
    eq({ lines()[2], lines()[3] }, { "start: 2026-11-25", "end:   2026-11-25" })
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: new" })
    child.cmd("write")
    eq(vim.tbl_contains(ids(), "B"), false)
    eq(vim.tbl_contains(ids(), "S"), c[2])
    child.type_keys("u")
    eq(ids(), all)
  end
  child.type_keys("c", "c")
  eq({ lines()[2], lines()[3] }, { "start: 2026-11-23", "end:   2026-11-29" })
  child.type_keys("q")
  eq(ids(), all)
  child.stop()
end

T["operators: slot-based in the week/day views, never beyond the visible dates"] = function()
  local evs = {}
  for _, d in ipairs({ 22, 23, 24, 25, 29, 30 }) do
    for _, h in ipairs({ 8, 9 }) do
      evs[#evs + 1] = { id = d .. "-" .. h, title = "e", start = string.format("2026-11-%dT%02d:00", d, h), ["end"] = string.format("2026-11-%dT%02d:00", d, h + 1) }
    end
  end
  local all
  local function removed(...)
    child.type_keys(...)
    local left = ids()
    local out = vim.tbl_filter(function(id)
      return not vim.tbl_contains(left, id)
    end, all)
    if #out > 0 then
      child.type_keys("u")
    end
    eq(ids(), all)
    return out
  end
  start("{ slot_minutes = 60, default_view = 'week' }", evs)
  child.type_keys("j", "j") -- 11-24 (Tue) 08:00
  all = ids()
  eq(removed("d", "l"), { "24-8" })
  eq(removed("d", "9", "l"), { "24-8", "25-8", "29-8" })
  eq(removed("d", "$"), { "24-8", "25-8", "29-8" })
  eq(removed("d", "0"), { "23-8" })
  eq(removed("d", "9", "h"), { "23-8" })
  eq(removed("d", "d"), { "23-8", "24-8", "25-8", "29-8" })
  eq(#removed("d", "j"), 8)
  eq(#removed("2", "d", "d"), 8)
  eq(#removed("d", "G"), 8)
  eq(#removed("d", "g", "g"), 4)
  eq(removed("d", "]", "m"), {})
  child.type_keys("k", "k")
  eq(removed("d", "k"), {}) -- cannot go up from the top
  child.stop()
  start("{ slot_minutes = 60, default_view = 'day' }", evs)
  child.type_keys("j", "j")
  all = ids()
  eq(removed("d", "d"), { "24-8" })
  eq(removed("d", "9", "l"), { "24-8" })
  eq(removed("d", "$"), { "24-8" })
  eq(removed("d", "0"), {})
  eq(removed("d", "h"), {})
  eq(removed("d", "j"), { "24-8", "24-9" })
  child.stop()
  -- Events longer than the slot are not deleted by d but are by D
  start("{ slot_minutes = 30, default_view = 'week' }", { evs[5] })
  child.type_keys("j", "j", "j")
  all = ids()
  eq(removed("d", "l"), {})
  eq(removed("D", "l"), { "24-8" })
  child.stop()
end

T["paste: an event in another time zone across a DST boundary also lands on the chosen date"] = function()
  start("{}", { { id = "A", title = "a", start = "2026-03-07T10:30", ["end"] = "2026-03-07T10:45", tz = "America/New_York" } })
  goto_day("03-08")
  child.type_keys("d", "l")
  goto_day("03-09")
  child.type_keys("p")
  eq(child.lua_get([[(function()
    for _, i in pairs(require("calendric").session.model.info) do return i.ds .. " " .. i.de end
  end)()]]), "2026-03-09T00:30 2026-03-09T00:45")
  child.stop()
end

T["paste: the second occurrence of a repeated time keeps the displayed start and end"] = function()
  local dir = start("{}", {
    { id = "A", title = "a", start = "2026-10-31T02:45", ["end"] = "2026-10-31T03:00", tz = "America/New_York" },
  })
  child.cmd("Calendric goto 2026-10-31")
  child.type_keys("v", "y", "l", "p")
  child.cmd("Calendric goto 2026-11-02")
  child.type_keys("p")
  local function spans()
    return child.lua_get([[(function()
      local s, spans = require("calendric").session, {}
      for _, e in pairs(s.model.events) do
        local _, _, _, _, ds, de = s.model:span(e)
        spans[ds] = { de, e.tz, e.start }
      end
      return spans
    end)()]])
  end
  local expected = {
    ["2026-10-31T15:45"] = { "2026-10-31T16:00", "America/New_York", "2026-10-31T02:45" },
    ["2026-11-01T15:45"] = { "2026-11-01T16:00", "UTC", "2026-11-01T06:45" },
    ["2026-11-02T15:45"] = { "2026-11-02T16:00", "America/New_York", "2026-11-02T01:45" },
  }
  eq(spans(), expected)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("Calendric")
    vim.cmd("Calendric goto 2026-11-02")
  ]], dir))
  eq(spans(), expected)
  child.stop()
end

T["paste: events deleted with d move with p, y copies (one undo)"] = function()
  start("{}", {
    { id = "A", title = "a", start = "2026-11-24" },
    { id = "B", title = "b", start = "2026-11-25T10:00", ["end"] = "2026-11-25T11:00" },
    { id = "X", title = "x", start = "2026-11-24", ["end"] = "2026-11-26", exdate = { "2026-11-25" } },
  })
  child.type_keys("p")
  assert(child.lua_get("_G.last_msg"):find("nothing to paste", 1, true))
  child.type_keys("d", "3", "l")
  eq(events(), {})
  goto_day("12-30")
  child.type_keys("p")
  assert(child.lua_get("_G.last_msg"):find("pasted 3", 1, true))
  eq(events(), { "a 12-30", "b 12-31T10:00 12-31T11:00", "x 12-30 2027-01-01" })
  eq(child.lua_get([[(function()
    for _, e in pairs(require("calendric").session.model.events) do if e.title == "x" then return e.exdate end end
  end)()]]), { "2026-12-31" })
  child.type_keys("u")
  eq(events(), {})
  child.type_keys("u")
  eq(ids(), { "A", "B", "X" }) -- restored with the original ids
  goto_day("11-24")
  child.type_keys("y", "l") -- only the fully contained a
  assert(child.lua_get("_G.last_msg"):find("yanked 1", 1, true))
  child.type_keys("l", "p", "l", "p") -- paste several times
  eq(#events(), 5)
  child.type_keys("u", "u", "h", "h", "Y", "l", "j", "p") -- the overlapping x too
  eq(events(), { "a 11-24", "a 12-01", "b 11-25T10:00 11-25T11:00", "x 11-24 11-26", "x 12-01 12-03" })
  child.stop()
end

T["paste: linewise (yy/V) keeps the weekday in the cursor's week"] = function()
  for _, keys in ipairs({ { "y", "y" }, { "V", "y" } }) do
    start("{}", { { id = "A", title = "a", start = "2026-11-24" }, { id = "B", title = "b", start = "2026-11-27" } })
    child.type_keys(unpack(keys))
    eq(sel(), {})
    goto_day("12-05") -- Sat
    child.type_keys("p")
    eq(events(), { "a 11-24", "a 12-01", "b 11-27", "b 12-04" })
    child.stop()
  end
end

T["paste: recurring occurrences become regular events, read-only events go to the default calendar, the originals are kept"] = function()
  local dir = H.tmpdir()
  H.write(dir .. "/work/2026.json", vim.json.encode({ version = 1, year = 2026, events = { { id = "z", title = "z", start = "2026-11-24", updated = "x" } } }))
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = {
    { id = "R", title = "r", start = "2026-11-23", rrule = "FREQ=DAILY;COUNT=2", updated = "x" },
  } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", calendars = { work = { readonly = true } } })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir))
  child.type_keys("y", "l", "j", "p")
  eq(events(), { "r 11-23", "r 11-24", "r 12-01", "z 11-24", "z 12-01" })
  local saved = vim.json.decode(H.read(dir .. "/default/2026.json")).events
  eq(#saved, 2)
  for _, ev in ipairs(saved) do
    eq({ ev.rrule, ev.parent, ev._occ, ev._orig, ev.id == "z" }, { nil, nil, nil, nil, false })
  end
  child.stop()
end

T["paste: a weekday-only occurrence pasted on a Saturday shows there, the original keeps skip_weekend"] = function()
  local dir = start("{}", nil, { ["recurring.json"] = vim.json.encode({ version = 1, events = {
    { id = "R", title = "r", start = "2026-11-27", rrule = "FREQ=DAILY;COUNT=10", skip_weekend = true, updated = "x" },
  } }) })
  goto_day("11-27") -- Friday
  child.type_keys("v", "y", "l", "p") -- paste on Saturday 11-28
  assert(child.lua_get("_G.last_msg"):find("pasted 1", 1, true))
  local saved = vim.json.decode(H.read(dir .. "/default/2026.json")).events
  eq(#saved, 1)
  eq({ saved[1].start, saved[1].rrule, saved[1].skip_weekend }, { "2026-11-28", nil, nil })
  local on_sat = child.lua_get([[vim.tbl_map(function(e) return e.title end,
    require("calendric").session.model:events_on(require("calendric.date").parse_iso("2026-11-28")))]])
  eq(on_sat, { "r" })
  local master = vim.json.decode(H.read(dir .. "/default/recurring.json")).events[1]
  eq({ master.rrule, master.skip_weekend }, { "FREQ=DAILY;COUNT=10", true })
  child.stop()
end

T["paste: counted standalone copies appear on Saturday and omit their source identifier"] = function()
  local dir = start("{}", {
    { id = "a", title = "Ship", start = "2026-11-27", skip_weekend = true, source = "google:abc123", updated = "x" },
  })
  goto_day("11-27")
  child.type_keys("v", "y", "l", "3", "p")
  local saved = vim.json.decode(H.read(dir .. "/default/2026.json")).events
  eq(#saved, 4)
  for _, ev in ipairs(saved) do
    if ev.id == "a" then
      eq({ ev.start, ev.source, ev.skip_weekend }, { "2026-11-27", "google:abc123", true })
    else
      eq({ ev.start, ev.source, ev.skip_weekend }, { "2026-11-28" })
    end
  end
  child.type_keys("u")
  eq(nevents(), 1)
  child.stop()
end

T["paste: in the week view the time moves to the start slot; all-day cells and the month view keep the time"] = function()
  start("{ slot_minutes = 60, default_view = 'week' }", {
    { id = "A", title = "a", start = "2026-11-24T08:15", ["end"] = "2026-11-24T08:45", tz = "Asia/Seoul" },
    { id = "N", title = "n", start = "2026-11-24T08:00", ["end"] = "2026-11-24T08:30", tz = "UTC" }, -- 17:00 KST
  })
  child.type_keys("j", "j", "y", "l", "l", "2j", "p") -- 11-25 10:00
  eq(events(), { "a 11-24T08:15 11-24T08:45", "a 11-25T10:15 11-25T10:45", "n 11-24T08:00 11-24T08:30" })
  child.type_keys("u", "gg", "p")
  eq(events()[2], "a 11-25T08:15 11-25T08:45")
  child.type_keys("u", "gm", "l", "p")
  eq(events()[2], "a 11-26T08:15 11-26T08:45")
  child.type_keys("u", "gw")
  goto_day("11-24")
  child.type_keys("11j", "y", "y", "k", "p") -- 17:00 line -> 16:00 (event in another time zone)
  eq(events(), { "a 11-24T08:15 11-24T08:45", "n 11-24T07:00 11-24T07:30", "n 11-24T08:00 11-24T08:30" })
  child.stop()
end

T["paste: a single event cut with x starts at the cursor, deleting a whole recurrence clears the register"] = function()
  start("{ confirm_delete = false, slot_minutes = 60, default_view = 'week' }", {
    { id = "A", title = "a", start = "2026-11-24T08:30", ["end"] = "2026-11-24T10:30" },
    { id = "R", title = "r", start = "2026-11-26", rrule = "FREQ=DAILY;COUNT=2" },
  })
  child.type_keys("j", "j", "j", "x", "l", "j", "p") -- cut at the 09:00 cell, paste at 11-25 10:00
  eq(events(), { "a 11-25T10:00 11-25T12:00", "r 11-26", "r 11-27" })
  child.lua([[vim.ui.select = function(items, o, cb) cb(items[3], 3) end]])
  goto_day("11-26")
  child.type_keys("x", "p")
  eq(events(), { "a 11-25T10:00 11-25T12:00" })
  assert(child.lua_get("_G.last_msg"):find("nothing to paste", 1, true))
  child.stop()
end

T["paste: visual p replaces contained events and puts the deleted ones in the register"] = function()
  start("{}", { { id = "A", title = "a", start = "2026-11-24" }, { id = "B", title = "b", start = "2026-11-26" } })
  child.type_keys("y", "l", "2l", "v", "l", "p")
  eq(sel(), {})
  eq(events(), { "a 11-24", "a 11-26" })
  goto_day("11-30")
  child.type_keys("p")
  eq(events(), { "a 11-24", "a 11-26", "b 11-30" })
  child.type_keys("u", "u")
  eq(ids(), { "A", "B" })
  child.stop()
end

T["paste: a linewise register pasted with visual p goes to the selection start"] = function()
  start("{}", { { id = "A", title = "a", start = "2026-12-08" }, { id = "B", title = "b", start = "2026-12-18" } })
  goto_day("12-08") -- Tue
  child.type_keys("y", "y")
  goto_day("12-18") -- Fri
  child.type_keys("v", "p")
  eq(events(), { "a 12-08", "a 12-18" })
  child.type_keys("u")
  goto_day("12-08")
  child.type_keys("y", "y")
  goto_day("12-18")
  child.type_keys("V", "p") -- linewise selection: keeps the weekday in the selected week
  eq(events(), { "a 12-08", "a 12-15" })
  child.stop()
end

T["paste: c puts the deleted events in the register only when saved"] = function()
  start("{}", { { id = "A", title = "a", start = "2026-11-24" } })
  child.type_keys("c", "l", "q", "p")
  assert(child.lua_get("_G.last_msg"):find("nothing to paste", 1, true))
  child.type_keys("c", "l")
  child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: new" })
  child.cmd("write")
  child.type_keys("l", "p")
  eq(events(), { "a 11-25", "new 11-24" })
  child.stop()
end

T["bulk operations: read-only events are excluded from deletion"] = function()
  local dir = H.tmpdir()
  H.write(dir .. "/work/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "z", title = "Second readonly", start = "2026-11-24", updated = "2026-11-01T00:00:00Z" },
  } }))
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "a", title = "First writable", start = "2026-11-24", updated = "2026-11-01T00:00:00Z" },
  } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", confirm_delete = false, calendars = { work = { readonly = true } } })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function(msg) _G.last_msg = msg end
  ]], dir))
  child.type_keys("v", "D")
  eq(ids(), { "z" })
  child.stop()
end

T["bulk operations: on rollback after a mid-way write failure, the restored events keep updated"] = function()
  local old = "2026-11-01T00:00:00Z"
  local dir = start("{ confirm_delete = false }", {
    { id = "a", title = "a", start = "2026-11-24", updated = old },
    { id = "b", title = "b", start = "2026-11-24", updated = old },
  })
  local function updated()
    local out = {}
    for _, ev in ipairs(vim.json.decode(H.read(dir .. "/default/2026.json")).events) do
      out[ev.id] = tostring(ev.deleted or false) .. " " .. ev.updated
    end
    return out
  end
  -- Make the second call of each method fail with an I/O error
  child.lua([[
    local st = require("calendric").session.store
    for _, name in ipairs({ "remove", "update" }) do
      local orig, n = st[name], 0
      st[name] = function(...)
        n = n + 1
        if n == 2 then
          return nil, "io error"
        end
        return orig(...)
      end
    end
  ]])
  child.type_keys("v", "d")
  assert(child.lua_get("_G.last_msg"):find("io error", 1, true))
  eq(nevents(), 2)
  eq(updated(), { a = "false " .. old, b = "false " .. old })
  child.stop()
end

T["bulk operations: delete / undo / redo write the year file once; a failed final write rolls everything back"] = function()
  local old = "2026-11-01T00:00:00Z"
  local dir = start("{ confirm_delete = false }", {
    { id = "a", title = "a", start = "2026-11-24", updated = old },
    { id = "b", title = "b", start = "2026-11-24", updated = old },
    { id = "c", title = "c", start = "2026-11-24", updated = old },
  })
  local path = dir .. "/default/2026.json"
  -- Count atomic writes (tmp file renamed over the year file); _G.fail_writes makes that many renames fail first
  child.lua([[
    _G.writes, _G.fail_writes = 0, 0
    local orig = vim.uv.fs_rename
    vim.uv.fs_rename = function(...)
      if _G.fail_writes > 0 then
        _G.fail_writes = _G.fail_writes - 1
        return nil, "EIO: io error"
      end
      _G.writes = _G.writes + 1
      return orig(...)
    end
  ]])
  local function writes()
    return child.lua_get("_G.writes")
  end
  child.type_keys("v", "d")
  eq(nevents(), 0)
  eq(writes(), 1)
  eq(#vim.json.decode(H.read(path)).events, 3) -- tombstones
  child.type_keys("u")
  eq(nevents(), 3)
  eq(writes(), 2)
  child.type_keys("<C-r>")
  eq(nevents(), 0)
  eq(writes(), 3)
  child.type_keys("u")
  eq(nevents(), 3)
  local before = H.read(path)
  -- The batch's single write fails: the deletion is undone in memory and the original contents are written back
  child.lua("_G.fail_writes = 1")
  child.type_keys("v", "d")
  assert(child.lua_get("_G.last_msg"):find("io error", 1, true), child.lua_get("_G.last_msg"))
  eq(nevents(), 3)
  eq(vim.json.decode(H.read(path)), vim.json.decode(before))
  eq(vim.fn.glob(dir .. "/default/*.lock"), "")
  -- A failed undo write keeps the undo step (it can be retried)
  child.type_keys("<Esc>", "v", "d") -- the failed delete left the selection active
  eq(nevents(), 0)
  child.lua("_G.fail_writes = 1")
  child.type_keys("u")
  assert(child.lua_get("_G.last_msg"):find("io error", 1, true), child.lua_get("_G.last_msg"))
  eq(nevents(), 0)
  child.type_keys("u")
  eq(nevents(), 3)
  child.stop()
end

T["week_start = 0: month/week view column order and 0/$ movement start on Sunday, default is Monday"] = function()
  for ws, want in pairs({ [0] = { "2026-11-22", "2026-11-28", "Sun.*Mon.*Sat" }, [1] = { "2026-11-23", "2026-11-29", "Mon.*Sat.*Sun" } }) do
    start(ws == 0 and "{ week_start = 0 }" or "{}")
    for _, key in ipairs({ "gm", "gw" }) do
      child.type_keys(key, "0")
      eq(child.lua_get([[require("calendric").session.cursor.date]]), want[1])
      child.type_keys("$")
      eq(child.lua_get([[require("calendric").session.cursor.date]]), want[2])
      local head = key == "gw" and child.wo.winbar
        or child.lua_get([[table.concat(vim.tbl_map(function(m)
          return table.concat(vim.tbl_map(function(c) return c[1] end, m[4].virt_text))
        end, vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })))]])
      assert(head:find(want[3]), head)
    end
    child.stop()
  end
end

T["keymaps: default d is nowait, with dd configured it waits as a prefix"] = function()
  local function nowait(lhs)
    return child.lua_get(string.format("vim.fn.maparg(%q, 'n', false, true).nowait", lhs))
  end
  start()
  eq(nowait("d"), 1)
  child.stop()
  start("{ keymaps = { delete = { 'dd', 'x' } } }")
  eq(nowait("d"), 0)
  eq(nowait("dd"), 1)
  child.stop()
end

T["keymaps: user overrides and disabling with false"] = function()
  start("{ keymaps = { new = { 'n' }, delete = false, next_month = 'J' } }")
  local function map(lhs)
    return child.lua_get(string.format("vim.fn.maparg(%q, 'n', false, true).buffer or 0", lhs))
  end
  eq(map("n"), 1)
  eq(map("a"), 0) -- default key replaced
  eq(map("o"), 0)
  eq(map("x"), 0)
  eq(map("dd"), 0)
  eq(map("J"), 1)
  eq(map("]m"), 0)
  eq(map("i"), 1) -- unspecified actions keep their defaults
  child.type_keys("J")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-12-24")
  child.stop()
end

T["goto command"] = function()
  start()
  local function cur()
    return child.lua_get([[require("calendric").session.cursor.date]])
  end
  child.cmd("Calendric goto 2027-02-03")
  eq(cur(), "2027-02-03")
  child.cmd("Calendric goto +3d")
  eq(cur(), "2026-11-27")
  child.cmd("Calendric goto 12-25")
  eq(cur(), "2026-12-25")
  child.cmd("Calendric goto bogus")
  eq(cur(), "2026-12-25")
  eq(child.fn.getcmdcompltype and true, true)
  eq(child.lua_get([[require("calendric").complete("g", "Calendric g")]]), { "goto" })
  child.stop()
end

T["weekend toggle and cursor snap"] = function()
  start()
  child.cmd("Calendric goto 2026-11-28") -- Sat
  child.type_keys("zw")
  eq(child.lua_get([[require("calendric.config").options.hide_weekend]]), true)
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-30")
  child.cmd("Calendric weekend")
  eq(child.lua_get([[require("calendric.config").options.hide_weekend]]), false)
  -- goto a weekend while weekends are hidden: switch to the day view and show that date
  child.type_keys("zw")
  child.cmd("Calendric goto 2026-12-05")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-12-05")
  eq(child.lua_get([[require("calendric").session.view]]), "day")
  child.stop()
end

T["weekend hiding: weekend day view → month view, then showing weekends restores the original date"] = function()
  start("{ hide_weekend = true }")
  local function cur()
    return child.lua_get([[require("calendric").session.cursor.date]])
  end
  child.cmd("Calendric goto 2026-11-28") -- Sat: day view
  eq(child.lua_get([[require("calendric").session.view]]), "day")
  child.type_keys("gm")
  eq(cur(), "2026-11-30")
  child.type_keys("zw")
  eq(cur(), "2026-11-28")
  -- Restored when returning to the day view too
  child.type_keys("zw")
  eq(cur(), "2026-11-30")
  child.type_keys("gd")
  eq(cur(), "2026-11-28")
  -- If the user moves, the remembered value is invalidated
  child.type_keys("gm", "l", "h", "zw")
  eq(cur(), "2026-11-30")
  child.stop()
end

T["view switching: gm/gw/gd switch to the same view from any view (including visual mode) and keep the date"] = function()
  start()
  local views = { gm = "month", gw = "week", gd = "day" }
  for from in pairs(views) do
    for to, view in pairs(views) do
      for _, visual in ipairs({ false, true }) do
        child.type_keys(from)
        if visual then
          child.type_keys("v")
        end
        child.type_keys(to)
        eq(child.lua_get([[require("calendric").session.view]]), view)
        eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-24")
        child.type_keys("<Esc>")
      end
    end
  end
  child.stop()
end

T["calendar visibility toggle (gC)"] = function()
  start("{}", { { id = "A", title = "등산", start = "2026-11-24" } })
  local function text()
    return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end
  assert(text():find("등산", 1, true))
  child.lua([[vim.ui.select = function(items, o, cb) cb(items[1]) end]])
  child.type_keys("gC")
  assert(not text():find("등산", 1, true))
  child.type_keys("gC")
  assert(text():find("등산", 1, true))
  child.stop()
end

T[":Calendric search quickfix: the time is shown in the display time zone like the date"] = function()
  start("{}", { { id = "A", title = "Remote sync", start = "2026-12-09T23:00", ["end"] = "2026-12-09T23:30", tz = "UTC" } })
  child.cmd("Calendric search Remote")
  local qf = child.fn.getqflist()
  eq(#qf, 1)
  assert(qf[1].text:find("2026-12-10 08:00", 1, true), qf[1].text)
  child.stop()
end

T[":Calendric search with no match shows a message and opens no quickfix window"] = function()
  start("{}", { { id = "A", title = "Remote sync", start = "2026-11-24" } })
  local win, nwins = child.api.nvim_get_current_win(), #child.api.nvim_list_wins()
  child.cmd("Calendric search zzzz")
  eq(child.lua_get("_G.last_msg"), "calendric: pattern not found: zzzz")
  eq(#child.api.nvim_list_wins(), nwins)
  eq(child.api.nvim_get_current_win(), win)
  child.stop()
end

-- Restart the child and open the calendar on an existing storage dir
local function reopen(dir, setup_extra)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup(vim.tbl_deep_extend("force", { storage = { dir = %q }, timezone = "Asia/Seoul" }, %s))
    vim.cmd("Calendric")
  ]], dir, setup_extra or "{}"))
end

local function view_flags()
  return child.lua_get([[{ view = require("calendric").session.view, panel = require("calendric").session.panel_on == true,
    hide_weekend = require("calendric.config").options.hide_weekend }]])
end

T["display flags (view, detail panel, weekend) are restored when reopening and after a restart"] = function()
  local dir = start()
  eq(view_flags(), { view = "month", panel = false, hide_weekend = false })
  child.type_keys("gw", "zp", "zw")
  eq(view_flags(), { view = "week", panel = true, hide_weekend = true })
  child.type_keys("gq")
  child.cmd("Calendric")
  eq(view_flags(), { view = "week", panel = true, hide_weekend = true })
  reopen(dir)
  eq(view_flags(), { view = "week", panel = true, hide_weekend = true })
  child.type_keys("gd", "zp", "zw")
  reopen(dir)
  eq(view_flags(), { view = "day", panel = false, hide_weekend = false })
  child.stop()
end

T["display flags: no saved state or an unreadable file opens with the configured defaults"] = function()
  local dir = H.tmpdir()
  reopen(dir, "{ default_view = 'week', hide_weekend = true }")
  eq(view_flags(), { view = "week", panel = false, hide_weekend = true })
  H.write(dir .. "/view.json", "not json")
  reopen(dir, "{ default_view = 'day' }")
  eq(view_flags(), { view = "day", panel = false, hide_weekend = false })
  H.write(dir .. "/view.json", vim.json.encode({ view = "year", panel = "yes", hide_weekend = 1 }))
  reopen(dir)
  eq(view_flags(), { view = "month", panel = false, hide_weekend = false })
  child.stop()
end

T[":Calendric timezone: temporarily changes the display time zone, with completion"] = function()
  local ny = { id = "ny1", title = "NY", start = "2026-03-08T01:30", ["end"] = "2026-03-08T02:00", tz = "America/New_York", calendar = "default" }
  start(nil, { ny })
  child.cmd("Calendric goto 2026-03-08")
  local function info()
    return child.lua_get([[require("calendric").session.model.info["ny1"] and { require("calendric").session.model.info["ny1"].time, require("calendric").session.model.display_tz }]])
  end
  eq(info(), { "15:30", "Asia/Seoul" })
  child.lua([[_G.last_msg = nil]])
  child.cmd("Calendric timezone America/New_York")
  eq(info(), { "01:30", "America/New_York" })
  assert(child.lua_get("_G.last_msg"):find("America/New_York", 1, true))
  -- Detail shows the display zone
  eq(child.lua_get([[require("calendric.view.day").detail(require("calendric").session.model, require("calendric").session.store, require("calendric").session.model.events["ny1"], { local_tz = require("calendric.tz").local_zone() })[2] ]]), "01:30-02:00 EST") -- 01:30 is before that day's DST switch
  -- Unknown zone: error, unchanged
  child.cmd("Calendric timezone Mars/Base")
  assert(child.lua_get("_G.last_msg"):find("unknown time zone", 1, true))
  eq(info(), { "01:30", "America/New_York" })
  -- New events are stored in the configured/OS zone; the times typed are display-zone times
  child.cmd("Calendric add 2026-03-09 09:00 x")
  eq(child.lua_get([[(function() for _, e in pairs(require("calendric").session.model.events) do if e.title == "x" then return { e.tz, e.start } end end end)()]]), { "Asia/Seoul", "2026-03-09T22:00" })
  -- No argument: back to the configured/OS zone
  child.cmd("Calendric timezone")
  eq(info(), { "15:30", "Asia/Seoul" })
  -- Completion
  local c = child.lua_get([[require("calendric").complete("America/New_", "Calendric timezone America/New_")]])
  eq(vim.tbl_contains(c, "America/New_York"), true)
  eq(vim.tbl_contains(child.lua_get([[require("calendric").complete("time", "Calendric time")]]), "timezone"), true)
  child.stop()
end

T["new events under a temporary display zone are stored in the configured zone and shown as typed"] = function()
  start()
  child.cmd("Calendric timezone America/New_York")
  -- { tz, start, end, shown date, shown times } of the event with the title
  local function get(title)
    return child.lua([[
      local m, date = require("calendric").session.model, require("calendric.date")
      for id, e in pairs(m.events) do
        if e.title == ... then
          local i = m.info[id]
          return { e.tz or "", e.start, e["end"] or "", date.format(i.s), i.time or "", i.time2 or "" }
        end
      end
    ]], { title })
  end
  local function set_time(title, value, extra)
    child.lua([[
      local title, value, extra = ...
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
      table.insert(lines, 4, "time: " .. value)
      for i, l in ipairs(lines) do
        if l:match("^title:") then lines[i] = "title: " .. title end
        if extra and l:match("^rrule:") then lines[i] = "rrule: " .. extra end
      end
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    ]], { title, value, extra })
    child.cmd("write")
  end
  child.cmd("Calendric add 2026-11-24 10:00-11:00 quick")
  eq(get("quick"), { "Asia/Seoul", "2026-11-25T00:00", "2026-11-25T01:00", "2026-11-24", "10:00", "11:00" })
  child.cmd("Calendric add 2026-11-24 allday")
  eq(get("allday"), { "", "2026-11-24", "", "2026-11-24", "", "" })
  -- Edit buffer
  child.cmd("Calendric goto 2026-11-26")
  child.type_keys("a")
  set_time("buffer", "20:00-21:00")
  eq(get("buffer"), { "Asia/Seoul", "2026-11-27T10:00", "2026-11-27T11:00", "2026-11-26", "20:00", "21:00" })
  -- A recurring event whose date would change keeps the display zone, so its rule still matches the typed weekday
  child.cmd("Calendric goto 2026-11-23")
  child.type_keys("a")
  set_time("recurring", "20:00-21:00", "FREQ=WEEKLY;BYDAY=MO")
  eq(child.lua([[
    for _, e in pairs(require("calendric").session.model.masters) do return { e.tz, e.start } end
  ]]), { "America/New_York", "2026-11-23T20:00" })
  -- Changing the zone while the buffer is open: the times still mean the zone they were typed in
  child.cmd("Calendric goto 2026-11-28")
  child.type_keys("a")
  child.cmd("Calendric timezone")
  set_time("switched", "20:00")
  eq(get("switched"), { "Asia/Seoul", "2026-11-29T10:00", "", "2026-11-29", "10:00", "10:00" })
  child.stop()
end

T["visual add of several timed events under a temporary display zone stores the configured zone"] = function()
  start()
  child.cmd("Calendric timezone America/New_York")
  child.lua([[
    vim.ui.input = function(_, cb) cb("multi") end
    require("calendric.select").pieces = function()
      return {
        { start = "2026-11-24T10:00", ["end"] = "2026-11-24T11:00", all_day = false },
        { start = "2026-11-25T10:00", ["end"] = "2026-11-25T11:00", all_day = false },
      }
    end
  ]])
  child.type_keys("v", "A")
  local got = child.lua([[
    local out = {}
    for _, e in pairs(require("calendric").session.model.events) do out[#out + 1] = e.tz .. " " .. e.start end
    table.sort(out)
    return out
  ]])
  eq(got, { "Asia/Seoul 2026-11-25T00:00", "Asia/Seoul 2026-11-26T00:00" })
  child.stop()
end

T["the automatic day view for a hidden weekend date is not saved as the view"] = function()
  local dir = start("{ hide_weekend = true }", { { id = "w", title = "Weekender", start = "2026-12-05", calendar = "default" } })
  local function reopened()
    child.type_keys("gq")
    child.cmd("Calendric")
    return child.lua_get([[require("calendric").session.view]])
  end
  local function view()
    return child.lua_get([[require("calendric").session.view]])
  end
  child.cmd("Calendric goto 2026-11-28")
  eq(view(), "day")
  eq(child.lua_get([[vim.json.decode(vim.g.Calendric_state).view]]), "day") -- a Neovim session restores what is on screen
  eq(reopened(), "month")
  -- By search, from an explicitly chosen week view, with another setting saved while in the day view
  child.type_keys("gw")
  child.lua([[vim.ui.input = function(_, cb) cb("Weekender") end]])
  child.type_keys("/")
  eq(view(), "day")
  child.type_keys("zp")
  eq(vim.json.decode(H.read(dir .. "/view.json")).view, "week")
  child.type_keys("zp")
  eq(reopened(), "week")
  -- Choosing the day view while already in it, or another view, is saved
  child.cmd("Calendric goto 2026-11-28")
  child.type_keys("gd")
  eq(reopened(), "day")
  child.type_keys("gw")
  child.cmd("Calendric goto 2026-11-28")
  child.type_keys("gm")
  eq(reopened(), "month")
  child.stop()
end

T["FocusGained shows the events in a changed OS time zone"] = function()
  local events = { { id = "m", title = "Meet", start = "2026-11-24T18:00", ["end"] = "2026-11-24T19:00", tz = "Asia/Seoul" } }
  local function focus(zone)
    child.lua([[vim.env.TZ = ...; _G.last_msg = nil]], { zone })
    child.cmd("doautocmd FocusGained")
    child.cmd("doautocmd FocusGained") -- again right away
    return child.lua([[
      local s = require("calendric").session
      local text = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), "\n")
      return { s.model.display_tz, text:match("(%d%d:%d%d) Meet") or "", _G.last_msg or "" }
    ]])
  end
  local function open(extra)
    start(extra, events)
    child.o.columns = 200 -- wide enough for times in the month view
    child.cmd("Calendric reload") -- the redraw after a resize is delayed
  end
  open("{ timezone = '' }") -- not configured: detected
  focus("Asia/Seoul")
  eq(focus("Asia/Seoul"), { "Asia/Seoul", "18:00", "" })
  eq(focus("Europe/London"), { "Europe/London", "09:00", "calendric: display time zone: Europe/London" })
  -- A temporary display zone stays; without it the new OS zone is shown
  child.cmd("Calendric timezone America/New_York")
  eq(focus("Asia/Tokyo"), { "America/New_York", "04:00", "" })
  child.cmd("Calendric timezone")
  eq(focus("Asia/Tokyo"), { "Asia/Tokyo", "18:00", "" })
  -- Nothing happens after the calendar is closed
  child.type_keys("gq")
  child.cmd("doautocmd FocusGained")
  -- A configured zone stays
  open()
  eq(focus("Europe/London"), { "Asia/Seoul", "18:00", "" })
  child.stop()
end

return T
