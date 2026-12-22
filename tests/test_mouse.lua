local eq = MiniTest.expect.equality
local H = require("helpers")
local date = require("calendric.date")
local month = require("calendric.view.month")
local model = require("calendric.model")
local cursor = require("calendric.cursor")

local T = MiniTest.new_set()

local function ev(id, title, s, e, extra)
  return vim.tbl_extend("force", { id = id, title = title, start = s, ["end"] = e, all_day = not s:find("T"), updated = "x", calendar = "default" }, extra or {})
end

local EVENTS = {
  ev("A", "등산", "2026-11-01"),
  ev("B", "스팬", "2026-11-03", "2026-11-05"),
  ev("C", "리뷰", "2026-11-04T10:00", "2026-11-04T11:00", { tz = "Asia/Seoul" }),
}

local function new_model()
  local m = model.new({ display_tz = "Asia/Seoul" })
  for _, e in ipairs(EVENTS) do
    assert(m:add(e))
  end
  m:expand(2026)
  return m
end

-- Display column (0-based) where text starts within the line
local function dcol(line, text)
  return vim.fn.strdisplaywidth(line:sub(1, (line:find(text, 1, true)) - 1))
end

-- (0-based line, display column) where text first appears
local function find(r, text)
  for i, l in ipairs(r.lines) do
    if l:find(text, 1, true) then
      return i - 1, dcol(l, text)
    end
  end
end

T["month view: coordinates -> date/event"] = function()
  local r = month.build({
    model = new_model(), today = date.ymd(2026, 11, 24), anchor = date.ymd(2026, 10, 26), nweeks = 6,
    top = date.ymd(2026, 10, 26), width = 64, height = 40, week_start = 1, hide_weekend = false, cell_height = 3,
  })
  -- Date line: each date number position maps to that date
  for _, d in ipairs({ date.ymd(2026, 11, 1), date.ymd(2026, 11, 9), date.ymd(2026, 10, 28) }) do
    local p = r.pos[d]
    eq(r.hit(p.row, vim.fn.strdisplaywidth(r.lines[p.row + 1]:sub(1, p.col)) + 1).jdn, d)
  end
  -- Event line: over an event gives ev, an empty cell gives only the date
  local row, x = find(r, "등산")
  local h = r.hit(row, x)
  eq({ h.jdn, h.ev and h.ev.id }, { date.ymd(2026, 11, 1), "A" })
  h = r.hit(row, 2) -- empty cell on Monday (10-26) of the same week
  eq({ h.jdn, h.ev }, { date.ymd(2026, 10, 26), nil })
  -- An event spanning several cells is the same event wherever clicked; the date is the clicked cell
  local srow, sx = find(r, "스팬")
  h = r.hit(srow, sx)
  eq({ h.jdn, h.ev.id }, { date.ymd(2026, 11, 3), "B" })
  h = r.hit(srow, sx + 10) -- next column
  eq({ h.jdn, h.ev.id }, { date.ymd(2026, 11, 4), "B" })
  -- Border lines give nil
  eq(r.hit(0, 3), nil)
end

local function grid_build(view)
  return require("calendric.view." .. view).build({
    model = new_model(), store = H.store(), today = date.ymd(2026, 11, 4), cursor = cursor.new("2026-11-04"), width = 100,
    week_start = 1, hide_weekend = false, slot_minutes = 60, day_start = 8, day_end = 20, day_detail_min_width = 30,
    local_tz = "Asia/Seoul", extra_timezones = {},
  })
end

T["week view: coordinates -> date/slot/event"] = function()
  local r = grid_build("week")
  -- All-day area: span event (11-03 ~ 11-05), the clicked column is the date, slot is nil
  local row, x = find(r, "스팬")
  local h = r.hit(row, x)
  eq({ h.jdn, h.slot, h.ev.id }, { date.ymd(2026, 11, 3), nil, "B" })
  h = r.hit(row, x + 14)
  eq({ h.jdn, h.ev.id }, { date.ymd(2026, 11, 4), "B" })
  -- Time slot: the review in the 10:00 slot (Wednesday, the cell content starts at the start time)
  row, x = find(r, "10:00 리뷰")
  h = r.hit(row, x)
  eq({ h.jdn, h.slot, h.ev.id }, { date.ymd(2026, 11, 4), 600, "C" })
  -- Other weekdays on the same slot row are empty cells
  h = r.hit(row, x - 5)
  eq({ h.jdn, h.slot, h.ev }, { date.ymd(2026, 11, 3), 600, nil })
  -- Time column / border lines
  eq(r.hit(row, 2), nil)
  eq(r.hit(0, 10), nil)
