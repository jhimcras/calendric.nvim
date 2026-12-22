local eq = MiniTest.expect.equality
local H = require("helpers")
local date = require("calendric.date")
local month = require("calendric.view.month")
local model = require("calendric.model")

local T = MiniTest.new_set()

local child = MiniTest.new_child_neovim()

T["month view: static rendering and virtual cursor movement"] = function()
  local dir = H.tmpdir()
  H.write(dir .. "/default/2026.json", vim.json.encode({
    version = 1, year = 2026,
    events = { { id = "A", title = "등산", start = "2026-11-01" }, { id = "B", title = "리뷰", start = "2026-11-06T13:00", tz = "Asia/Seoul" } },
  }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.lines = 40 -- the main window shrinks by the weekday header window (3 lines + status line)
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
  local lines = child.api.nvim_buf_get_lines(0, child.lua_get([[require("calendric").session.pad]]), -1, false) -- below the blank padding
  local width = child.api.nvim_win_get_width(0)
  -- Every line's display width equals the window width
  for _, l in ipairs(lines) do
    eq(child.fn.strdisplaywidth(l), width)
  end
  local text = table.concat(lines, "\n")
  assert(text:find("등산", 1, true))
  assert(text:find("13:00 ", 1, true))
  -- The label lives in the header overlay, not in a buffer line
  eq(text:find("26 Oct 2026", 1, true), nil)
  -- The weekday header is a box closed top and bottom + the first visible day cell label
  local hdr = child.lua_get([[(function()
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })) do
      local t = {}
      for _, c in ipairs(m[4].virt_text) do t[#t + 1] = c[1] end
      out[#out + 1] = table.concat(t)
    end
    return out
  end)()]])
  eq(#hdr, 4) -- 3 header lines + the month label of the first visible day cell
  eq(hdr[1]:sub(1, 3), "┌")
  eq(hdr[2]:find("Mon", 1, true) ~= nil, true)
  eq(hdr[4]:find("26 Oct", 1, true) ~= nil, true)
  eq(child.bo.filetype, "calendric")
  eq(child.bo.modifiable, false)
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-24")
  -- One cursor extmark, at today's date
  local function cursor_mark()
    return child.lua_get([[vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_cursor, 0, -1, {})]])
  end
  eq(#cursor_mark(), 1)
  child.type_keys("l")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-25")
  eq(#cursor_mark(), 1)
  local before = child.api.nvim_buf_get_lines(0, 0, -1, false)
  child.type_keys("k", "j", "0", "$")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-29")
  eq(child.api.nvim_buf_get_lines(0, 0, -1, false), before) -- movement within the screen does not redraw
  -- Month movement redraws to another month
  child.type_keys("]m")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-12-29")
  local row = child.fn.line(".")
  eq(row >= child.fn.line("w0") and row <= child.fn.line("w$"), true) -- the cursor is inside the visible area
  child.type_keys("t")
  eq(child.lua_get([[require("calendric").session.cursor.date]]), "2026-11-24")
  child.type_keys("q", "q") -- q does not close the calendar (starts/stops vim macro recording)
  eq(child.lua_get([[require("calendric").session ~= nil]]), true)
  child.type_keys("gq")
  eq(child.lua_get([[require("calendric").session]]), vim.NIL)
  child.stop()
end

-- Fixed-input rendering (snapshot): 6 weeks from 2026-10-26 (Mon), width 64 → cell width 8, cell height 3
local function build(events, over)
  local m = model.new()
  for _, ev in ipairs(events) do
    assert(m:add(ev))
  end
  m:expand(2026) -- expand recurring occurrences
  return month.build(vim.tbl_extend("force", {
    model = m,
    today = date.ymd(2026, 11, 24),
    anchor = date.ymd(2026, 10, 26),
    nweeks = 6,
    top = date.ymd(2026, 10, 26),
    width = 64,
    height = 40,
    week_start = 1,
    hide_weekend = false,
    cell_height = 3,
  }, over or {}))
end

local function ev(id, title, s, e, extra)
  return vim.tbl_extend("force", { id = id, title = title, start = s, ["end"] = e, all_day = true, updated = "x" }, extra or {})
end

local SAMPLE = {
  ev("1", "등산", "2026-11-01"),
  ev("2", "Sprint 42 뮌가 이슈", "2026-11-02", "2026-11-05"),
  ev("3", "리뷰", "2026-11-06T13:00"),
  ev("4", "점심", "2026-11-06"),
  ev("5", "회고", "2026-11-06"),
  ev("6", "워크숍 세미나", "2026-11-08", "2026-11-10"),
  ev("7", "주간회의", "2026-11-04", nil, { rrule = "FREQ=WEEKLY" }),
  ev("8", "출장 준비 자료 정리", "2026-11-24", "2026-11-25"),
  ev("9", "연차 휴가", "2026-11-30", "2026-12-02"),
}

T["snapshot: first-day label, span │ removal, +N, truncation"] = function()
  local r = build(SAMPLE)
  H.expect_snapshot("month_7col", r.lines)
  local text = table.concat(r.lines, "\n")
  -- The span range (11/2~5) has no │ between cells
  local row = r.lines[r.weeks[2].base + 2] -- first lane of the second week
  eq(row:find("│", 1, true) ~= nil, true)
  eq(select(2, row:gsub("│", "")), 5) -- the 3 inner separators of the 4-cell span are removed, leaving the other 5 (including borders)
  eq(row:sub(1, #"│ Sprint 42 뮌가 이슈               │"), "│ Sprint 42 뮌가 이슈               │")
  eq(text:find("▸", 1, true) or text:find("◂", 1, true), nil) -- connections are shown with accent cells, not symbols
  eq(text:find("+2", 1, true) ~= nil, true)
  for _, l in ipairs(r.lines) do
    eq(vim.fn.strdisplaywidth(l), 64) -- every line fits the window width without wrapping
  end
end

T["location: shown after the title only when it all fits, otherwise the cell is drawn as without it"] = function()
  local function evs(loc)
    return {
      ev("1", "등산", "2026-11-10", nil, { location = loc }),
      ev("2", "Sprint", "2026-11-02", "2026-11-03", { location = loc }),
      ev("3", "리뷰", "2026-11-06T13:00", nil, { all_day = false, location = loc }),
    }
  end
  local text = table.concat(build(evs("301호"), { width = 200 }).lines, "\n")
  assert(text:find("│ 등산 · 301호 ", 1, true))
  assert(text:find(" Sprint · 301호 ", 1, true))
  assert(text:find("13:00 리뷰 · 301호 ", 1, true))
  -- No room (cell width 8): identical to the rendering without a location
  eq(build(evs("아주 긴 장소 이름")).lines, build(evs(nil)).lines)
  -- Time-overlapping events split horizontally
  local over = {
    ev("a", "A", "2026-11-11T10:00", "2026-11-11T11:00", { all_day = false, location = "X" }),
    ev("b", "B", "2026-11-11T10:30", "2026-11-11T11:30", { all_day = false }),
  }
  text = table.concat(build(over, { width = 200 }).lines, "\n")
  assert(text:find("10:00 A · X", 1, true) and not text:find("B · ", 1, true))
  for _, l in ipairs(build(over, { width = 200 }).lines) do
    eq(vim.fn.strdisplaywidth(l), 200)
  end
end

T["auto cell height: 5 weeks fit in the window for a month with few events"] = function()
  local r = build(SAMPLE, { cell_height = "auto", height = 37 })
  for _, w in ipairs(r.weeks) do
    eq(w.height, 6)
  end
  eq(r.weeks[5].base + r.weeks[5].height <= 37, true) -- 5 weeks (including separators) fit in the view height
end

T["auto cell height: only busy weeks grow, +N when exceeding cap"] = function()
  local evs = {}
  for i = 1, 6 do -- week of 11/4 (second week): 6 lanes -> height 7
    evs[#evs + 1] = ev("a" .. i, "A" .. i, "2026-11-04")
  end
  for i = 1, 15 do -- week of 11/18 (fourth week): 15 lanes -> cap 11 (10 lanes, last lane +6)
    evs[#evs + 1] = ev("b" .. i, string.format("B%02d", i), "2026-11-18") -- sorted by title
  end
  local r = build(evs, { cell_height = "auto", height = 37 })
  eq({ r.weeks[1].height, r.weeks[2].height, r.weeks[3].height, r.weeks[4].height, r.weeks[5].height }, { 6, 7, 6, 11, 6 })
  local text = table.concat(r.lines, "\n")
  eq(text:find("A6", 1, true) ~= nil, true) -- a grown week shows everything
  eq(text:find("+6", 1, true) ~= nil, true) -- cells hitting cap are shown condensed
  eq(text:find("B09", 1, true) ~= nil, true)
  eq(text:find("B10", 1, true), nil)
  -- The lower lines of a grown week are hit targets too
  local wk = r.weeks[4]
  eq(r.hit(wk.base + wk.height - 1, 20).jdn, date.ymd(2026, 11, 18)) -- third column (Wed)
end

T["timed single-day events are shown as a colored bullet without background"] = function()
  local r = build({
    ev("1", "리뷰", "2026-11-12T13:00", nil, { all_day = false, tz = "Asia/Seoul" }),
    ev("2", "종일", "2026-11-12"),
    ev("3", "다일", "2026-11-12T09:00", "2026-11-14T10:00", { all_day = false, tz = "Asia/Seoul" }),
  }, { width = 120, cell_height = 5 })
  local wk = r.weeks[3]
  local bullets, bgs = {}, {}
  for _, h in ipairs(r.hls) do
    if h.row > wk.base and h.row < wk.base + wk.height then
      local seg = r.lines[h.row + 1]:sub(h.col + 1, h.end_col)
      if h.group:find("^CalendricBullet_") then
        bullets[#bullets + 1] = seg
        eq(r.lines[h.row + 1]:sub(h.end_col + 1, h.end_col + 7), " 13:00 ")
      elseif h.group == "CalendricEvent" then
        bgs[#bgs + 1] = seg
      end
    end
  end
  eq(bullets, { "•" })
  for _, seg in ipairs(bgs) do
    eq(seg:find("리뷰", 1, true), nil) -- the review has no background highlight
  end
  eq(#bgs, 2) -- all-day and multi-day events keep their background
  local hl = require("calendric.highlight")
  eq(vim.api.nvim_get_hl(0, { name = hl.bullet_group(nil), link = false }).fg, vim.api.nvim_get_hl(0, { name = "CalendricEventAccent", link = false }).bg)
end

T["span start/end/continuation are distinguished with accent cells"] = function()
  local r = build(SAMPLE)
  -- Display columns of accent cells on line row (0-based)
  local function accents(row)
    local out, line = {}, r.lines[row + 1]
    for _, h in ipairs(r.hls) do
      if h.row == row and h.group == "CalendricEventAccent" then
        eq({ h.end_col - h.col, h.priority }, { 1, 4150 })
        out[#out + 1] = vim.fn.strdisplaywidth(line:sub(1, h.col))
      end
    end
    table.sort(out)
    return out
  end
  -- Week 2: the 11/2~5 span start+end, lunch start, workshop (11/8~) start only (continues into the next week)
  eq(accents(r.weeks[2].base + 1), { 1, 35, 37, 55 })
  -- Week 3: workshop (~11/10) continues, so end only without left, ↻weekly meeting start
  eq(accents(r.weeks[3].base + 1), { 17, 19 })
end

T["event colors: palette background, text, accent"] = function()
  vim.o.background = "light"
  require("calendric.highlight").setup()
  local hl = function(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  eq({ hl("CalendricEventCoral").bg, hl("CalendricEventCoral").fg, hl("CalendricEventCoralAccent").bg }, { 0xFFB3BA, 0x1E293B, 0xE07A84 })
  eq({ hl("CalendricEvent").bg, hl("CalendricEventAccent").bg }, { 0xB8E0F6, 0x6BAAD0 })
  local highlight = require("calendric.highlight")
  eq({ highlight.event_group("sand"), highlight.accent_group("sand") }, { "CalendricEventSand", "CalendricEventSandAccent" })
  eq(highlight.accent_group(nil), "CalendricEventAccent")
  -- Highlight group name: an accent group with its background darkened
  vim.api.nvim_set_hl(0, "TestEvColor", { bg = 0xFFFFFF })
  eq(hl(highlight.accent_group("TestEvColor")).bg, 0xA6A6A6)
end

T["dark mode: follows background by default and switches immediately with :Calendric theme"] = function()
  child.restart({ "-u", "tests/minimal_init.lua" })
  local bg = function(name)
    return child.lua_get(string.format("vim.api.nvim_get_hl(0, { name = %q, link = false }).bg", name))
  end
  child.o.background = "light"
  child.lua([[require("calendric").setup({})]])
  eq({ bg("CalendricEventCoral"), bg("CalendricEventCoralAccent"), bg("CalendricEvent") }, { 0xFFB3BA, 0xE07A84, 0xB8E0F6 })
  -- Follows vim background changes
  child.cmd("set background=dark")
  eq({ bg("CalendricEventCoral"), bg("CalendricEventCoralAccent"), bg("CalendricEventSand"), bg("CalendricEventBlue") }, { 0xB86B72, 0xE88D96, 0x998C76, 0x5E93B3 })
  eq({ bg("CalendricEvent"), bg("CalendricEventAccent") }, { 0x5E93B3, 0x82B9DB })
  -- Dark palette text colors: contrast ratio 4.5+ for every color (WCAG AA)
  local fg = function(name)
    return child.lua_get(string.format("vim.api.nvim_get_hl(0, { name = %q, link = false }).fg", name))
  end
  eq({ fg("CalendricEvent"), fg("CalendricEventLilac") }, { 0x0B0F19, 0x0B0F19 })
  -- Light text on dark backgrounds given by the user
  child.lua([[require("calendric.config").options.colors_dark.night = "#202030"; require("calendric.highlight").setup()]])
  eq(fg("CalendricEventNight"), 0xF8FAFC)
  -- Explicit switch: toggle without argument, light/dark/auto
  child.cmd("Calendric theme")
  eq(bg("CalendricEventCoral"), 0xFFB3BA)
  child.cmd("Calendric theme dark")
  eq(bg("CalendricEventMint"), 0x5CA188)
  child.cmd("set background=light") -- an explicit mode is not affected by background changes
  eq(bg("CalendricEventMint"), 0x5CA188)
  child.cmd("Calendric theme auto")
  eq(bg("CalendricEventMint"), 0xB5EAD7)
  -- Groups defined by the user are not overwritten when switching
  child.cmd("hi CalendricEventLime guibg=#123456")
  child.cmd("Calendric theme dark")
  eq(bg("CalendricEventLime"), 0x123456)
  eq(child.lua_get([[require("calendric").complete("", "Calendric theme ")]]), { "light", "dark", "auto" })
  -- Fixed via settings
  child.lua([[require("calendric").setup({ theme = "light" })]])
  eq(bg("CalendricEventIris"), 0xC2CCF5)
end

T["month view: time-overlapping events are split horizontally on one line"] = function()
  local r = build({
    ev("1", "가", "2026-11-10T10:00", "2026-11-10T11:00", { all_day = false }),
    ev("2", "나", "2026-11-10T10:30", "2026-11-10T11:30", { all_day = false }),
    ev("3", "다", "2026-11-11T10:00", "2026-11-11T11:00", { all_day = false }),
  }, { cell_height = 4, width = 200 })
  local text = table.concat(r.lines, "\n")
  assert(text:find("10:00 가", 1, true) and text:find("10:30 나", 1, true))
  local same = false
  for _, l in ipairs(r.lines) do
    same = same or (l:find("가", 1, true) and l:find("나", 1, true)) and true
  end
  assert(same)
  assert(text:find(" 10:00 다", 1, true))
end

T["month view: +N counts each event of a hidden time-overlap group"] = function()
  local r = build({
    ev("a", "종일1", "2026-11-10"),
    ev("b", "종일2", "2026-11-10"),
    ev("1", "가", "2026-11-10T10:00", "2026-11-10T11:00", { all_day = false }),
    ev("2", "나", "2026-11-10T10:00", "2026-11-10T11:00", { all_day = false }),
    ev("3", "다", "2026-11-10T10:00", "2026-11-10T11:00", { all_day = false }),
  }, { cell_height = 3 })
  local text = table.concat(r.lines, "\n")
  eq(text:find("+4", 1, true) ~= nil, true)
  eq(text:find("+2", 1, true), nil)
end

T["month view: many overlapping events don't exceed the cell width even when split widths are below 3"] = function()
  -- 120 columns, cell width 16: 6 events give pieces of width 2. Compare with 7 and 17 events (width 1 and 0 pieces) and 5
  for _, n in ipairs({ 5, 6, 7, 17 }) do
    local events = { ev("w", "수요일", "2026-11-11T10:00", "2026-11-11T11:00", { all_day = false }) }
    for k = 1, n do
      events[#events + 1] = ev("t" .. k, "회의" .. k, "2026-11-10T10:00", "2026-11-10T11:00", { all_day = false })
    end
    local r = build(events, { width = 120, cell_height = 4 })
    for _, l in ipairs(r.lines) do
      eq(vim.fn.strdisplaywidth(l), 120)
    end
    local base = r.weeks[3].base
    local dl, el = r.lines[base + 1], r.lines[base + 2]
    -- Separator positions on event rows match the date row
    eq(vim.fn.split(el, "│", true)[4]:find("10:00", 1, true) ~= nil, true)
    eq(vim.fn.strdisplaywidth(el:match("^(.-)• 10:00")), vim.fn.strdisplaywidth(dl:match("^(.-)11")))
  end
end

T["snapshot: weekends hidden, 5 columns (+weekendN, Fri→Mon span)"] = function()
  local events = {
    ev("1", "금월 스팬", "2026-11-06", "2026-11-09"),
    ev("2", "토요일", "2026-11-07"),
    ev("3", "주말 내내", "2026-11-07", "2026-11-08"),
    ev("4", "평일", "2026-11-03"),
  }
  local r = build(events, { hide_weekend = true })
  H.expect_snapshot("month_5col", r.lines)
  eq(#r.widths, 5)
  eq(table.concat(r.lines, "\n"):find("+주말2", 1, true) ~= nil, true)
end

T["snapshot: arrow connection display and compact"] = function()
  require("calendric.config").setup({ span_continuation = "arrow" })
  local r = build({ ev("1", "워크숍 세미나", "2026-11-08", "2026-11-10") })
  require("calendric.config").setup({})
  H.expect_snapshot("month_arrow", { table.concat(r.lines, "\n", r.weeks[3].base + 1, r.weeks[3].base + 2) })
  local c = build(SAMPLE, { width = 30 }) -- cell width 3 -> date numbers only
  eq(table.concat(c.lines, "\n"):find("등산", 1, true), nil)
  for _, l in ipairs(c.lines) do
    eq(vim.fn.strdisplaywidth(l), 30)
  end
end

T["first visible day label: keeps weeks across month boundaries without month separator rows"] = function()
  local r = build({}, { anchor = date.ymd(2026, 12, 21), nweeks = 4 })
  for _, l in ipairs(r.lines) do
    eq(l:find("January", 1, true), nil)
    eq(l:find("Dec 2026", 1, true), nil) -- the label is not in the buffer (header overlay)
  end
  -- The 12/28~1/3 week is not broken and the 1/1 position is computed too. One top border line per week
  eq(r.weeks[2].base - r.weeks[2].row, 1)
  eq(r.pos[date.ymd(2027, 1, 1)] ~= nil, true)
  eq(month.first_day_label(date.ymd(2026, 12, 28), 1, false), "28 Dec 2026")
  -- With weekends hidden, the date of the first shown column (Monday)
  eq(month.first_day_label(date.ymd(2026, 10, 18), 0, true), "19 Oct 2026")
  -- Gradual shortening by cell width
  local wk = date.ymd(2026, 10, 26)
  local function fl(w) return { month.fit_first_day_label(wk, 1, false, w) } end
  eq(fl(11), { "26 Oct 2026", 2 })
  eq(fl(10), { "26 Oct '26", 2 })
  eq(fl(7), { "26 Oct", 2 })
  eq(fl(6), { "26 Oct", 2 })
  -- Narrow: the day number is kept (no month/year-only form like `10/26` that reads as a date)
  eq(fl(5), { "26", 2 })
  eq(fl(1), { "26", 2 }) -- extremely narrow: the last form (the caller does layout.fit)
  eq(#month.header_lines(40, 1, false), 3)
  -- The 1st of each month shows the month too, and the last days of a month are not dimmed
  local txt = table.concat(r.lines, "\n")
  eq(txt:find("1 Jan", 1, true) ~= nil, true)
  for _, h in ipairs(r.hls) do
    eq(h.group ~= "CalendricOtherMonth", true)
  end
end

T["first visible day label: updates to the first day at the top of the screen after scrolling/moving"] = function()
  local dir = H.tmpdir()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.lines = 60
  child.o.columns = 100
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 25) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
  local function label()
    return child.lua_get([[(function()
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })) do
        local t = {}
        for _, c in ipairs(m[4].virt_text) do t[#t + 1] = c[1] end
        out[#out + 1] = table.concat(t)
      end
      return out[4]
    end)()]])
  end
  local function top_day()
    -- first date cell of the screen's first logical line (below the header) -> first day of that week
    return child.lua_get([[(function()
      local s = require("calendric").session
      local top = vim.fn.getwininfo(s.win)[1].topline - 1 + require("calendric.render").HEADER_H
      for i = #s.weeks, 1, -1 do
        if s.weeks[i].row <= top then
          local w = s.weeks[i + (top > s.weeks[i].base and 1 or 0)]
          return require("calendric.date").format(w.jdn)
        end
      end
    end)()]])
  end
  eq(label():find("26 Oct", 1, true) ~= nil, true)
  child.type_keys("<C-e>", "<C-e>", "<C-e>", "<C-e>", "<C-e>", "<C-e>", "<C-e>")
  local d = top_day()
  eq(d ~= "2026-10-26", true)
  local want = child.lua_get(string.format([[(function()
    local date = require("calendric.date")
    return (require("calendric.view.month").first_day_label(date.parse_iso(%q), require("calendric.config").options.week_start, require("calendric.config").options.hide_weekend):gsub(" %%d+$", ""))
  end)()]], d))
  eq(label():find(want, 1, true) ~= nil, true)
  eq(label():find("26 Oct", 1, true), nil)
  child.type_keys("]m")
  d = top_day()
  eq(label():find(child.lua_get(string.format([[(function()
    local date = require("calendric.date")
    return (require("calendric.view.month").first_day_label(date.parse_iso(%q), require("calendric.config").options.week_start, require("calendric.config").options.hide_weekend):gsub(" %%d+$", ""))
  end)()]], d)), 1, true) ~= nil, true)
  child.stop()
end

T["extmark highlight ranges"] = function()
  local r = build(SAMPLE, { anchor = date.ymd(2026, 10, 19), nweeks = 7 })
  local function find(group, row)
    for _, h in ipairs(r.hls) do
      if h.group == group and (not row or h.row == row) then
        return h
      end
    end
  end
  -- Span: on the lane row, start cell ~ end cell (including inner spaces) is one range
  local base = r.weeks[3].base
  local h
  for _, x in ipairs(r.hls) do
    if x.group == "CalendricEvent" and x.row == base + 1 and x.col == #"│" then
      h = x
    end
  end
  local line = r.lines[base + 2]
  eq(line:sub(h.col + 1, h.end_col), " Sprint 42 뮌가 이슈               ")
  -- Day numbers: today (24) is Today
  local p = r.pos[date.ymd(2026, 11, 24)]
  local today = find("CalendricToday")
  eq({ today.row, today.col }, { p.row, p.col + 1 })
  eq(find("CalendricMonth") ~= nil, true) -- 11/1 cell
  -- Lane overflow (+2) has no event highlight
  for _, x in ipairs(r.hls) do
    if x.row == r.weeks[3].base + 2 and x.group == "CalendricEvent" then
      eq(r.lines[x.row + 1]:sub(x.col + 1, x.end_col):find("+2", 1, true), nil)
    end
  end
end

local function start_child(dir, extra)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
end

local function cursor_date()
  return child.lua_get([[require("calendric").session.cursor.date]])
end

local function viewport_has_cursor()
  local p = child.lua_get([[(function()
    local s = require("calendric").session
    return s.pos[require("calendric.cursor").jdn(s.cursor)]
  end)()]])
  return p ~= vim.NIL and p.row + 1 >= child.fn.line("w0") + 3 and p.row + 1 <= child.fn.line("w$")
end

T["virtual scroll: anchor moves at the boundary, cursor date kept"] = function()
  start_child(H.tmpdir())
  local anchor = child.lua_get([[require("calendric").session.anchor]])
  local n = child.lua_get([[#require("calendric").session.weeks]])
  eq(n % 3, 0)
  child.type_keys("j")
  eq(child.lua_get([[require("calendric").session.anchor]]), anchor) -- inside the middle screen: no redraw
  local moved = false
  for _ = 1, 40 do
    child.type_keys("j")
    if child.lua_get([[require("calendric").session.anchor]]) ~= anchor then
      moved = true
    end
    eq(viewport_has_cursor(), true)
  end
  eq(moved, true)
  eq(cursor_date(), date.format(date.ymd(2026, 11, 25) + 7 * 41 - 1)) -- 41 weeks down, same weekday
  -- Repeat upward too: the anchor follows and the cursor date keeps matching
  for _ = 1, 80 do
    child.type_keys("k")
  end
  eq(cursor_date(), date.format(date.ymd(2026, 11, 25) + 7 * (41 - 80) - 1))
  eq(viewport_has_cursor(), true)
  -- The cursor week is always inside the buffer
  eq(child.lua_get([[require("calendric").session.pos[require("calendric.cursor").jdn(require("calendric").session.cursor)] ~= nil]]), true)
  child.stop()
end

T["virtual scroll: <C-e>/<C-f> scrolling and cursor clamping"] = function()
  start_child(H.tmpdir())
  local top0 = child.fn.line("w0")
  child.type_keys("<C-e>")
  eq(child.fn.line("w0"), top0 + 1)
  for _ = 1, 10 do
    child.type_keys("<C-f>")
    eq(viewport_has_cursor(), true)
  end
  local d = cursor_date()
  eq(date.parse_iso(d) > date.ymd(2026, 11, 24) + 30, true) -- the cursor moves down along with the screen
  for _ = 1, 10 do
    child.type_keys("<C-b>")
    eq(viewport_has_cursor(), true)
  end
  child.stop()
end

T["native z<CR>/zt: the cursor date line is placed right below the weekday header"] = function()
  start_child(H.tmpdir())
  for _, key in ipairs({ "z<CR>", "zt" }) do
    child.type_keys(key)
    eq(viewport_has_cursor(), true)
    local row = child.lua_get([[require("calendric").session.pos[require("calendric.cursor").jdn(require("calendric").session.cursor)].row]])
    eq(child.fn.line("w0") + 3, row + 1) -- the first line below the header
    eq(cursor_date(), "2026-11-24")
  end
  child.stop()
end

T["zz: the cursor week becomes the second week from the top"] = function()
  start_child(H.tmpdir())
  local function check()
    local r = child.lua_get([[(function()
      local s = require("calendric").session
      local i = (require("calendric.date").week_start(require("calendric.cursor").jdn(s.cursor), require("calendric.config").options.week_start) - s.anchor) / 7 + 1
      return { prev = s.weeks[i - 1].base, row = s.pos[require("calendric.cursor").jdn(s.cursor)].row }
    end)()]])
    eq(child.fn.line("w0") + 3, r.prev + 1) -- the week before the cursor week is right below the header
    eq(viewport_has_cursor(), true)
  end
  child.type_keys("zz")
  check()
  eq(cursor_date(), "2026-11-24")
  child.type_keys("j", "j", "j", "zz")
  check()
  child.type_keys("<C-f>", "<C-f>", "zz")
  check()
  child.stop()
end

T["resize: line widths match after redraw, cursor date kept, column count switches"] = function()
  start_child(H.tmpdir())
  local function check_width()
    local width = child.api.nvim_win_get_width(0)
    for _, l in ipairs(child.api.nvim_buf_get_lines(0, child.lua_get([[require("calendric").session.pad]]), -1, false)) do
      eq(child.fn.strdisplaywidth(l), width)
    end
  end
  check_width()
  child.type_keys("j")
  local d = cursor_date()
  child.o.columns = 100
  child.lua("vim.wait(300, function() return false end)") -- wait for debounce (30ms)
  eq(child.api.nvim_win_get_width(0), 100)
  check_width()
  eq(cursor_date(), d)
  eq(viewport_has_cursor(), true)
  child.o.lines = 60
  child.lua("vim.wait(300, function() return false end)")
  check_width()
  eq(viewport_has_cursor(), true)
  eq(child.lua_get([[require("calendric").session.wps]]) > 4, true) -- auto: 5+ weeks on one screen
  child.stop()
end

T["virtual scroll: j/k, t, zz, z<CR> never change topline, the buffer is redrawn instead (smooth-scrolling GUIs would animate it)"] = function()
  start_child(H.tmpdir())
  local function state()
    return child.lua_get([[{ require("calendric").session.anchor, vim.fn.line("w0") }]])
  end
  for _, key in ipairs({ "j", "k" }) do
    local moves = 0
    local prev = state()
    for _ = 1, 30 do
      child.type_keys(key)
      local cur = state()
      if cur[1] ~= prev[1] then
        moves = moves + 1
      end
      eq(cur[2], prev[2])
      eq(viewport_has_cursor(), true)
      prev = cur
    end
    eq(moves > 1, true)
  end
  -- t / zz / z<CR> / zt scroll the same way
  local w0 = child.fn.line("w0")
  local function top_jdn()
    return child.lua_get([[(function()
      local s = require("calendric").session
      local top = vim.fn.line("w0") - 1 + require("calendric.render").HEADER_H
      for _, w in ipairs(s.weeks) do
        if w.base == top then
          return w.jdn
        end
      end
    end)()]])
  end
  local function cursor_week()
    return date.week_start(date.parse_iso(cursor_date()), child.lua_get([[require("calendric.config").options.week_start]]))
  end
  for _, key in ipairs({ "t", "]y", "zz", "z<CR>", "]y", "zt", "t" }) do
    child.type_keys(key)
    eq(child.fn.line("w0"), w0)
    eq(viewport_has_cursor(), true)
    if key == "zz" then
      eq(top_jdn(), cursor_week() - 7) -- the cursor week second from the top
    elseif key == "z<CR>" or key == "zt" then
      eq(top_jdn(), cursor_week())
    end
  end
  eq(cursor_date(), "2026-11-24")
  -- A native jump into the blank padding above the first week goes back to the weeks and the virtual cursor
  local date0 = cursor_date()
  child.type_keys(":1<CR>")
  child.lua("vim.wait(50, function() return false end)")
  local pad = child.lua_get([[require("calendric").session.pad]])
  eq(child.fn.line("w0") > pad, true)
  eq(child.fn.line(".") > pad, true)
  eq(cursor_date(), date0)
  child.stop()
end

T["resize: keeps the top week even when the window height grows a lot"] = function()
  start_child(H.tmpdir())
  local function top_week()
    -- First day of the week containing the screen's first logical line (below the header)
    return child.lua_get([[(function()
      local s = require("calendric").session
      local top = vim.fn.getwininfo(s.win)[1].topline - 1 + require("calendric.render").HEADER_H
      for i = #s.weeks, 1, -1 do
        if s.weeks[i].row <= top then
          return require("calendric.date").format(s.weeks[i].jdn)
        end
      end
    end)()]])
  end
  eq(top_week(), "2026-10-26")
  child.o.lines = 60
  child.lua("vim.wait(300, function() return false end)") -- wait for debounce (30ms)
  eq(top_week(), "2026-10-26")
  -- A top week changed by user scrolling is also kept after resize
  child.o.lines = 24
  child.lua("vim.wait(300, function() return false end)")
  child.type_keys("<C-f>")
  local top = top_week()
  eq(top ~= "2026-10-26", true)
  child.o.lines = 60
  child.lua("vim.wait(300, function() return false end)")
  eq(top_week(), top)
  child.stop()
end

T["weekend colors: Sat blue / Sun red attach to the right columns for both week_start 0/1"] = function()
  for _, ws in ipairs({ 0, 1 }) do
    local lines, hls = month.header_lines(63, ws, false)
    local want = {}
    for _, h in ipairs(hls) do
      want[#want + 1] = h.group and lines[2]:sub(h.col + 1, h.end_col) .. ":" .. h.group or nil
    end
    table.sort(want)
    eq(want, { "Sat:CalendricSaturday", "Sun:CalendricSunday" })
    if ws == 0 then
      eq(hls[1].group, "CalendricSunday")
      eq(hls[7].group, "CalendricSaturday")
    else
      eq(hls[6].group, "CalendricSaturday")
      eq(hls[7].group, "CalendricSunday")
    end
    local r = build(SAMPLE, { week_start = ws, anchor = date.week_start(date.ymd(2026, 10, 26), ws), top = date.week_start(date.ymd(2026, 10, 26), ws) })
    for _, h in ipairs(r.hls) do
      local txt = r.lines[h.row + 1]:sub(h.col + 1, h.end_col)
      if h.group == "CalendricSaturday" then
        assert(({ ["7"] = 1, ["14"] = 1, ["21"] = 1, ["28"] = 1, ["5"] = 1, ["31"] = 1 })[txt], txt) -- Saturdays of November (the first week of the month includes October dates)
      elseif h.group == "CalendricSunday" then
        assert(txt == "1" or txt == "8" or txt == "15" or txt == "22" or txt == "29" or txt == "6" or txt == "25")
      end
    end
  end
end

T["today highlight: shown regardless of the cursor and distinguishable from the cursor highlight"] = function()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], H.tmpdir()))
  local function hl(name)
    return child.lua_get(string.format("vim.api.nvim_get_hl(0, { name = %q, link = false })", name))
  end
  -- Both light and dark: Special foreground + bold/underline (the cursor is a background color, so they stay distinguishable when overlapping)
  for _, bgm in ipairs({ "light", "dark" }) do
    child.cmd("set background=" .. bgm)
    local t = hl("CalendricToday")
    eq({ t.fg, t.bold, t.underline }, { hl("Special").fg, true, true })
  end
  local function marks(ns, group)
    return child.lua_get(string.format([[(function()
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").%s, 0, -1, { details = true })) do
        if m[4].hl_group == %q then out[#out + 1] = { m[2], m[3], m[4].end_col } end
      end
      return out
    end)()]], ns, group))
  end
  -- Cursor on today: today's number range lies within the cursor range
  local today, cur = marks("ns", "CalendricToday"), marks("ns_cursor", "CalendricCursor")
  eq(#today, 1)
  eq(today[1][1], cur[1][1])
  eq(today[1][2] >= cur[1][2] and today[1][3] <= cur[1][3], true)
  -- Today's highlight stays when the cursor moves away
  child.type_keys("l")
  eq(marks("ns", "CalendricToday"), today)
  eq(marks("ns_cursor", "CalendricCursor")[1][2] > today[1][3], true)
end

T["with set number, line width equals the body width (window width - textoff) so the right vertical border is not cut off"] = function()
  local dir = H.tmpdir()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.lines = 40
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q } })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
  local function check()
    local info = child.fn.getwininfo(child.api.nvim_get_current_win())[1]
    local tw = info.width - info.textoff
    for _, l in ipairs(child.api.nvim_buf_get_lines(0, child.lua_get([[require("calendric").session.pad]]), -1, false)) do
      eq(child.fn.strdisplaywidth(l), tw)
    end
    return tw
  end
  local w0 = check()
  child.cmd("set number")
  child.lua("vim.wait(300)")
  local w1 = check()
  eq(w1 < w0, true)
  child.cmd("set nonumber")
  child.lua("vim.wait(300)")
  eq(check(), w0)
end

T["TODO events: checkbox mark, checked ones slightly dimmed"] = function()
  local hl = require("calendric.highlight")
  local r = build({
    ev("1", "할일", "2026-11-12", nil, { done = false }),
    ev("2", "끝남", "2026-11-12", nil, { done = true }),
    ev("3", "리뷰", "2026-11-13T13:00", nil, { all_day = false, tz = "Asia/Seoul", done = true }),
  }, { width = 120, cell_height = 5 })
  local text = table.concat(r.lines, "\n")
  eq(text:find("☐ 할일", 1, true) ~= nil, true)
  eq(text:find("☒ 끝남", 1, true) ~= nil, true)
  local groups = {}
  for _, h in ipairs(r.hls) do
    local seg = r.lines[h.row + 1]:sub(h.col + 1, h.end_col)
    for _, t in ipairs({ "할일", "끝남", "리뷰" }) do
      if seg:find(t, 1, true) then
        groups[t] = h.group
      end
    end
    if seg == "•" then
      groups.bullet = h.group
    end
  end
  eq(groups, {
    ["할일"] = "CalendricEvent",
    ["끝남"] = hl.done_group("CalendricEvent"),
    ["리뷰"] = hl.done_group(nil),
    bullet = hl.done_group(hl.bullet_group(nil)),
  })
  -- Dimmed: background blended toward the Normal background, still visible (not the same as the background)
  local function get(name)
    return vim.api.nvim_get_hl(0, { name = name, link = false })
  end
  local ev_bg, dim = get("CalendricEvent").bg, get(hl.done_group("CalendricEvent"))
  eq(dim.bg ~= nil and dim.bg ~= ev_bg and dim.fg ~= nil, true)
  -- Unchecking: back to the normal group
  local r2 = build({ ev("2", "끝남", "2026-11-12", nil, { done = false }) }, { width = 120, cell_height = 5 })
  for _, h in ipairs(r2.hls) do
    if r2.lines[h.row + 1]:sub(h.col + 1, h.end_col):find("끝남", 1, true) then
      eq(h.group, "CalendricEvent")
    end
  end
end

T["overlap groups display the count that does not fit horizontally"] = function()
  local events = {}
  for i = 1, 20 do
    events[i] = ev(tostring(i), "Meeting", "2026-11-03T10:00", "2026-11-03T11:00")
  end
  local r = build(events, { width = 120 })
  local lines = table.concat(r.lines, "\n")
  local _, count = lines:gsub("•", "")
  eq(count, 6)
  eq(lines:find("+14", 1, true) ~= nil, true)
end

return T
