local eq = MiniTest.expect.equality
local H = require("helpers")
local date = require("calendric.date")
local model = require("calendric.model")
local cursor = require("calendric.cursor")
local tz = require("calendric.tz")
local week = require("calendric.view.week")
local day = require("calendric.view.day")

local T = MiniTest.new_set()

local function ev(id, title, s, e, extra)
  return vim.tbl_extend("force", { id = id, title = title, start = s, ["end"] = e, all_day = not s:find("T"), updated = "x", calendar = "default" }, extra or {})
end

local SAMPLE = {
  ev("1", "Sprint 42 뮌가 이슈", "2026-11-02", "2026-11-05"),
  ev("2", "휴가", "2026-11-03"),
  ev("3", "회의", "2026-11-04T10:00", "2026-11-04T11:30", { tz = "Asia/Seoul", rrule = "FREQ=WEEKLY;BYDAY=WE", tags = { "work" }, desc = "정기 회의\n- 진행" }),
  ev("4", "미팅", "2026-11-04T10:30", "2026-11-04T11:00", { tz = "Asia/Seoul" }),
  ev("5", "리뷰", "2026-11-06T13:00", "2026-11-06T14:00", { tz = "Asia/Seoul" }),
}

local function build(view, over, events)
  local m = model.new({ display_tz = "Asia/Seoul" })
  for _, e in ipairs(events or SAMPLE) do
    assert(m:add(e))
  end
  m:expand(2026)
  local c = cursor.new("2026-11-04")
  local o = vim.tbl_extend("force", {
    model = m,
    store = H.store(),
    today = date.ymd(2026, 11, 4),
    cursor = c,
    width = 100,
    week_start = 1,
    hide_weekend = false,
    slot_minutes = 60,
    day_start = 8,
    day_end = 20,
    day_detail_min_width = 30,
    local_tz = "Asia/Seoul",
    extra_timezones = { "UTC" },
  }, over or {})
  return view.build(o), o
end