end

T["day view: coordinates -> date/slot/event"] = function()
  local r = grid_build("day")
  local row, x -- the event cell is on a slot line below the detail panel: the last matching line
  for i, l in ipairs(r.lines) do
    if l:find("리뷰", 1, true) then
      row, x = i - 1, dcol(l, "리뷰")
    end
  end
  local h = r.hit(row, x)
  eq({ h.jdn, h.slot, h.ev.id }, { date.ymd(2026, 11, 4), 600, "C" })
end

-- ===== Mouse input in a real window =====
local child = MiniTest.new_child_neovim()

local function start(extra)
  local dir = H.tmpdir()
  H.write(dir .. "/default/2026.json", vim.json.encode({
    version = 1, year = 2026,
    events = { { id = "A", title = "등산", start = "2026-11-01" }, { id = "C", title = "리뷰", start = "2026-11-04T10:00", tz = "Asia/Seoul" } },
  }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.lines = 40
  child.o.mouse = "a"
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup(vim.tbl_deep_extend("force", { storage = { dir = %q }, timezone = "Asia/Seoul" }, %s))
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir, extra or "{}"))
end

local function session_cursor()
  return child.lua_get([[vim.deepcopy(require("calendric").session.cursor)]])
end

-- Press and release count times at screen coordinates (1-based)
local function press(p, count)
  for _ = 1, count or 1 do
    child.api.nvim_input_mouse("left", "press", "", 0, p.row - 1, p.col - 1)
    child.api.nvim_input_mouse("left", "release", "", 0, p.row - 1, p.col - 1)
  end
  child.lua("vim.wait(50)")
end

-- Screen coordinates where text appears in the buffer
local function screen_of(text)
  return child.lua_get(string.format([[(function()
    local s = require("calendric").session
    for i, l in ipairs(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)) do
      local b = l:find(%q, 1, true)
      if b and vim.fn.screenpos(s.win, i, b).row > 0 then
        return vim.fn.screenpos(s.win, i, b)
      end
    end
  end)()]], text))
end

