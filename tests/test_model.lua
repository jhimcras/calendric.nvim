local eq = MiniTest.expect.equality
local date = require("calendric.date")
local model = require("calendric.model")
local H = require("helpers")

local T = MiniTest.new_set()

local function J(s)
  return date.parse_iso(s)
end

T["by_day index: single/span registration"] = function()
  local m = model.new()
  local single = H.event({ start = "2026-11-06" })
  local span = H.event({ start = "2026-11-02", ["end"] = "2026-11-05" })
  m:add(single)
  m:add(span)
  eq(m:events_on(J("2026-11-06")), { single })
  for d = J("2026-11-02"), J("2026-11-05") do
    eq(m:events_on(d), { span })
  end
  eq(m:events_on(J("2026-11-01")), {})
  eq(m:events_on(J("2026-11-07")), {})
end

T["timed events come before all-day ones, sorted by time"] = function()
  local m = model.new()
  local allday = H.event({ start = "2026-11-06", title = "A" })
  local late = H.event({ start = "2026-11-06T15:00", title = "late" })
  local early = H.event({ start = "2026-11-06T09:00", title = "early" })
  m:add(allday)
  m:add(late)
  m:add(early)
  eq(m:events_on(J("2026-11-06")), { early, late, allday })
end

T["add/remove updates only the affected range"] = function()
  local m = model.new()
  local other = H.event({ start = "2026-11-10" })
  m:add(other)
  local list_before = m.by_day[J("2026-11-10")]
  local span = H.event({ start = "2026-11-02", ["end"] = "2026-11-04" })
  local s, e = m:add(span)
  eq({ s, e }, { J("2026-11-02"), J("2026-11-04") })
  eq(m.by_day[J("2026-11-10")], list_before) -- same table, unaffected
  eq(m:events_on(J("2026-11-10")), { other })
  s, e = m:remove(span.id)
  eq({ s, e }, { J("2026-11-02"), J("2026-11-04") })
  eq(m:events_on(J("2026-11-03")), {})
  eq(m.by_day[J("2026-11-03")], nil)
  eq(m:events_on(J("2026-11-10")), { other })
  eq(m:remove("nope"), nil)
end