-- Line numbers (0-based) painted with each group's highlight
local function rows_of(r, group)
  local rows = {}
  for _, h in ipairs(r.hls) do
    if h.group == group then
      rows[#rows + 1] = h.row
    end
  end
  return rows
end

local function find_row(r, text)
  for i, l in ipairs(r.lines) do
    if l:find(text, 1, true) then
      return i - 1
    end
  end
end

T["week view: time slot highlight range (10:00-11:30 → 10 o'clock and 11 o'clock slots)"] = function()
  local r = build(week)
  local wed = date.ymd(2026, 11, 4)
  local s10, s11, s12 = r.locate(wed, 600), r.locate(wed, 660), r.locate(wed, 720)
  eq(s10.row + 1, s11.row)
  local function painted(p)
    for _, h in ipairs(r.hls) do
      if h.group == "CalendricEvent" and h.row == p.row and h.col >= p.col and h.end_col <= p.end_col then
        return true
      end
    end
    return false
  end
  eq({ painted(s10), painted(s11), painted(s12) }, { true, true, false })
  -- The title only in the start slot; overlapping events shown side by side
  assert(r.lines[s10.row + 1]:find("↻회의", 1, true) and r.lines[s10.row + 1]:find("미팅", 1, true))
  assert(not r.lines[s10.row + 1]:find("(+1)", 1, true))
  assert(not r.lines[s11.row + 1]:find("회의", 1, true))
  -- Time scale: local + UTC
  assert(r.lines[s10.row + 1]:find("│10:00│01:00│", 1, true))
end

T["week view: times not aligned to slot boundaries cover every slot they span, slot_minutes"] = function()
  local r = build(week, { slot_minutes = 30 }, { ev("1", "x", "2026-11-04T10:15", "2026-11-04T11:10", { tz = "Asia/Seoul" }) })
  local wed = date.ymd(2026, 11, 4)
  local painted = {}
  for _, slot in ipairs({ 570, 600, 630, 660, 690 }) do
    local p = r.locate(wed, slot)
    for _, h in ipairs(r.hls) do
      if h.group == "CalendricEvent" and h.row == p.row and h.col == p.col then
        painted[#painted + 1] = slot
      end
    end
  end
  eq(painted, { 600, 630, 660 }) -- 10:00~11:30 slots (starts 10:15, ends 11:10)
end

T["week view: all-day area placement (spans on top, lane separation, timed events excluded)"] = function()
  local r = build(week)
  local top = r.lines[2]
  assert(top:find("종일", 1, true) and top:find("Sprint 42 뮌가 이슈", 1, true))
  assert(r.lines[3]:find("휴가", 1, true))
  assert(not r.lines[2]:find("회의", 1, true) and not r.lines[3]:find("회의", 1, true))
  eq(find_row(r, "│08:00│"), 4 + 0) -- time slots start after the rule line
  -- The span range (Mon-Thu) has no │ between cells
  eq(select(2, top:gsub("│", "")), 7) -- 2 borders + 1 tz + 1 after the span (Thu) + 2 Fri/Sat + after Sun... = the 3 inner span separators removed
  -- Virtual cursor: no slot = all-day area
  eq(r.locate(date.ymd(2026, 11, 4), nil).row, 1)
end

T["week/day views: all-day event period display (off-screen dates only, weekday, same year/month omitted, title truncated when narrow)"] = function()
  local evs = {
    ev("1", "앞에서", "2026-10-28", "2026-11-03"),
    ev("2", "뒤로", "2026-11-05", "2026-11-10"),
    ev("3", "양쪽", "2026-10-30", "2026-12-02"),
    ev("4", "안쪽", "2026-11-03", "2026-11-04"),
  }
  local function line_of(r, title)
    return r.lines[find_row(r, title) + 1]
  end
  -- Week view (11-02 ~ 11-08)
  local r = build(week, { extra_timezones = {} }, evs)
  assert(line_of(r, "앞에서"):find("앞에서%s+10/28%(수%) %-%s"))
  assert(line_of(r, "뒤로"):find("뒤로%s+%- 10%(화%)%s")) -- same year/month shows the day only
  assert(line_of(r, "양쪽"):find("양쪽%s+10/30%(금%) %- 12/2%(수%)%s"))
  assert(not line_of(r, "안쪽"):find("(", 1, true)) -- omitted when both start and end are visible
  -- Day view (11-04): only the visible day
  r = build(day, { extra_timezones = {} }, evs)
  assert(line_of(r, "안쪽"):find("안쪽%s+3%(화%) %-%s"))
  assert(line_of(r, "양쪽"):find("양쪽%s+10/30%(금%) %- 12/2%(수%)%s"))
  -- Narrow width: the period stays, the title is truncated
  r = build(day, { extra_timezones = {}, width = 40 }, { ev("5", "아주 긴 제목의 종일 일정", "2026-10-30", "2026-12-02") })
  local l = r.lines[find_row(r, "10/30(금) - 12/2(수)") + 1]
  assert(l:find("│ 아주 긴.. 10/30(금) - 12/2(수) │", 1, true), l)
  -- Other years include the year; an end date hidden by weekend hiding is still shown in the period
  eq(week.period(date.ymd(2025, 12, 30), date.ymd(2026, 1, 3), {}, date.ymd(2026, 1, 1), date.ymd(2026, 1, 2)), "2025/12/30(화) - 3(토)")
  r = build(week, { extra_timezones = {}, hide_weekend = true }, { ev("6", "주말까지", "2026-11-05", "2026-11-07") })
  assert(line_of(r, "주말까지"):find("%- 7%(토%)"))
end

T["week view: display time range extension, current time slot, weekend hiding"] = function()
  local r = build(week, nil, { ev("1", "새벽", "2026-11-04T05:30", "2026-11-04T06:30", { tz = "Asia/Seoul" }) })
  eq(r.range, { first = 300, last = 1140 }) -- from 05:00
  local now = (tz.parse_stamp("2026-11-04T11:15"))
  r = build(week, { now = now })
  local rows = rows_of(r, "CalendricNow")
  eq(rows, { find_row(r, "│11:00│"), find_row(r, "│11:00│") }) -- local + UTC scale
  local slot = 15 * 60
  now = (tz.parse_stamp("2026-11-04T15:20"))
  local function now_hls(res)
    local out = {}
    for _, h in ipairs(res.hls) do
      if h.group == "CalendricNowSlot" then
        out[#out + 1] = h
      end
    end
    return out
  end
  r = build(week, { now = now, today = date.ymd(2026, 11, 4) })
  local hs = now_hls(r)
  eq(#hs, 1)
  eq(hs[1].row, r.locate(date.ymd(2026, 11, 4), slot).row)
  eq(#now_hls(build(week, { now = now, today = date.ymd(2026, 10, 1) })), 0) -- not shown if there is no today column
  r = build(week, { hide_weekend = true })
  eq(select(2, r.lines[2]:gsub("│", "")) <= 8, true)
  eq(r.locate(date.ymd(2026, 11, 7), 600), nil)
end

T["current time slot over events: event colors kept, CalendricNowEvent overlay (day/week views)"] = function()
  local function hls_at(r, row, group)
    local out = {}
    for _, h in ipairs(r.hls) do
      if h.row == row and h.group == group then
        out[#out + 1] = h
      end
    end
    return out
  end
  -- Day view, now over overlapping events (lanes side by side): overlay over the whole cell, event colors stay
  local r = build(day, { now = (tz.parse_stamp("2026-11-04T10:15")) })
  local p = r.locate(date.ymd(2026, 11, 4), 600)
  local ov = hls_at(r, p.row, "CalendricNowEvent")
  eq(#ov, 1)
  eq({ ov[1].col, ov[1].end_col }, { p.col, p.end_col })
  eq(#hls_at(r, p.row, "CalendricEvent"), 2) -- both lanes keep the event background
  eq(#hls_at(r, p.row, "CalendricNowSlot"), 0)
  -- Day view, now in a slot without events: background as before, no overlay
  r = build(day, { now = (tz.parse_stamp("2026-11-04T15:20")) })
  p = r.locate(date.ymd(2026, 11, 4), 900)
  eq(#hls_at(r, p.row, "CalendricNowSlot"), 1)
  eq(#rows_of(r, "CalendricNowEvent"), 0)
  -- Week view, now over a single event in today's column (other columns untouched)
  r = build(week, { now = (tz.parse_stamp("2026-11-06T13:40")), today = date.ymd(2026, 11, 6) })
  p = r.locate(date.ymd(2026, 11, 6), 780)
  ov = hls_at(r, p.row, "CalendricNowEvent")
  eq(#ov, 1)
  eq({ ov[1].col, ov[1].end_col }, { p.col, p.end_col })
  eq(#hls_at(r, p.row, "CalendricEvent"), 1)
  eq(#rows_of(r, "CalendricNowEvent"), 1)
  eq(#rows_of(r, "CalendricNowSlot"), 0)
end

T["week view: event_idx selection cycles through overlaps"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  local r, o = build(week)
  o.cursor.slot, o.cursor.event_idx = 600, 2
  r = week.build(o)
  local row = r.locate(date.ymd(2026, 11, 4), 600).row
  assert(r.lines[row + 1]:find("미팅", 1, true) and r.lines[row + 1]:find("회의", 1, true))
end

T["week view: overlapping events get a cell per lane, click position tells events apart"] = function()
  local r = build(week)
  local p = r.locate(date.ymd(2026, 11, 4), 600)
  local line = r.lines[p.row + 1]
  local left = vim.fn.strdisplaywidth(line:sub(1, p.col)) + 2
  local right = vim.fn.strdisplaywidth(line:sub(1, p.end_col)) - 2
  eq(r.hit(p.row, left).ev.title, "회의")
  eq(r.hit(p.row, right).ev.title, "미팅")
end

T["week view: clicking a lane without events gives no event"] = function()
  local r = build(week, { slot_minutes = 30 }, {
    ev("a", "First", "2026-11-04T09:00", "2026-11-04T10:00", { tz = "Asia/Seoul" }),
    ev("b", "Second", "2026-11-04T09:30", "2026-11-04T11:00", { tz = "Asia/Seoul" }),
  })
  local p = r.locate(date.ymd(2026, 11, 4), 600) -- 10:00 slot: only the right lane has Second
  local line = r.lines[p.row + 1]
  local left = vim.fn.strdisplaywidth(line:sub(1, p.col)) + 2
  local right = vim.fn.strdisplaywidth(line:sub(1, p.end_col)) - 2
  eq(r.hit(p.row, left).ev, nil)
  eq(r.hit(p.row, right).ev.title, "Second")
end

T["week/day views: several events in one overlap lane within a slot show the first with (+N)"] = function()
  local evs = {
    ev("a", "Alpha", "2026-11-04T09:00", "2026-11-04T09:15", { tz = "Asia/Seoul" }),
    ev("b", "Bravo", "2026-11-04T09:20", "2026-11-04T09:40", { tz = "Asia/Seoul" }),
    ev("c", "Charlie", "2026-11-04T09:30", "2026-11-04T10:30", { tz = "Asia/Seoul" }),
    ev("d", "Delta", "2026-11-04T09:45", "2026-11-04T09:50", { tz = "Asia/Seoul" }),
  }
  for _, view in ipairs({ week, day }) do
    local r = build(view, { width = 200 }, evs)
    local p = r.locate(date.ymd(2026, 11, 4), 540)
    local line = r.lines[p.row + 1]
    -- Lane 1 holds Alpha, Bravo, Delta: Alpha shown with (+2); lane 2 shows Charlie
    assert(line:find("Alpha%s*%(%+2%)"), line)
    assert(line:find("Char", 1, true), line)
    assert(not line:find("Delta", 1, true), line)
    eq(r.hit(p.row, vim.fn.strdisplaywidth(line:sub(1, p.col)) + 2).ev.title, "Alpha")
  end
end

T["week/day views: timed events show the time with the title; when narrow, start time only or title only; column alignment kept"] = function()
  local function widths_ok(r)
    local w -- nvim_strwidth: strdisplaywidth adds cells for wide characters straddling the window width boundary, which drifts on long lines
    for _, l in ipairs(r.lines) do
      w = w or vim.api.nvim_strwidth(l)
      eq(vim.api.nvim_strwidth(l), w)
    end
  end
  local one = { ev("a", "리뷰", "2026-11-04T10:15", "2026-11-04T11:40", { tz = "Asia/Seoul" }) }
  -- Wide cell: start-end time + title
  local r = build(week, { width = 200 }, one)
  assert(table.concat(r.lines, "\n"):find("│ 10:15-11:40 리뷰", 1, true))
  widths_ok(r)
  r = build(day, {}, one)
  assert(table.concat(r.lines, "\n"):find("│ 10:15-11:40 리뷰", 1, true))
  widths_ok(r)
  -- If the width can't fit both start and end times, start time only; if that doesn't fit either, title only
  r = build(week, { width = 100, extra_timezones = {} }, one)
  assert(table.concat(r.lines, "\n"):find("│ 10:15 리뷰", 1, true))
  r = build(week, { width = 80, extra_timezones = {} }, one)
  local text = table.concat(r.lines, "\n")
  assert(text:find("│ 리뷰", 1, true) and not text:find("10:15 ", 1, true))
  -- Without an end time, start time only
  r = build(week, { width = 200 }, { ev("b", "점심", "2026-11-04T12:00", nil, { tz = "Asia/Seoul" }) })
  text = table.concat(r.lines, "\n")
  assert(text:find("│ 12:00 점심", 1, true) and not text:find("12:00-", 1, true))
  -- Overlap lanes, (+N) groups: line width (column alignment) is kept even in narrow cells
  for _, w in ipairs({ 60, 80, 100, 200 }) do
    widths_ok(build(week, { width = w }))
    widths_ok(build(day, { width = w }))
    for _, n in ipairs({ 3, 6 }) do
      local evs = {}
      for k = 1, n do
        evs[k] = ev("o" .. k, "겹침" .. k, "2026-11-04T10:0" .. (k - 1), "2026-11-04T11:00", { tz = "Asia/Seoul" })
      end
      widths_ok(build(week, { width = w }, evs))
      widths_ok(build(day, { width = w }, evs))
    end
  end
end

T["week/day views: location after the title when it fits, on the row below the title in taller blocks, omitted otherwise"] = function()
  local function evs(loc)
    return {
      ev("a", "휴가", "2026-11-03", nil, { location = loc }),
      ev("b", "점심", "2026-11-04T12:00", "2026-11-04T13:00", { tz = "Asia/Seoul", location = loc }),
      ev("c", "회의", "2026-11-05T09:00", "2026-11-05T11:00", { tz = "Asia/Seoul", location = loc }),
    }
  end
  local function widths_ok(r)
    for _, l in ipairs(r.lines) do
      eq(vim.api.nvim_strwidth(l), vim.api.nvim_strwidth(r.lines[1]))
    end
  end
  for _, view in ipairs({ week, day }) do
    local over = view == day and { cursor = cursor.new("2026-11-04") } or {}
    local r = build(view, vim.tbl_extend("force", { width = 200 }, over), evs("식당"))
    local text = table.concat(r.lines, "\n")
    assert(text:find("12:00-13:00 점심 · 식당 ", 1, true)) -- one-row block: appended to the title line
    if view == week then
      assert(text:find("│ 휴가 · 식당 ", 1, true)) -- all-day area
      -- Two-row block: title row without the location, the location on the next row
      local row = find_row(r, "09:00-11:00 회의")
      assert(not r.lines[row + 1]:find("식당", 1, true))
      assert(r.lines[row + 2]:find("│ 식당 ", 1, true))
      eq(r.lines[row + 3]:find("식당", 1, true), nil)
    end
    widths_ok(r)
    -- Too narrow for title and location: the title line is drawn as without a location
    local narrow = build(view, vim.tbl_extend("force", { width = view == week and 80 or 30 }, over), evs("아주 긴 장소 이름"))
    eq(narrow.lines[find_row(narrow, "점심") + 1], build(view, vim.tbl_extend("force", { width = view == week and 80 or 30 }, over), evs(nil)).lines[find_row(narrow, "점심") + 1])
    widths_ok(narrow)
  end
  -- The location line is shortened in a narrow column
  local r = build(week, { width = 80 }, evs("아주 긴 장소 이름"))
  local row = find_row(r, "회의")
  assert(r.lines[row + 2]:find("│ 아주..", 1, true) or r.lines[row + 2]:find("│ 아주 ..", 1, true), r.lines[row + 2])
  -- Detail lines
  local _, o = build(day, {}, evs("식당"))
  assert(vim.tbl_contains(day.detail(o.model, o.store, o.model.events.b, o), "장소: 식당"))
end

T["day view: detail panel / hidden when off or narrow, recurrence rule"] = function()
  assert(not table.concat(build(day).lines, "\n"):find("상세", 1, true)) -- default: off
  local r, o = build(day, { panel_width = 35 })
  local text = table.concat(r.lines, "\n")
  assert(text:find("상세", 1, true) and text:find("종일", 1, true))
  assert(r.lines[2]:find("일정", 1, true))
  assert(text:find("│ Sprint 42 뮌가 이슈", 1, true) and not text:find("◂", 1, true)) -- 11/2~5 span, 4 days → title without symbols
  eq(r.header:find("2026-11-04%#CalendricHeader# Wed", 1, true) ~= nil, true)
  assert(r.header:find("KST +09:00", 1, true))
  -- Details of the selected event
  o.cursor.event_idx = 1
  local list = o.model:events_on(date.ymd(2026, 11, 4))
  local lines = day.detail(o.model, o.store, list[1], o)
  eq(lines[1], list[1].title .. " ↻")
  eq(lines[2], "10:00-11:30 KST")
  eq(lines[3], "01:00-02:30 UTC")
  assert(vim.tbl_contains(lines, "반복: 매주 수요일"))
  assert(vim.tbl_contains(lines, "tags: work"))
  assert(vim.tbl_contains(lines, "정기 회의"))
  -- Narrow window: detail panel hidden
  -- Placement: right if wide, bottom if narrow (35% of window height), hidden if the bottom doesn't fit either
  eq({ day.panel_place(88, day.PANEL_RATIO, 40, 30) }, { 35 })
  eq({ day.panel_place(38, day.PANEL_RATIO, 40, 30) }, { nil, 14 })
  eq({ day.panel_place(38, day.PANEL_RATIO, 14, 30) }, {})
  -- Events in another time zone also show their original time zone
  local m2 = model.new({ display_tz = "Asia/Seoul" })
  m2:add(ev("9", "NY", "2026-11-04T09:00", "2026-11-04T10:00", { tz = "America/New_York" }))
  local l2 = day.detail(m2, o.store, m2:events_on(date.ymd(2026, 11, 5))[1] or m2:events_on(date.ymd(2026, 11, 4))[1], o)
  assert(vim.tbl_contains(l2, "23:00-00:00 KST") or l2[2]:find("KST", 1, true))
  assert(l2[#l2 - 1]:find("America/New_York", 1, true) or vim.tbl_contains(vim.tbl_map(function(l) return l:find("America/New_York", 1, true) ~= nil end, l2), true))
end

T["day view: detail tz abbreviations follow the event time, not now"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  m:add(ev("s", "여름", "2026-07-15T21:00", "2026-07-15T22:00", { tz = "America/New_York" }))
  m:add(ev("w", "겨울", "2026-01-15T21:00", "2026-01-15T22:00", { tz = "America/New_York" }))
  local o = { local_tz = "Asia/Seoul", extra_timezones = { "America/New_York" } }
  local function detail(id)
    return day.detail(m, H.store(), m.events[id], o)
  end
  eq(detail("s")[2], "10:00-11:00 KST")
  eq(detail("s")[3], "2026-07-15 21:00-2026-07-15 22:00 EDT")
  eq(detail("s")[4], "21:00-22:00 EDT (America/New_York)")
  eq(detail("w")[3], "2026-01-15 21:00-2026-01-15 22:00 EST")
  eq(detail("w")[4], "21:00-22:00 EST (America/New_York)")
end

T["day view: detail original tz line of a multi-day event uses the event tz dates"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  m:add(ev("x", "출장", "2026-12-01T22:00", "2026-12-03T10:00", { tz = "America/New_York" }))
  local l = day.detail(m, H.store(), m.events.x, { local_tz = "Asia/Seoul" })
  eq(l[2], "2026-12-02 12:00-2026-12-04 00:00 KST")
  eq(l[3], "2026-12-01 22:00-2026-12-03 10:00 EST (America/New_York)")
end

-- ===== Session: view switching / movement =====
T["day view: long detail panel lines wrap to the indent"] = function()
  eq(day.wrap("abcdefghij", 4), { "abcd", "efgh", "ij" })
  eq(day.wrap("짧은 줄", 20), { "짧은 줄" })
  eq(day.wrap("abc def", 3), { "abc", "def" }) -- spaces at the start of a wrapped line are dropped
  -- Hangul (2 cells): moves to the next line when straddling the boundary
  eq(day.wrap("가나다", 5), { "가나", "다" })
  -- Aligns to leading spaces, or the body start column after a list marker
  eq(day.wrap("  가나다라마바", 8), { "  가나다", "  라마바" })
  eq(day.wrap("  - 가나다라마바", 10), { "  - 가나다", "    라마바" })
  eq(day.wrap("12) 가나다라마", 9), { "12) 가나", "    다라", "    마" })
  -- Tabs expand relative to the line start, then fit that width
  eq(day.wrap("1.\t가나다라마바사", 14), { "1.      가나다", "        라마바", "        사" })
  -- If the indent is at least the width, no indent
  eq(day.wrap("      가나다", 4), { "    ", "가나", "다" })
  for _, l in ipairs(day.wrap("- 긴 한글 설명 문장이 패널 폭을 넘는다 abc", 11)) do
    assert(vim.fn.strdisplaywidth(l) <= 11)
  end
  -- Every line of a wrapped title is a title line
  local m = model.new({ display_tz = "Asia/Seoul" })
  local e = ev("w", "abcdefghij", "2026-11-04", nil, { desc = "body" })
  m:add(e)
  m:expand(2026)
  local lines, titles, owners = day.panel_lines(m, m:events_on(date.ymd(2026, 11, 4)), 4)
  eq(lines, { "abcd", "efgh", "ij", "body" })
  eq({ titles[1].id, titles[2].id, titles[3].id, titles[4] }, { "w", "w", "w", nil })
  -- Every line of the block (title and desc) belongs to the event; the separator between events belongs to none
  m:add(ev("x", "xy", "2026-11-04", nil, { desc = "z" }))
  m:expand(2026)
  lines, titles, owners = day.panel_lines(m, m:events_on(date.ymd(2026, 11, 4)), 4)
  eq(lines, { "abcd", "efgh", "ij", "body", "", "xy", "z" })
  eq(vim.tbl_map(function(k)
    return owners[k] and owners[k].id or "-"
  end, { 1, 2, 3, 4, 5, 6, 7 }), { "w", "w", "w", "w", "-", "x", "x" })
end

local child = MiniTest.new_child_neovim()

local function start(setup_extra, preload)
  local dir = H.tmpdir()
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

local function S(expr)
  return child.lua_get("require('calendric').session." .. expr)
end

T["view switching: m/w/gd and :Calendric view keep the date"] = function()
  start()
  child.cmd("Calendric goto 2026-12-02")
  eq(S("view"), "month")
  child.type_keys("gw")
  eq({ S("view"), S("cursor.date") }, { "week", "2026-12-02" })
  child.type_keys("l")
  eq(S("cursor.date"), "2026-12-03")
  child.type_keys("gd")
  eq({ S("view"), S("cursor.date") }, { "day", "2026-12-03" })
  child.type_keys("l")
  eq(S("cursor.date"), "2026-12-04")
  child.type_keys("gm")
  eq({ S("view"), S("cursor.date") }, { "month", "2026-12-04" })
  child.cmd("Calendric view week")
  eq(S("view"), "week")
  child.cmd("Calendric view bogus")
  eq(S("view"), "week")
  eq(child.lua_get([[require("calendric").complete("", "Calendric view ")]]), { "month", "week", "day" })
  child.stop()
end

T["week/day views: j/k slot movement, all-day area above the first slot, h/l week boundary"] = function()
  start("{ slot_minutes = 60 }")
  child.type_keys("gw")
  eq(S("cursor.slot"), vim.NIL)
  child.type_keys("j")
  eq(S("cursor.slot"), 420)
  child.type_keys("j", "j")
  eq(S("cursor.slot"), 540)
  child.type_keys("k", "k", "k")
  eq(S("cursor.slot"), vim.NIL)
  child.type_keys("k")
  eq(S("cursor.slot"), vim.NIL)
  child.type_keys("j", "j", "j", "j", "j", "j", "j", "j", "j", "j", "j", "j", "j") -- stops at the last slot (19:00)
  eq(S("cursor.slot"), 1140)
  -- 2026-11-24 Tue → l 5 times reaches the next week
  child.type_keys("l", "l", "l", "l", "l", "l")
  eq(S("cursor.date"), "2026-11-30")
  child.type_keys("gd", "j")
  eq(S("cursor.slot"), 1140)
  child.stop()
end

T["week view: rendering, cursor extmark, return to month view"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", { { id = "A", title = "회의", start = "2026-11-24T10:00", ["end"] = "2026-11-24T11:00", tz = "Asia/Seoul" } })
  child.type_keys("gw", "j", "j", "j")
  local lines = child.api.nvim_buf_get_lines(0, 0, -1, false)
  local text = table.concat(lines, "\n")
  assert(text:find("회의", 1, true))
  local marks = child.api.nvim_buf_get_extmarks(0, child.api.nvim_create_namespace("calendric_cursor"), 0, -1, { details = true })
  eq(#marks, 1)
  eq(marks[1][4].hl_group, "CalendricCursorEvent")
  eq(lines[marks[1][2] + 1]:find("│10:00", 1, true) ~= nil, true)
  assert(child.lua_get([[vim.wo.winbar]]):find("Tue 24", 1, true))
  child.type_keys("gm")
  child.o.lines = 60 -- enlarge the window so the small cell height allows scrolling (the top week stays after resize)
  child.lua("vim.wait(100, function() return false end)")
  -- Month view weekday header: a box closed top and bottom (overlay on the top 3 lines of the main window, no split)
  eq(child.lua_get([[#vim.api.nvim_tabpage_list_wins(0)]]), 1)
  local function header()
    return child.lua_get([[(function()
      local out = {}
      local ms = vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })
      for _, m in ipairs(ms) do
        local t = {}
        for _, c in ipairs(m[4].virt_text) do t[#t + 1] = c[1] end
        out[#out + 1] = { m[2], table.concat(t) }
      end
      return { top = vim.fn.line("w0") - 1, marks = out }
    end)()]])
  end
  local h = header()
  eq(#h.marks, 4)
  eq(h.marks[1][1], h.top)
  assert(h.marks[1][2]:find("┌", 1, true) and h.marks[2][2]:find("Mon", 1, true) and h.marks[3][2]:find("├", 1, true))
  -- The header stays on the top 3 lines after scrolling
  child.type_keys("<C-e>")
  child.type_keys("<C-e>")
  child.lua("vim.wait(100, function() return false end)")
  h = header()
  eq(#h.marks, 4)
  eq(h.marks[1][1], h.top)
  assert(h.marks[4][2]:find("2 Nov 2026", 1, true))
  child.stop()
end

T["week/day views: text contrasts with the background even when the cursor is on an event cell (dark/light)"] = function()
  for _, bg in ipairs({ "dark", "light" }) do
    start(string.format("{ day_start = 8, slot_minutes = 60, theme = %q }", bg), { { id = "A", title = "회의", start = "2026-11-24T10:00", ["end"] = "2026-11-24T11:00", tz = "Asia/Seoul" } })
    child.o.background = bg
    for _, v in ipairs({ "gw", "gd" }) do
      child.type_keys(v)
      child.lua("require('calendric').session.cursor.slot = 600; require('calendric.render').place_cursor(require('calendric').session)")
      -- Actual fg/bg of the cursor cell text: attributes missing from the cursor group come from the event group below (same rule as extmark highlight blending)
      local ratio = child.lua_get([[(function()
        local r = require("calendric.render")
        local m = vim.api.nvim_buf_get_extmarks(0, r.ns_cursor, 0, -1, { details = true })[1]
        local line = vim.api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]
        assert(line:sub(m[3] + 1, m[4].end_col):find("회의", 1, true))
        local ev = vim.api.nvim_get_hl(0, { name = "CalendricEvent", link = false })
        local cur = vim.api.nvim_get_hl(0, { name = m[4].hl_group, link = false })
        local fg, bg = cur.fg or ev.fg, cur.bg or ev.bg
        local function lum(c)
          local sum = 0
          for i, shift in ipairs({ 16, 8, 0 }) do
            local x = (math.floor(c / 2 ^ shift) % 256) / 255
            x = x <= 0.04045 and x / 12.92 or ((x + 0.055) / 1.055) ^ 2.4
            sum = sum + ({ 0.2126, 0.7152, 0.0722 })[i] * x
          end
          return sum
        end
        local a, b = lum(fg), lum(bg)
        return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05)
      end)()]])
      eq({ bg, v, ratio >= 4.5 }, { bg, v, true })
    end
  end
  child.stop()
end

T["day view: j steps through all-day events one at a time, K detail float without a panel, independent of weekend hiding"] = function()
  start("{ hide_weekend = true }", {
    { id = "A", title = "등산", start = "2026-11-28", desc = "산에 간다" },
    { id = "B", title = "독서", start = "2026-11-28" },
  })
  child.cmd("Calendric goto 2026-11-28") -- Saturday: weekends hidden, so the day view
  eq({ S("view"), S("cursor.date") }, { "day", "2026-11-28" })
  eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, vim.NIL }) -- all-day row 1
  child.type_keys("j")
  eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, 2 }) -- all-day row 2
  child.type_keys("K")
  eq(#child.api.nvim_list_wins(), 2) -- 80 columns: no detail panel, so a float
  local title = child.lua_get([[vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(vim.api.nvim_list_wins()[2]), 0, 1, false)[1] ]])
  assert(child.api.nvim_buf_get_lines(0, 4, 5, false)[1]:find("│ " .. title, 1, true)) -- the event on all-day row 2
  child.type_keys("k")
  eq(#child.api.nvim_list_wins(), 1) -- moving closes the float
  eq(S("cursor.lane"), vim.NIL)
  child.type_keys("k") -- stops at the top
  eq(S("cursor.lane"), vim.NIL)
  child.type_keys("j", "j")
  eq(S("cursor.slot"), 0 + S("range.first"))
  child.type_keys("k")
  eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, 2 }) -- going up from a slot goes to the last all-day row
  -- Back in the month view with weekends hidden, the cursor snaps to Monday
  child.type_keys("gm")
  eq(S("cursor.date"), "2026-11-30")
  child.stop()
end

local OVERLAP = {
  { id = "A", title = "종일1", start = "2026-11-24", desc = "첫째 줄\n  둘째 줄" },
  { id = "B", title = "종일2", start = "2026-11-24" },
  { id = "C", title = "회의", start = "2026-11-24T10:00", ["end"] = "2026-11-24T11:00", tz = "Asia/Seoul", desc = "회의 상세" },
  { id = "D", title = "미팅", start = "2026-11-24T10:30", ["end"] = "2026-11-24T11:30", tz = "Asia/Seoul", desc = "미팅 상세" },
  { id = "E", title = "다음날", start = "2026-11-25T10:00", ["end"] = "2026-11-25T11:00", tz = "Asia/Seoul" },
}

-- Text of the cell where the cursor extmark sits
local function cursor_text()
  return child.lua_get([[(function()
    local m = vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_cursor, 0, -1, { details = true })[1]
    local line = vim.api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]
    return line:sub(m[3] + 1, m[4].end_col)
  end)()]])
end

T["day view: overlapping events move lanes with h/l, and the date at the boundary"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  child.type_keys("gd", "j", "j", "j", "j") -- all-day row 2 → 08:00 → 09:00 → 10:00
  eq(S("cursor.slot"), 600)
  eq(S("cursor.lane"), vim.NIL)
  assert(cursor_text():find("회의", 1, true) and not cursor_text():find("미팅", 1, true))
  child.type_keys("l")
  eq({ S("cursor.date"), S("cursor.lane") }, { "2026-11-24", 2 })
  assert(cursor_text():find("미팅", 1, true))
  child.type_keys("j") -- 11:00: only the meeting spans it, but it's an overlap group so the lane is kept
  eq({ S("cursor.slot"), S("cursor.lane") }, { 660, 2 })
  child.type_keys("k", "l") -- l on the rightmost lane → next day, first lane
  eq({ S("cursor.date"), S("cursor.slot"), S("cursor.lane") }, { "2026-11-25", 600, vim.NIL })
  child.type_keys("h") -- rightmost lane of the previous day
  eq({ S("cursor.date"), S("cursor.lane") }, { "2026-11-24", 2 })
  child.type_keys("h", "h") -- first lane → previous day
  eq(S("cursor.date"), "2026-11-23")
  child.type_keys("2l") -- count: 23rd → first lane of the 24th → second lane
  eq({ S("cursor.date"), S("cursor.lane") }, { "2026-11-24", 2 })
  -- h/l in the all-day area move the date
  child.type_keys("gg", "j", "l")
  eq({ S("cursor.date"), S("cursor.slot") }, { "2026-11-25", vim.NIL })
  child.stop()
end

T["day view: the detail panel collects the detail text of all events that day, K does not go to the panel, i edits"] = function()
  local dir = start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  -- Wait for the debounced (30ms) redraw: if it draws late after K, CursorMoved closes the detail float
  child.lua("vim.wait(300, function() return false end)")
  child.type_keys("gd", "zp")
  local lines = child.api.nvim_buf_get_lines(0, 0, -1, false)
  -- Detail column: header + one body cell (the all-day/time separator doesn't cross the detail column)
  assert(lines[2]:find("상세", 1, true))
  local sep = lines[6]
  assert(sep:find("┤", 1, true) and not sep:find("┤.*─", 1, false))
  -- Collects the desc of the day's events regardless of the cursor (excludes allday2 without desc and other days' events)
  local function panel()
    local out = {}
    for _, l in ipairs(child.api.nvim_buf_get_lines(0, 3, -2, false)) do -- below the column titles ~ before the bottom border
      local body = l:sub(1, -#"│" - 1) -- after stripping the trailing border, the detail cell follows the last vertical line (│ or ┤)
      local cut = math.max(select(2, body:find(".*│")) or 0, select(2, body:find(".*┤")) or 0)
      out[#out + 1] = (body:sub(cut + 1):gsub("%s+$", ""))
    end
    while out[#out] == "" do
      out[#out] = nil
    end
    return out
  end
  local expect = { "종일1", "첫째 줄", "  둘째 줄", "", "10:00 회의", "회의 상세", "", "10:30 미팅", "미팅 상세" }
  eq(panel(), expect)
  child.type_keys("j", "j", "j", "j", "l") -- 10:00 second lane (meeting)
  eq(panel(), expect)
  -- K shows the detail float instead of going to the detail panel
  child.type_keys("K")
  eq(S("cursor.panel"), vim.NIL)
  eq(#child.api.nvim_list_wins(), 2)
  child.type_keys("j")
  eq(#child.api.nvim_list_wins(), 1)
  child.type_keys("k")
  -- Editing is the i edit float on an event
  child.type_keys("i")
  eq(child.bo.filetype, "calendric-edit")
  local buf = child.api.nvim_buf_get_lines(0, 0, -1, false)
  eq(buf[1], "title: 미팅")
  buf[#buf + 1] = "바뀐 상세" -- append after the last desc line
  child.api.nvim_buf_set_lines(0, 0, -1, false, buf)
  child.cmd("write")
  eq(#child.api.nvim_list_wins(), 1)
  local saved = vim.json.decode(H.read(dir .. "/default/2026.json")).events
  local desc
  for _, e in ipairs(saved) do
    if e.id == "D" then
      desc = e.desc
    end
  end
  assert(desc:find("바뀐 상세", 1, true))
  assert(table.concat(panel(), "\n"):find("바뀐 상세", 1, true))
  child.stop()
end

T["day view: detail panel title emphasis, the cursor cell event's title is emphasized more and updates on cursor movement"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  child.type_keys("gd", "zp")
  -- Detail panel title highlights: group -> list of painted texts
  local function titles()
    return child.lua_get([[(function()
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns, 0, -1, { details = true })) do
        local g = m[4].hl_group
        if g == "CalendricPanelTitle" or g == "CalendricPanelTitleCursor" then
          local line = vim.api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]
          out[g] = out[g] or {}
          table.insert(out[g], line:sub(m[3] + 1, m[4].end_col))
        end
      end
      return out
    end)()]])
  end
  eq(titles(), { CalendricPanelTitleCursor = { "종일1" }, CalendricPanelTitle = { "10:00 회의", "10:30 미팅" } })
  child.type_keys("j") -- allday2: no desc so not in the panel, no emphasized title
  eq(titles(), { CalendricPanelTitle = { "종일1", "10:00 회의", "10:30 미팅" } })
  child.type_keys("j") -- 08:00 empty cell: no emphasis
  eq(titles(), { CalendricPanelTitle = { "종일1", "10:00 회의", "10:30 미팅" } })
  child.type_keys("j", "j") -- 10:00 first lane ("회의")
  eq(titles(), { CalendricPanelTitle = { "종일1", "10:30 미팅" }, CalendricPanelTitleCursor = { "10:00 회의" } })
  child.type_keys("l") -- second lane ("미팅")
  eq(titles(), { CalendricPanelTitle = { "종일1", "10:00 회의" }, CalendricPanelTitleCursor = { "10:30 미팅" } })
  child.stop()
end

T["detail panel: the emphasized event's whole block gets a panel-width background box and its title an underline"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  child.type_keys("gd", "zp")
  -- Buffer highlights of the day view panel: group -> list of painted texts
  local function groups()
    return child.lua_get([[(function()
      local out = {}
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns, 0, -1, { details = true })) do
        local g = m[4].hl_group
        if g == "CalendricPanelBlock" or g == "CalendricPanelTitleCursor" then
          local line = vim.api.nvim_buf_get_lines(0, m[2], m[2] + 1, false)[1]
          out[g] = out[g] or {}
          table.insert(out[g], line:sub(m[3] + 1, m[4].end_col))
        end
      end
      return out
    end)()]])
  end
  local g = groups()
  eq(g.CalendricPanelTitleCursor, { "종일1" })
  eq(#g.CalendricPanelBlock, 3) -- title + 2 desc lines, not the separator or other events
  assert(vim.startswith(g.CalendricPanelBlock[1], "종일1") and vim.startswith(g.CalendricPanelBlock[2], "첫째 줄"))
  assert(vim.startswith(g.CalendricPanelBlock[3], "  둘째 줄"))
  local widths = vim.tbl_map(function(t)
    return child.fn.strdisplaywidth(t)
  end, g.CalendricPanelBlock)
  eq(widths[1] == widths[2] and widths[2] == widths[3] and widths[1] > 20, true) -- same width: a rectangle across the panel
  child.type_keys("j", "j", "j", "j") -- 10:00 first lane ("회의")
  g = groups()
  eq(g.CalendricPanelTitleCursor, { "10:00 회의" })
  eq(#g.CalendricPanelBlock, 2)
  assert(vim.startswith(g.CalendricPanelBlock[2], "회의 상세"))
  -- Title: Title glyphs + underline on the block background
  local hl = child.lua_get("vim.api.nvim_get_hl(0, { name = 'CalendricPanelTitleCursor', link = false })")
  local block = child.lua_get("vim.api.nvim_get_hl(0, { name = 'CalendricPanelBlock', link = false })")
  eq(hl.underline, true)
  eq(hl.bg, block.bg)
  eq(hl.fg, child.lua_get("vim.api.nvim_get_hl(0, { name = 'Title', link = false }).fg"))
  child.stop()
end

-- Overlay panel chunks (month view right panel, bottom panel): group -> list of chunk texts
local function overlay_groups()
  return child.lua_get([[(function()
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })) do
      for _, ch in ipairs(m[4].virt_text or {}) do
        local g = ch[2]
        if g == "CalendricPanelBlock" or g == "CalendricPanelTitleCursor" then
          out[g] = out[g] or {}
          table.insert(out[g], ch[1])
        end
      end
    end
    return out
  end)()]])
end

T["detail panel: block box and title underline also in the month view right panel and the bottom panel"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  child.o.lines = 30
  child.lua("vim.wait(100, function() return false end)")
  child.type_keys("zp")
  eq(overlay_groups(), {}) -- nothing picked: no emphasis
  child.type_keys("<Tab>")
  local function check(where)
    local g = overlay_groups()
    eq(#g.CalendricPanelTitleCursor, 1)
    -- Picked event block: title line rest + every desc line fill the panel width
    local w = S("panel.width")
    local title = g.CalendricPanelTitleCursor[1]
    local rest = 0
    for _, t in ipairs(g.CalendricPanelBlock) do
      if t:match("^%s*$") then
        rest = rest + 1
        eq(child.fn.strdisplaywidth(title .. t), w)
      else
        eq(child.fn.strdisplaywidth(t), w)
      end
    end
    eq(rest <= 1, true)
    assert(#g.CalendricPanelBlock >= 2, where)
  end
  check("right")
  eq(S("panel.bottom"), vim.NIL)
  child.o.columns = 70
  child.o.lines = 40
  child.lua("vim.wait(100, function() return false end)")
  eq(S("panel.bottom"), true)
  check("bottom")
  child.stop()
end

-- Screen lines (the month view detail panel is an overlay, so read from the screen rather than the buffer)
local function screen()
  return child.lua_get([[(function()
    vim.cmd("redraw")
    local out = {}
    for r = 1, vim.o.lines - 1 do
      local t = {}
      for c = 1, vim.o.columns do
        t[#t + 1] = vim.fn.screenstring(r, c)
      end
      out[r] = table.concat(t)
    end
    return out
  end)()]])
end

-- Month view detail panel overlay title emphasis: group -> list of titles
local function month_titles()
  return child.lua_get([[(function()
    local out = {}
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, require("calendric.render").ns_header, 0, -1, { details = true })) do
      for _, ch in ipairs(m[4].virt_text or {}) do
        local g = ch[2]
        if g == "CalendricPanelTitle" or g == "CalendricPanelTitleCursor" then
          out[g] = out[g] or {}
          table.insert(out[g], ch[1])
        end
      end
    end
    return out
  end)()]])
end

T["detail panel: off by default; zp turns it on with cursor-date details in month/week/day views, kept across view switches"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", OVERLAP)
  child.o.columns = 120
  child.o.lines = 30
  child.o.mouse = "a"
  child.lua("vim.wait(100, function() return false end)")
  local function text()
    return table.concat(screen(), "\n")
  end
  -- Month view: no panel by default
  eq(S("view"), "month")
  assert(not text():find("상세", 1, true))
  local pad = child.lua_get([[require("calendric").session.pad]]) -- the first week's top border, below the blank padding
  eq(child.fn.strdisplaywidth(child.api.nvim_buf_get_lines(0, pad, pad + 1, false)[1]), 120)
  child.type_keys("zp")
  local sc = screen()
  assert(sc[2]:find("│ 상세", 1, true)) -- panel column title on the weekday header line
  assert(text():find("│첫째 줄", 1, true) and text():find("│10:30 미팅", 1, true))
  for i = 1, #sc - 1 do
    eq(child.fn.strdisplaywidth(sc[i]), 120)
    assert(vim.endswith(sc[i], "│") or vim.endswith(sc[i], "┐") or vim.endswith(sc[i], "┤") or vim.endswith(sc[i], "┘"), sc[i])
  end
  -- The grid narrows by the panel width
  assert(child.fn.strdisplaywidth(child.api.nvim_buf_get_lines(0, 0, 1, false)[1]) < 100)
  -- No emphasis without a picked event; picking with Tab emphasizes only that one
  eq(month_titles(), { CalendricPanelTitle = { "종일1", "10:00 회의", "10:30 미팅" } })
  child.type_keys("<Tab>")
  local first = child.lua_get("require('calendric').session.model:events_on(require('calendric.cursor').jdn(require('calendric').session.cursor))[1].title")
  local t = month_titles()
  eq(#t.CalendricPanelTitleCursor, 1)
  assert(t.CalendricPanelTitleCursor[1]:find(first, 1, true))
  eq(#t.CalendricPanelTitle, 2)
  -- Cursor movement: the next day (no event with desc) has an empty panel
  child.type_keys("l")
  assert(not text():find("회의 상세", 1, true))
  child.type_keys("h")
  assert(text():find("회의 상세", 1, true))
  -- Clicking on the panel does not move the cursor
  local row = 0
  for i, l in ipairs(screen()) do
    if l:find("회의 상세", 1, true) then
      row = i - 1
    end
  end
  child.api.nvim_input_mouse("left", "press", "", 0, row, 110)
  child.api.nvim_input_mouse("left", "release", "", 0, row, 110)
  child.lua("vim.wait(50)")
  eq(S("cursor.date"), "2026-11-24")
  -- Week view: stays on, cursor-date details. Updates when the date moves
  child.type_keys("gw")
  local buf = function()
    return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  end
  assert(buf():find("회의 상세", 1, true))
  assert(child.wo.winbar:find("상세", 1, true))
  child.type_keys("l")
  eq(S("cursor.date"), "2026-11-25")
  assert(not buf():find("회의 상세", 1, true))
  child.type_keys("h")
  assert(buf():find("회의 상세", 1, true))
  -- Day view: stays on
  child.type_keys("gd")
  assert(buf():find("회의 상세", 1, true))
  -- Turning it off turns it off in other views too
  child.type_keys("zp")
  assert(not buf():find("회의 상세", 1, true))
  child.type_keys("gm")
  assert(not text():find("상세", 1, true))
  child.stop()
end

T["detail panel: month view wheel scrolls the panel when over it, toggle key changeable via keymaps"] = function()
  local desc = {}
  for i = 1, 60 do
    desc[i] = "줄" .. i
  end
  local evs = vim.deepcopy(OVERLAP)
  evs[1].desc = table.concat(desc, "\n")
  start("{ keymaps = { toggle_panel = 'gp' } }", evs)
  child.o.columns = 120
  child.o.lines = 30
  child.o.mouse = "a"
  child.lua("vim.wait(100, function() return false end)")
  eq(child.fn.maparg("zp", "n"), "") -- the default key was changed, so no mapping
  eq(S("panel_on"), vim.NIL)
  child.type_keys("gp")
  eq(S("panel_on"), true)
  eq(S("panel.top"), 0)
  child.api.nvim_input_mouse("wheel", "down", "", 0, 10, 110)
  child.lua("vim.wait(50)")
  eq(S("panel.top"), 3)
  assert(table.concat(screen(), "\n"):find("│줄3 ", 1, true))
  eq(S("cursor.date"), "2026-11-24")
  -- The key (<C-e>) scrolls the calendar
  child.type_keys("<C-e>")
  eq(S("panel.top"), 3)
  child.stop()
end

T["detail panel: shown at the bottom in a narrow window, the cursor is never hidden by the panel, the wheel scrolls the panel"] = function()
  local desc = {}
  for i = 1, 30 do
    desc[i] = "줄" .. i
  end
  local evs = vim.deepcopy(OVERLAP)
  evs[1].desc = table.concat(desc, "\n")
  start("{ day_start = 8, slot_minutes = 30 }", evs)
  child.o.columns = 70
  child.o.lines = 40
  child.o.mouse = "a"
  child.lua("vim.wait(100, function() return false end)")
  child.type_keys("zp")
  -- Screen row of the panel's first line (top border)
  local function head()
    for i, l in ipairs(screen()) do
      if l:find("─ 상세 ", 1, true) then
        return i
      end
    end
  end
  local function check(view)
    local sc, h = screen(), head()
    assert(h and h > 10, view)
    eq(S("panel.bottom"), true)
    eq(S("panel.rows"), S("panel_h") - 2)
    if S("cursor.date") == "2026-11-24" then
      assert(sc[h + 1]:find("│종일1", 1, true), view)
    end
    assert(sc[h + S("panel.rows") + 1]:find("^└"), view)
    for i = h, h + S("panel.rows") + 1 do
      eq(child.fn.strdisplaywidth(sc[i]), 70)
    end
    -- The cursor cell is above the panel
    local crow = child.lua_get("vim.api.nvim_buf_get_extmarks(0, require('calendric.render').ns_cursor, 0, -1, {})[1][2]")
    assert(crow < S("panel.row0"), view)
  end
  eq(S("view"), "month")
  check("month")
  -- Moving down further never hides the cursor behind the panel
  child.type_keys("j", "j", "j", "j")
  check("month j")
  child.type_keys("4k", "gw")
  check("week")
  child.type_keys("G")
  check("week G")
  child.type_keys("gd", "G")
  check("day G")
  eq(S("cursor.date"), "2026-11-24")
  -- The wheel over the panel scrolls the panel; clicks don't move the cursor
  local date0, slot0 = S("cursor.date"), S("cursor.slot")
  local h = head()
  child.api.nvim_input_mouse("wheel", "down", "", 0, h + 1, 10)
  child.lua("vim.wait(50)")
  eq(S("panel.top"), 3)
  assert(screen()[h + 1]:find("│줄3", 1, true))
  child.api.nvim_input_mouse("left", "press", "", 0, h + 2, 10)
  child.api.nvim_input_mouse("left", "release", "", 0, h + 2, 10)
  child.lua("vim.wait(50)")
  eq({ S("cursor.date"), S("cursor.slot") }, { date0, slot0 })
  -- Day view key scrolling also targets the panel
  child.type_keys("<C-y>")
  eq(S("panel.top"), 2)
  -- Widening moves it to the right panel
  child.o.columns = 140
  child.lua("vim.wait(100, function() return false end)")
  eq(S("panel.bottom"), vim.NIL)
  assert(S("panel.col") > 0)
  child.stop()
end

T["weekend colors: Sat blue / Sun red in the week/day view headers"] = function()
  for _, ws in ipairs({ 0, 1 }) do
    local r = build(week, { week_start = ws })
    local h = r.header
    local sat, sun = h:find("%#CalendricSaturday# Sat", 1, true), h:find("%#CalendricSunday# Sun", 1, true)
    assert(sat and sun)
    eq(ws == 1 and sat < sun or sun < sat, true) -- Monday start: Sun after Sat; Sunday start: Sun first, Sat last
    assert(not h:find("CalendricSaturday# Mon", 1, true))
  end
  local function day_header(d)
    local r, o = build(day)
    o.cursor = cursor.new(d)
    return day.build(o).header
  end
  assert(day_header("2026-11-07"):find("%#CalendricSaturday#Sat", 1, true))
  assert(day_header("2026-11-08"):find("%#CalendricSunday#Sun", 1, true))
end

T["week view: with weekends hidden, the Friday title counts the weekend-only events like the month view"] = function()
  local events = {
    ev("1", "sat", "2026-11-07"),
    ev("2", "timed", "2026-11-08T10:00", "2026-11-08T11:00"),
    ev("3", "both days", "2026-11-07", "2026-11-08"),
    ev("4", "from friday", "2026-11-06", "2026-11-07"), -- shown on Friday
    ev("5", "to monday", "2026-11-08", "2026-11-09"), -- shown on Monday
  }
  for _, ws in ipairs({ 0, 1 }) do
    local function header(over, list)
      local r, o = build(week, vim.tbl_extend("force", { hide_weekend = true, week_start = ws }, over or {}), list or events)
      return r.header, o
    end
    local h, o = header()
    assert(h:find(" Fri 6%#CalendricWeekend# +주말3 ", 1, true))
    eq(vim.tbl_count(o.model:week(date.week_start(date.ymd(2026, 11, 4), ws), true).weekend), 1)
    eq(select(2, h:gsub("CalendricWeekend", "")), 1)
    h = header({ today = date.ymd(2026, 11, 6) })
    assert(h:find(" %#CalendricToday#Fri 6%#CalendricHeader#%#CalendricWeekend# +주말3 ", 1, true))
    eq(header({ hide_weekend = false }):find("+주말", 1, true), nil)
    eq(header(nil, {}):find("+주말", 1, true), nil)
    -- The column title stays as wide as without the count; the date is never cut for it
    local function width(x)
      return vim.api.nvim_strwidth((x:gsub("%%#%w+#", "")))
    end
    for w = 40, 100 do
      local opts = { width = w, panel_width = 10 } -- the panel title follows the Friday column
      local a, b = header(opts), header(opts, {})
      eq(width(a), width(b))
      eq(a:find("Fri 6", 1, true) ~= nil, b:find("Fri 6", 1, true) ~= nil)
    end
    -- 2 time zone columns + 5 columns of 9, 7 and 6 cells
    assert(header({ width = 63 }):find("Fri 6%#CalendricWeekend# +3 ", 1, true))
    assert(header({ width = 53 }):find("Fri 6%#CalendricWeekend#+3%#", 1, true))
    assert(header({ width = 48 }):find("Fri 6%#CalendricWeekend#+%#", 1, true))
  end
end

T["week view: the weekend count includes a Sunday of the next year when weeks start on Sunday"] = function()
  local dir = start("{ hide_weekend = true, week_start = 0, default_view = 'week' }")
  H.write(dir .. "/default/2023.json", vim.json.encode({ version = 1, year = 2023, events = { ev("n", "new year", "2023-01-01") } }))
  child.cmd("Calendric goto 2022-12-28")
  assert(child.lua_get("vim.wo[require('calendric').session.win].winbar"):find("Fri 30%#CalendricWeekend# +주말1", 1, true))
  child.stop()
end

T["today highlight: shown in the week/day view headers regardless of the cursor"] = function()
  -- Today is a different day (11/6) than the cursor (11/4): only today's column in the week view header gets CalendricToday (excluding padding)
  local r = build(week, { today = date.ymd(2026, 11, 6) })
  assert(r.header:find("%#CalendricToday#Fri 6%#CalendricHeader#", 1, true))
  eq(select(2, r.header:gsub("CalendricToday", "")), 1)
  -- A today on a weekend gets the today highlight instead of the weekend color
  r = build(week, { today = date.ymd(2026, 11, 7) })
  assert(r.header:find("%#CalendricToday#Sat 7%#CalendricHeader#", 1, true))
  -- Day view: date highlighted if today, otherwise none
  r = build(day)
  assert(r.header:find("%#CalendricToday#2026-11-04%#CalendricHeader#", 1, true))
  r = build(day, { today = date.ymd(2026, 11, 5) })
  eq(r.header:find("CalendricToday", 1, true), nil)
  -- No highlight if today is not in the week view
  r = build(week, { today = date.ymd(2026, 11, 20) })
  eq(r.header:find("CalendricToday", 1, true), nil)
end

T["week view: slot_minutes=auto picks the step and range that fill the window height"] = function()
  local base = #build(week, { slot_minutes = 60 }, {}).lines - 12 -- line count excluding the slot rows (12)
  local seen = {}
  for _, h in ipairs({ 20, 30, 40, 60 }) do
    local r = build(week, { slot_minutes = "auto", height = h }, {})
    local n = (r.range.last - r.range.first) / r.slot_minutes + 1
    eq(#r.lines, math.min(h, base + 24 * 60 / r.slot_minutes))
    eq(n, #r.lines - base)
    seen[r.slot_minutes] = true
  end
  eq(build(week, { slot_minutes = "auto", height = 20 }, {}).slot_minutes > build(week, { slot_minutes = "auto", height = 60 }, {}).slot_minutes, true)
end

T["day view: detail panel scrolling (<C-e>/<C-y>/<C-f>/<C-b>, wheel), back to the top on date change"] = function()
  local desc = {}
  for i = 1, 40 do
    desc[i] = "줄" .. i
  end
  local evs = vim.deepcopy(OVERLAP)
  evs[1].desc = table.concat(desc, "\n") .. "\n" .. string.rep("가", 30)
  start("{ day_start = 8, slot_minutes = 60 }", evs)
  child.o.columns = 120
  child.o.lines = 24
  child.o.mouse = "a"
  child.type_keys("gd", "zp", "j", "j")
  local function panel()
    local out = {}
    for _, l in ipairs(child.api.nvim_buf_get_lines(0, 3, -2, false)) do
      local body = l:sub(1, -#"│" - 1)
      local cut = math.max(select(2, body:find(".*│")) or 0, select(2, body:find(".*┤")) or 0)
      out[#out + 1] = (body:sub(cut + 1):gsub("%s+$", ""))
    end
    return out
  end
  local function first()
    return panel()[1]
  end
  local slot, lines0 = S("cursor.slot"), child.api.nvim_buf_get_lines(0, 0, -1, false)
  local function timeline_same()
    -- The timeline (the part before the panel column) and cursor stay put
    local now = child.api.nvim_buf_get_lines(0, 0, -1, false)
    for i = 4, #now - 1 do
      eq(vim.fn.strcharpart(now[i], 0, 40), vim.fn.strcharpart(lines0[i], 0, 40))
    end
    eq(S("cursor.slot"), slot)
  end
  eq(first(), "종일1")
  child.type_keys("<C-e>")
  eq(first(), "줄1")
  child.type_keys("<C-e>", "<C-e>")
  eq(first(), "줄3")
  child.type_keys("<C-y>")
  eq(first(), "줄2")
  timeline_same()
  -- To the end: the last line is visible and it goes no further
  child.type_keys("<C-f>", "<C-f>", "<C-f>", "<C-f>", "<C-f>")
  local p = panel()
  local last = p[#p]
  local top = first()
  child.type_keys("<C-e>")
  eq(first(), top)
  eq(last, "미팅 상세")
  local wrapped = vim.tbl_filter(function(l)
    return l ~= "" and l:gsub("가", "") == ""
  end, p)
  eq(#wrapped, 2) -- a 60-cell Hangul line wraps into two lines at the panel width
  for _, l in ipairs(child.api.nvim_buf_get_lines(0, 0, -1, false)) do
    eq(child.fn.strdisplaywidth(l), 120) -- vertical line position kept
  end
  child.type_keys("<C-b>", "<C-b>", "<C-b>", "<C-b>", "<C-b>")
  eq(first(), "종일1")
  -- Mouse wheel: over the panel scrolls the panel, over the timeline leaves the panel as is
  local pcol = S("panel.col")
  child.api.nvim_input_mouse("wheel", "down", "", 0, 8, pcol + 2)
  child.lua("vim.wait(50)")
  eq(S("panel.top"), 3)
  child.api.nvim_input_mouse("wheel", "down", "", 0, 8, 10)
  child.lua("vim.wait(50)")
  eq(S("panel.top"), 3)
  -- Moving the date returns to the top
  child.type_keys("<C-e>", "l", "h")
  eq(first(), "종일1")
  -- Week view: keys do the usual virtual scrolling (the panel stays)
  child.type_keys("gw")
  eq(S("panel.top"), 0)
  child.type_keys("<C-e>")
  eq(S("panel.top"), 0)
  child.stop()
end

-- For the ]e / [e tests: OVERLAP + a multi-day all-day event (26th-27th) + an event next week
local CYCLE = vim.list_extend(vim.deepcopy(OVERLAP), {
  { id = "F", title = "출장", start = "2026-11-26", ["end"] = "2026-11-27" },
  { id = "G", title = "다음주", start = "2026-12-01T09:00", ["end"] = "2026-12-01T09:30", tz = "Asia/Seoul" },
})

local function at()
  return { S("cursor.date"), S("cursor.slot"), S("cursor.lane"), S("cursor.event_idx") }
end

T["week view: ]e/[e traverse events (per all-day row, by time, across date/week boundaries, multi-day events only on the start day, stops at the end)"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", CYCLE)
  child.type_keys("gw", "h") -- 11-23 (no events) all-day area
  local N = vim.NIL
  local want = {
    { "2026-11-24", N, N, 1 }, -- all-day row 1 A
    { "2026-11-24", N, 2, 1 }, -- all-day row 2 B
    { "2026-11-24", 600, N, 1 }, -- 10 o'clock slot C/D
    { "2026-11-24", 600, N, 2 },
    { "2026-11-25", 600, N, 1 }, -- E
    { "2026-11-26", N, N, 1 }, -- F (does not stop on the 27th)
    { "2026-12-01", 540, N, 1 }, -- next week G
  }
  for _, w in ipairs(want) do
    child.type_keys("]e")
    eq(at(), w)
  end
  child.type_keys("]e") -- stays if there are no more
  eq(at(), want[#want])
  for i = #want - 1, 1, -1 do
    child.type_keys("[e")
    eq(at(), want[i])
  end
  child.type_keys("[e") -- stays if there is nothing before
  eq(at(), want[1])
  child.type_keys("]e")
  assert(cursor_text():find("종일2", 1, true)) -- the cursor mark is on the 2nd all-day event
  child.stop()
end

T["day view: ]e/[e step through all-day rows and overlap lane events one at a time, across dates (including continuing multi-day events)"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", CYCLE)
  child.o.columns = 120
  child.type_keys("gd", "h") -- 11-23 day view
  local N = vim.NIL
  local want = {
    { "2026-11-24", N, N, 1 }, -- all-day row 1
    { "2026-11-24", N, 2, 1 }, -- all-day row 2
    { "2026-11-24", 600, N, 1 }, -- "회의" (lane 1)
    { "2026-11-24", 600, 2, 1 }, -- "미팅" (lane 2)
    { "2026-11-25", 600, N, 1 },
    { "2026-11-26", N, N, 1 },
    { "2026-11-27", N, N, 1 }, -- the business trip continuing from the 26th is also an event on that day's screen
    { "2026-12-01", 540, N, 1 },
  }
  for _, w in ipairs(want) do
    child.type_keys("]e")
    eq(at(), w)
  end
  for i = #want - 1, 1, -1 do
    child.type_keys("[e")
    eq(at(), want[i])
  end
  child.type_keys("]e", "]e", "]e")
  assert(cursor_text():find("미팅", 1, true))
  child.stop()
end

T["week view: j/k step through all-day event rows one at a time before the slots, the cursor mark is on that event"] = function()
  start("{ day_start = 8, slot_minutes = 60 }", {
    { id = "L", title = "긴일정", start = "2026-11-23", ["end"] = "2026-11-25" },
    { id = "A", title = "종일1", start = "2026-11-24" },
    { id = "B", title = "종일2", start = "2026-11-24" },
  })
  child.type_keys("gw")
  eq({ S("cursor.date"), S("cursor.slot"), S("cursor.lane") }, { "2026-11-24", vim.NIL, vim.NIL })
  assert(cursor_text():find("긴일정", 1, true))
  for _, w in ipairs({ { 2, "종일1" }, { 3, "종일2" } }) do
    child.type_keys("j")
    eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, w[1] })
    assert(cursor_text():find(w[2], 1, true))
  end
  child.type_keys("l") -- moving the date keeps the row (empty cell)
  eq({ S("cursor.date"), S("cursor.lane") }, { "2026-11-25", 3 })
  child.type_keys("h", "j") -- last all-day row → first slot
  eq({ S("cursor.slot"), S("cursor.lane") }, { S("range.first"), vim.NIL })
  child.type_keys("k") -- going up from a slot goes to the last all-day row
  eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, 3 })
  child.type_keys("k", "k", "k") -- stops at the top
  eq({ S("cursor.slot"), S("cursor.lane") }, { vim.NIL, vim.NIL })
  child.stop()
end

T["week view ]e: with weekends hidden, weekend events are skipped and events starting on a weekend and continuing stop on Monday"] = function()
  start("{ hide_weekend = true }", {
    { id = "S1", title = "토요일", start = "2026-11-28" },
    { id = "S2", title = "주말부터", start = "2026-11-28", ["end"] = "2026-11-30" },
  })
  child.type_keys("gw", "]e")
  eq(at(), { "2026-11-30", vim.NIL, vim.NIL, 1 })
  child.type_keys("]e")
  eq(at(), { "2026-11-30", vim.NIL, vim.NIL, 1 })
  child.stop()
end

T["week view ]e: a multi-day all-day event whose start date is an exception date stops on the first shown day"] = function()
  start("{}", { { id = "X", title = "SpanProbe", start = "2026-11-24", ["end"] = "2026-11-26", exdate = { "2026-11-24" } } })
  child.cmd("Calendric goto 2026-11-23")
  child.type_keys("gw", "]e")
  eq(at(), { "2026-11-25", vim.NIL, vim.NIL, 1 })
  child.stop()
  start("{}", { { id = "X", title = "SpanProbe", start = "2026-11-24", ["end"] = "2026-11-26" } })
  child.cmd("Calendric goto 2026-11-23")
  child.type_keys("gw", "]e")
  eq(at(), { "2026-11-24", vim.NIL, vim.NIL, 1 })
  child.stop()
end

T["week view ]e: with weekends hidden, an event starting on a weekend whose Monday is an exception date stops on Tuesday"] = function()
  local X = { id = "X", title = "SpanProbe", start = "2026-11-28", ["end"] = "2026-12-02", exdate = { "2026-11-30" } }
  start("{ hide_weekend = true }", { X })
  child.cmd("Calendric goto 2026-11-27")
  child.type_keys("gw", "]e")
  eq(at(), { "2026-12-01", vim.NIL, vim.NIL, 1 })
  child.stop()
  start("{}", { X }) -- weekends shown: the start date
  child.cmd("Calendric goto 2026-11-27")
  child.type_keys("gw", "]e")
  eq(at(), { "2026-11-28", vim.NIL, vim.NIL, 1 })
  child.stop()
  X.exdate = nil -- weekends hidden, no exception: Monday
  start("{ hide_weekend = true }", { X })
  child.cmd("Calendric goto 2026-11-27")
  child.type_keys("gw", "]e")
  eq(at(), { "2026-11-30", vim.NIL, vim.NIL, 1 })
  child.stop()
end

T["]e/[e: no-op without events, no-op in the month view, redefinable/disableable via keymaps"] = function()
  start("{}")
  child.type_keys("gw")
  local before = at()
  child.type_keys("]e", "[e")
  eq(at(), before)
  child.stop()

  start("{ keymaps = { goto_next_event = '<C-n>', goto_prev_event = false } }", CYCLE)
  child.type_keys("]e") -- month view: ]e is not mapped
  eq(S("cursor.date"), "2026-11-24")
  child.type_keys("<C-n>") -- does nothing in the month view
  eq({ S("view"), S("cursor.date"), S("cursor.event_idx") }, { "month", "2026-11-24", vim.NIL })
  child.type_keys("gw", "<C-n>", "<C-n>") -- all-day cell (no selection = 1st) → 2nd → 10 o'clock slot
  eq(at(), { "2026-11-24", 600, vim.NIL, 1 })
  child.type_keys("[e")
  eq(at(), { "2026-11-24", 600, vim.NIL, 1 })
  child.stop()
end

return T