T["click: selects the date and event in the month view"] = function()
  start()
  eq(session_cursor().date, "2026-11-24")
  press(screen_of("등산"))
  eq(session_cursor().date, "2026-11-01")
  eq(session_cursor().event_idx, 1)
  eq(#child.lua_get([[vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_cursor, 0, -1, {})]]), 1)
  child.stop()
end

T["click: ignored over the month view weekday header (overlay)"] = function()
  start()
  for row = 1, 3 do
    press({ row = row, col = 5 })
    eq(session_cursor().date, "2026-11-24")
  end
  child.stop()
end

T["double click: edit if on an event, new event on an empty cell"] = function()
  start()
  press(screen_of("등산"), 2)
  eq(child.bo.filetype, "calendric-edit")
  eq(child.api.nvim_buf_get_lines(0, 0, 1, false)[1], "title: 등산")
  child.type_keys("q")
  -- the 11-10 cell with no events
  local p = child.lua_get([[(function()
    local s = require("calendric").session
    local pos = s.pos[require("calendric.date").ymd(2026, 11, 10)]
    return vim.fn.screenpos(s.win, pos.row + 1, pos.col + 1)
  end)()]])
  press(p, 2)
  eq(child.bo.filetype, "calendric-edit")
  eq(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("start: 2026-11-10", 1, true) ~= nil, true)
  child.stop()
end

T["click: moves slots in the week view"] = function()
  start()
  child.cmd("Calendric goto 2026-11-04")
  child.type_keys("gw")
  press(screen_of("리뷰"))
  local c = session_cursor()
  eq({ c.date, c.slot, c.event_idx }, { "2026-11-04", 600, 1 })
  child.stop()
end

T["wheel: the day view scrolls while keeping the date and moves the cursor to a visible cell"] = function()
  start("{ slot_minutes = 30 }")
  child.o.lines = 20
  child.type_keys("gd") -- even when entered via the month view, the month view's week info does not change the date
  local function state()
    return child.lua_get([[(function()
      local s = require("calendric").session
      return { date = s.cursor.date, slot = s.cursor.slot, top = vim.fn.getwininfo(s.win)[1].topline }
    end)()]])
  end
  local function wheel(dir)
    child.api.nvim_input_mouse("wheel", dir, "", 0, 5, 10)
    child.lua("vim.wait(50)")
  end
  local before = state()
  local tops = { before.top }
  for _ = 1, 3 do
    wheel("down")
    local st = state()
    eq(st.date, "2026-11-24")
    tops[#tops + 1] = st.top
  end
  eq(tops, { before.top, before.top + 3, before.top + 6, before.top + 9 }) -- 3 lines each time, never going back
  local st = state()
  assert(st.slot ~= vim.NIL) -- the all-day area was pushed off screen, so the cursor moved to a visible time slot
  local row = child.lua_get([[require("calendric").session.locate(require("calendric.cursor").jdn(require("calendric").session.cursor), require("calendric").session.cursor.slot, 1)]]).row
  local info = child.lua_get([[vim.fn.getwininfo(require("calendric").session.win)[1] ]])
  assert(row + 1 >= info.topline and row + 1 <= info.botline)
  wheel("up")
  eq({ state().date, state().top }, { "2026-11-24", before.top + 6 })
  child.stop()
end

T["mouse events over another split use Neovim's default behavior"] = function()
  start()
  local cal = child.api.nvim_get_current_win()
  child.cmd("rightbelow vnew")
  local other = child.api.nvim_get_current_win()
  local lines = {}
  for n = 1, 100 do
    lines[n] = "line " .. n
  end
  child.api.nvim_buf_set_lines(0, 0, -1, false, lines)
  child.api.nvim_set_current_win(cal)
  local pos = child.fn.screenpos(other, 4, 1)
  local before = child.fn.getwininfo(cal)[1].topline
  child.api.nvim_input_mouse("wheel", "down", "", 0, pos.row - 1, pos.col - 1)
  child.lua("vim.wait(50)")
  eq(child.fn.getwininfo(other)[1].topline > 1, true)
  eq(child.fn.getwininfo(cal)[1].topline, before)
  press(pos)
  eq(child.api.nvim_get_current_win(), other)
  child.stop()
end

-- Focus in a split next to the calendar; screen position of the 2026-11-10 cell
local function other_window()
  child.cmd("rightbelow vnew")
  child.lua("vim.wait(100)")
  return child.lua_get([[(function()
    local s = require("calendric").session
    local p = s.pos[require("calendric.date").ymd(2026, 11, 10)]
    return vim.fn.screenpos(s.win, p.row + 1, p.col + 1)
  end)()]])
end

T["a single click from another window selects the clicked date"] = function()
  start()
  child.o.scrolloff = 8 -- the native press scrolls the window before the release arrives
  press(other_window())
  eq(child.bo.filetype, "calendric")
  eq(session_cursor().date, "2026-11-10")
  eq(child.fn.mode(), "n")
  child.stop()
end

T["double click from another window opens the editor on the clicked date"] = function()
  start()
  press(other_window(), 2)
  eq(child.bo.filetype, "calendric-edit")
  eq(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("start: 2026-11-10", 1, true) ~= nil, true)
  child.stop()
end

T["switching to the calendar by keyboard or dragging into another cell does not move the date"] = function()
  start()
  local p = other_window()
  child.api.nvim_input_mouse("move", "", "", 0, p.row - 1, p.col - 1)
  child.cmd("wincmd p")
  child.lua("vim.wait(50)")
  eq(session_cursor().date, "2026-11-24")
  child.cmd("wincmd p")
  child.api.nvim_input_mouse("left", "press", "", 0, p.row - 1, p.col - 1)
  child.api.nvim_input_mouse("left", "drag", "", 0, p.row + 2, p.col + 8)
  child.api.nvim_input_mouse("left", "release", "", 0, p.row + 2, p.col + 8)
  child.lua("vim.wait(50)")
  eq(session_cursor().date, "2026-11-24")
  child.stop()
end

T["click mappings can be disabled/changed via config.keymaps"] = function()
  start("{ keymaps = { click = false, double_click = false } }")
  eq(child.lua_get([[vim.fn.maparg("<LeftMouse>", "n")]]), "")
  press(screen_of("등산"))
  eq(session_cursor().date, "2026-11-24")
  child.stop()
  start("{ keymaps = { click = '<RightMouse>' } }")
  eq(child.lua_get([[vim.fn.maparg("<RightMouse>", "n", false, true).buffer]]), 1)
  child.stop()
end

return T