T["re-adding the same id replaces it"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-02", ["end"] = "2026-11-04" })
  m:add(ev)
  local moved = vim.tbl_extend("force", ev, { start = "2026-11-10", ["end"] = "2026-11-10" })
  m:add(moved)
  eq(m:events_on(J("2026-11-03")), {})
  eq(m:events_on(J("2026-11-10")), { moved })
end

T["a timed event ending at 00:00 the next day is single-day (end exclusive)"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-12-12T22:00", ["end"] = "2026-12-13T00:00" })
  eq({ m:add(ev) }, { J("2026-12-12"), J("2026-12-12") })
  eq(m.info[ev.id].time2, "24:00")
  eq(m:events_on(J("2026-12-13")), {})
  -- Timed slot item, not a span; excluded from the all-day area
  local wk = J("2026-12-06")
  eq(#m:week(wk, false, true).items, 0)
  local it = m:week(wk).items[1]
  eq({ it.c1, it.c2, it.span }, { 7, 7, nil })
  -- Still a span when it ends after 00:00 the next day
  local over = H.event({ start = "2026-12-12T22:00", ["end"] = "2026-12-13T00:30" })
  eq({ m:add(over) }, { J("2026-12-12"), J("2026-12-13") })
end

T["an invalid date returns an error"] = function()
  local m = model.new()
  local s, err = m:add(H.event({ start = "2026-13-01" }))
  eq(s, nil)
  eq(type(err), "string")
end

T["placed in the cell whose date changed via display_tz conversion"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  local ev = H.event({ start = "2026-11-02T20:00", tz = "UTC", all_day = false }) -- KST 11-03 05:00
  m:add(ev)
  eq(m:events_on(J("2026-11-02")), {})
  eq(m:events_on(J("2026-11-03")), { ev })
  eq(m.info[ev.id].time, "05:00")
end

T["unresolvable event time zone: placed at the original time without error and notified once"] = function()
  local m = model.new({ display_tz = "Asia/Seoul" })
  local ev = H.event({ id = "kiri", title = "YearZoneProbe", start = "2027-01-01T00:00", ["end"] = "2027-01-01T00:30", tz = "Pacific/Kiritimati", all_day = false })
  local notified = {}
  local orig = vim.notify
  vim.notify = function(msg, level)
    notified[#notified + 1] = { msg, level }
  end
  local ok, err = pcall(function()
    m:add(ev)
    m:add(ev)
  end)
  vim.notify = orig
  eq({ ok, err }, { true, nil })
  eq(m:events_on(J("2027-01-01")), { ev })
  eq(m.info.kiri.time, "00:00")
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  for _, part in ipairs({ "Pacific/Kiritimati", "YearZoneProbe", "kiri" }) do
    assert(notified[1][1]:find(part, 1, true), notified[1][1])
  end
end

T["visible filter"] = function()
  local hidden = H.event({ start = "2026-11-02", calendar = "x" })
  local shown = H.event({ start = "2026-11-02", calendar = "y" })
  local m = model.new({
    visible = function(ev)
      return ev.calendar ~= "x"
    end,
  })
  m:add(hidden)
  m:add(shown)
  eq(m:events_on(J("2026-11-02")), { shown })
end

-- Lanes / weekend hiding (M2). 2026-11-02 is a Monday.
local function week(m, wk, hide)
  return m:week(J(wk), hide)
end

local function lane_of(w, ev)
  for _, it in ipairs(w.items) do
    if it.ev == ev then
      return it
    end
  end
end

T["lanes: overlapping spans get separate lanes, non-overlapping ones share"] = function()
  local m = model.new()
  local a = H.event({ start = "2026-11-02", ["end"] = "2026-11-04" })
  local b = H.event({ start = "2026-11-03", ["end"] = "2026-11-05" })
  local c = H.event({ start = "2026-11-06", ["end"] = "2026-11-07" })
  for _, e in ipairs({ a, b, c }) do
    m:add(e)
  end
  local w = week(m, "2026-11-02")
  eq(lane_of(w, a).lane, 1)
  eq(lane_of(w, b).lane, 2)
  eq(lane_of(w, c).lane, 1) -- does not overlap a, so lane 1 is reused
  eq({ lane_of(w, a).c1, lane_of(w, a).c2 }, { 1, 3 })
end

T["lanes: assigned ascending by start date, descending by length"] = function()
  local m = model.new()
  local short = H.event({ start = "2026-11-02", ["end"] = "2026-11-03" })
  local long = H.event({ start = "2026-11-02", ["end"] = "2026-11-06" })
  m:add(short)
  m:add(long)
  local w = week(m, "2026-11-02")
  eq(lane_of(w, long).lane, 1)
  eq(lane_of(w, short).lane, 2)
end

T["lanes: spans go in lanes above single events"] = function()
  local m = model.new()
  local single = H.event({ start = "2026-11-03", title = "a" })
  local span = H.event({ start = "2026-11-02", ["end"] = "2026-11-04", title = "z" })
  m:add(single)
  m:add(span)
  local w = week(m, "2026-11-02")
  eq(lane_of(w, span).lane, 1)
  eq(lane_of(w, single).lane, 2)
end

T["lanes: split at week boundaries (◂ / ▸)"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-08", ["end"] = "2026-11-10" }) -- Sun-Tue
  m:add(ev)
  local w1 = lane_of(week(m, "2026-11-02"), ev)
  eq({ w1.c1, w1.c2, w1.left, w1.right }, { 7, 7, false, true })
  local w2 = lane_of(week(m, "2026-11-09"), ev)
  eq({ w2.c1, w2.c2, w2.left, w2.right }, { 1, 2, true, false })
end

T["lanes: +N on overflow"] = function()
  local m = model.new()
  local evs = {}
  for i = 1, 4 do
    evs[i] = H.event({ start = "2026-11-06", title = "e" .. i })
    m:add(evs[i])
  end
  local shown, more = model.clip(week(m, "2026-11-02"), 3) -- 3 lanes: 2 + "+2"
  eq(#shown, 2)
  eq(more, { [5] = 2 })
  shown, more = model.clip(week(m, "2026-11-02"), 4)
  eq(#shown, 4)
  eq(more, {})
end

T["lanes: a span in the last lane passing an overflowing column is hidden and counted in +N"] = function()
  local m = model.new()
  m:add(H.event({ start = "2026-11-03", title = "a" })) -- Tue: lane 1
  m:add(H.event({ start = "2026-11-03", title = "b" })) -- Tue: lane 2
  m:add(H.event({ start = "2026-11-03", title = "c" })) -- Tue: lane 3 (overflow)
  local span = H.event({ start = "2026-11-03", ["end"] = "2026-11-04", title = "s" })
  m:add(span) -- the span takes lane 1, the remaining single events 2,3,4
  local shown, more = model.clip(week(m, "2026-11-02"), 2)
  eq(#shown, 1)
  eq(shown[1].ev, span)
  eq(more, { [2] = 3 })
end

T["weekend hiding: a Fri-Mon span is split with ▸ / ◂"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-06", ["end"] = "2026-11-09" })
  m:add(ev)
  local w1 = lane_of(week(m, "2026-11-02", true), ev)
  eq({ w1.c1, w1.c2, w1.left, w1.right }, { 5, 5, false, true })
  local w2 = lane_of(week(m, "2026-11-09", true), ev)
  eq({ w2.c1, w2.c2, w2.left, w2.right }, { 1, 1, true, false })
  -- With weekends shown, one bar through Sat/Sun
  local full = lane_of(week(m, "2026-11-02", false), ev)
  eq({ full.c1, full.c2, full.right }, { 5, 7, true })
end

T["weekend hiding: weekend-only events are dropped and tallied as +weekendN on Friday"] = function()
  local m = model.new()
  local sat = H.event({ start = "2026-11-07" })
  local weekend = H.event({ start = "2026-11-07", ["end"] = "2026-11-08" })
  local sun = H.event({ start = "2026-11-08" })
  local fri_sun = H.event({ start = "2026-11-06", ["end"] = "2026-11-08" }) -- visible on Friday, so not tallied
  for _, e in ipairs({ sat, weekend, sun, fri_sun }) do
    m:add(e)
  end
  local w = week(m, "2026-11-02", true)
  eq(w.weekend, { [5] = 3 })
  eq(#w.cols, 5)
  eq(#w.items, 1)
  eq(w.items[1].ev, fri_sun)
  eq(week(m, "2026-11-02", false).weekend, {})
end

T["week layout cache: only affected weeks are invalidated"] = function()
  local m = model.new()
  local a = H.event({ start = "2026-11-03" })
  m:add(a)
  local w1, w3 = week(m, "2026-11-02"), week(m, "2026-11-16")
  eq(week(m, "2026-11-02"), w1) -- same table (cached)
  m:add(H.event({ start = "2026-11-17" }))
  eq(week(m, "2026-11-02"), w1)
  eq(week(m, "2026-11-16") ~= w3, true)
  eq(#week(m, "2026-11-16").items, 1)
  m:remove(a.id)
  eq(#week(m, "2026-11-02").items, 0)
end

T["skip_weekend events do not appear in Sat/Sun cells and are split into pieces"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-06", ["end"] = "2026-11-09", skip_weekend = true })
  m:add(ev)
  eq(m:events_on(J("2026-11-06")), { ev })
  eq(m:events_on(J("2026-11-07")), {})
  eq(m:events_on(J("2026-11-08")), {})
  eq(m:events_on(J("2026-11-09")), { ev })
  local w = m:week(J("2026-11-02"), false)
  eq(#w.items, 1)
  eq(w.items[1].c1, 5)
  eq(#m:week(J("2026-11-09"), false).items, 1)
  m:remove(ev.id)
  eq(m:events_on(J("2026-11-06")), {})
end

T["week layout: in the same cell, events without a time take lanes above timed events"] = function()
  local m = model.new()
  local timed = H.event({ start = "2026-11-03T09:00", title = "A" })
  local plain = H.event({ start = "2026-11-03", title = "Z" })
  m:add(timed)
  m:add(plain)
  local lane = {}
  for _, it in ipairs(m:week(J("2026-11-02"), false).items) do
    lane[it.ev.id] = it.lane
  end
  eq({ lane[plain.id], lane[timed.id] }, { 1, 2 })
end

T["skip_weekend recurring events: Sat/Sun occurrences are not shown"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-06", rrule = "FREQ=DAILY;COUNT=4", skip_weekend = true })
  m:add(ev)
  m:expand(2026)
  eq(#m:events_on(J("2026-11-06")), 1)
  eq(#m:events_on(J("2026-11-07")), 0)
  eq(#m:events_on(J("2026-11-08")), 0)
  eq(#m:events_on(J("2026-11-09")), 1)
  m:remove(ev.id)
  eq(#m:events_on(J("2026-11-09")), 0)
end

T["skip_weekend = weekend+holiday: also skips holidays of the given calendars (reflects holidays added/removed later)"] = function()
  local m = model.new({ holiday_calendars = { "holidays" } })
  local ev = H.event({ start = "2026-11-02", ["end"] = "2026-11-06", skip_weekend = "weekend+holiday" })
  local weekend_only = H.event({ start = "2026-11-02", ["end"] = "2026-11-06", skip_weekend = true, title = "w" })
  m:add(ev)
  m:add(weekend_only)
  eq(#m:events_on(J("2026-11-04")), 2)
  local h = H.event({ start = "2026-11-04", ["end"] = "2026-11-05", calendar = "holidays", title = "휴일" })
  m:add(h) -- the event exists first and the holiday is loaded later
  eq(m:events_on(J("2026-11-03")), { ev, weekend_only })
  eq(#m:events_on(J("2026-11-04")), 2) -- weekend_only + the holiday itself
  eq(m:events_on(J("2026-11-04"))[1] ~= ev and m:events_on(J("2026-11-04"))[2] ~= ev, true)
  eq(m:events_on(J("2026-11-05"))[1] ~= ev and m:events_on(J("2026-11-05"))[2] ~= ev, true)
  eq(m:events_on(J("2026-11-06")), { ev, weekend_only })
  eq(m:first_day(ev), J("2026-11-02"))
  m:remove(h.id)
  eq(#m:events_on(J("2026-11-04")), 2)
  -- Events of calendars not designated as holiday calendars are not holidays
  local m2 = model.new({ holiday_calendars = { "holidays" } })
  m2:add(ev)
  m2:add(H.event({ start = "2026-11-04", calendar = "work" }))
  eq(#m2:events_on(J("2026-11-04")), 2)
  -- Recurring event
  local m3 = model.new({ holiday_calendars = { "holidays" } })
  local r = H.event({ start = "2026-11-02", rrule = "FREQ=DAILY;COUNT=4", skip_weekend = "weekend+holiday" })
  m3:add(r)
  m3:add(H.event({ start = "2026-11-03", calendar = "holidays" }))
  m3:expand(2026)
  eq(#m3:events_on(J("2026-11-03")), 1) -- only the holiday itself
  eq(#m3:events_on(J("2026-11-04")), 1)
end

T["exdate: a regular event is hidden only in that date's cell, recurring occurrences unaffected"] = function()
  local m = model.new()
  m:add(H.event({ start = "2026-11-02", ["end"] = "2026-11-04", exdate = { "2026-11-03" } }))
  eq({ #m:events_on(J("2026-11-02")), #m:events_on(J("2026-11-03")), #m:events_on(J("2026-11-04")) }, { 1, 0, 1 })
  local r = model.new()
  r:add(H.event({ start = "2026-11-02", rrule = "FREQ=DAILY;COUNT=4", exdate = { "2026-11-03" } }))
  r:expand(2026)
  eq({ #r:events_on(J("2026-11-02")), #r:events_on(J("2026-11-03")), #r:events_on(J("2026-11-04")) }, { 1, 0, 1 })
end

T["exdate: left/right of the first/last piece are false even if the start/end dates are excluded"] = function()
  local m = model.new()
  local ev = H.event({ start = "2026-11-02", ["end"] = "2026-11-06", exdate = { "2026-11-02", "2026-11-06" } })
  m:add(ev)
  local it = lane_of(week(m, "2026-11-02"), ev)
  eq({ it.left, it.right }, { false, false })
end

T["recurring occurrences are expanded only for visible months (no duplicates at month boundaries, reflects master add/remove)"] = function()
  local m = model.new()
  m:add(H.event({ id = "R", start = "2026-01-05", rrule = "FREQ=DAILY" }))
  m:expand_range(J("2026-11-25"), J("2026-12-05"))
  eq(#m:events_on(J("2026-11-30")), 1)
  eq(#m:events_on(J("2026-12-01")), 1)
  eq(#m:events_on(J("2026-10-10")), 0) -- months outside the range are not expanded yet
  eq(vim.tbl_count(m.events), 63) -- 10/31 (one day of slack before) + 30 in Nov + 31 in Dec + 1/1 (one day of slack after), no duplicates
  m:expand_range(J("2026-10-01"), J("2026-10-31"))
  eq(#m:events_on(J("2026-10-10")), 1)
  m:add(H.event({ id = "N", start = "2026-12-01", rrule = "FREQ=DAILY;COUNT=2" }))
  eq(#m:events_on(J("2026-12-02")), 2)
  m:remove("R")
  eq(#m:events_on(J("2026-12-02")), 1)
end

return T
