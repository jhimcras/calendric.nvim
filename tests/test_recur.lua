local eq = MiniTest.expect.equality
local H = require("helpers")
local date = require("calendric.date")
local recur = require("calendric.recur")
local model = require("calendric.model")

local T = MiniTest.new_set()

-- Start stamps of the rrule expansion
local function starts(ev, from, to, opts)
  local out = {}
  for _, o in ipairs(recur.expand(ev, date.parse_iso(from), date.parse_iso(to), opts)) do
    out[#out + 1] = o.start
  end
  return out
end

local function rec(start, rrule, extra)
  return vim.tbl_extend("force", { id = "R", title = "r", start = start, rrule = rrule }, extra or {})
end

T["FREQ / INTERVAL / COUNT / UNTIL"] = function()
  eq(starts(rec("2026-11-04", "FREQ=DAILY;INTERVAL=2;COUNT=3"), "2026-01-01", "2027-01-01"), { "2026-11-04", "2026-11-06", "2026-11-08" })
  eq(starts(rec("2026-11-04", "FREQ=WEEKLY;COUNT=3"), "2026-01-01", "2027-01-01"), { "2026-11-04", "2026-11-11", "2026-11-18" })
  eq(starts(rec("2026-11-04", "FREQ=MONTHLY;INTERVAL=2;COUNT=3"), "2026-01-01", "2027-12-31"), { "2026-11-04", "2027-01-04", "2027-03-04" })
  eq(starts(rec("2026-11-04", "FREQ=YEARLY;COUNT=2"), "2026-01-01", "2030-12-31"), { "2026-11-04", "2027-11-04" })
  eq(starts(rec("2026-11-04", "FREQ=DAILY;UNTIL=20261106"), "2026-01-01", "2027-01-01"), { "2026-11-04", "2026-11-05", "2026-11-06" })
  eq(starts(rec("2026-11-04", "FREQ=DAILY;UNTIL=20261106T000000Z"), "2026-01-01", "2027-01-01"), { "2026-11-04", "2026-11-05", "2026-11-06" })
end

T["UNTIL (UTC) is compared in UTC"] = function()
  -- Seoul 09:00 = 00:00Z. With UNTIL 2026-11-05T00:00:00Z, the 11/5 occurrence is included
  local ev = rec("2026-11-04T09:00", "FREQ=DAILY;UNTIL=20261105T000000Z", { tz = "Asia/Seoul" })
  eq(starts(ev, "2026-11-01", "2026-11-30"), { "2026-11-04T09:00", "2026-11-05T09:00" })
  -- New York 20:00 = 01:00Z the next day → 11/4 20:00 is 11/5 01:00Z, so excluded
  ev = rec("2026-11-03T20:00", "FREQ=DAILY;UNTIL=20261105T000000Z", { tz = "America/New_York" })
  eq(starts(ev, "2026-11-01", "2026-11-30"), { "2026-11-03T20:00" })
end

T["wall-clock time is kept across DST"] = function()
  local ev = rec("2026-03-02T09:00", "FREQ=WEEKLY;COUNT=2", { tz = "America/New_York", ["end"] = "2026-03-02T10:00" })
  local m = model.new({ display_tz = "UTC" })
  -- 2026-03-08 US DST starts: 3/2 is EST (14:00Z), 3/9 is EDT (13:00Z)
  m:add(ev)
  m:expand(2026)
  eq(starts(ev, "2026-03-01", "2026-03-31"), { "2026-03-02T09:00", "2026-03-09T09:00" })
  eq(m.info["R@2026-03-02"].time, "14:00")
  eq(m.info["R@2026-03-09"].time, "13:00")
  eq(m.info["R@2026-03-09"].time2, "14:00")
end

T["BYDAY (including ±n)"] = function()
  eq(starts(rec("2026-01-01", "FREQ=MONTHLY;BYDAY=-1FR"), "2026-01-01", "2026-04-30"), { "2026-01-30", "2026-02-27", "2026-03-27", "2026-04-24" })
  eq(starts(rec("2026-01-01", "FREQ=MONTHLY;BYDAY=2TU;COUNT=2"), "2026-01-01", "2026-12-31"), { "2026-01-13", "2026-02-10" })
  eq(starts(rec("2026-11-02", "FREQ=WEEKLY;BYDAY=MO,WE;COUNT=3"), "2026-01-01", "2026-12-31"), { "2026-11-02", "2026-11-04", "2026-11-09" })
  eq(starts(rec("2026-01-01", "FREQ=YEARLY;BYDAY=20MO;COUNT=2"), "2026-01-01", "2030-12-31"), { "2026-05-18", "2027-05-17" })
end

T["BYMONTHDAY (negative), BYMONTH"] = function()
  eq(starts(rec("2026-01-31", "FREQ=MONTHLY;BYMONTHDAY=-1;COUNT=4"), "2026-01-01", "2026-12-31"), { "2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30" })
  eq(starts(rec("2026-01-01", "FREQ=MONTHLY;BYMONTHDAY=1,15;COUNT=3"), "2026-01-01", "2026-12-31"), { "2026-01-01", "2026-01-15", "2026-02-01" })
  eq(starts(rec("2026-03-10", "FREQ=YEARLY;BYMONTH=3,9;COUNT=3"), "2026-01-01", "2030-12-31"), { "2026-03-10", "2026-09-10", "2027-03-10" })
end

T["BYSETPOS, WKST"] = function()
  -- Last weekday of every month
  eq(starts(rec("2026-01-01", "FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1;COUNT=3"), "2026-01-01", "2026-12-31"), { "2026-01-30", "2026-02-27", "2026-03-31" })
  -- Biweekly Mon/Sun: the week Sunday belongs to depends on WKST
  eq(starts(rec("2026-11-02", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;WKST=MO;COUNT=3"), "2026-11-01", "2026-12-31"), { "2026-11-02", "2026-11-08", "2026-11-16" })
  eq(starts(rec("2026-11-02", "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,SU;WKST=SU;COUNT=3"), "2026-11-01", "2026-12-31"), { "2026-11-02", "2026-11-15", "2026-11-16" })
end

T["YEARLY BYWEEKNO: dates within the calendar year are picked by their own week numbers"] = function()
  -- 2025-12-29 = Monday of 2026-W01
  eq(starts(rec("2025-12-29", "FREQ=YEARLY;INTERVAL=2;BYWEEKNO=1;BYDAY=MO;WKST=MO;COUNT=2"), "2025-01-01", "2031-12-31"), { "2025-12-29", "2027-01-04" })
  eq(starts(rec("2027-01-04", "FREQ=YEARLY;INTERVAL=2;BYWEEKNO=1;BYDAY=MO;WKST=MO;COUNT=2"), "2025-01-01", "2031-12-31"), { "2027-01-04", "2029-01-01" })
  eq(starts(rec("2025-12-29", "FREQ=YEARLY;BYWEEKNO=1;BYDAY=MO;WKST=MO;COUNT=3"), "2025-01-01", "2031-12-31"), { "2025-12-29", "2027-01-04", "2028-01-03" })
  -- 2027-01-01 = Friday of 2026-W53 (the last week runs into the next calendar year), 2027-12-31 = Friday of 2027-W52
  eq(starts(rec("2027-01-01", "FREQ=YEARLY;INTERVAL=2;BYWEEKNO=-1;BYDAY=FR;WKST=MO;COUNT=3"), "2025-01-01", "2031-12-31"), { "2027-01-01", "2027-12-31", "2029-12-28" })
  eq(starts(rec("2026-12-28", "FREQ=YEARLY;BYWEEKNO=53;BYDAY=FR;WKST=MO;COUNT=1"), "2025-01-01", "2031-12-31"), { "2027-01-01" })
end

T["2/29 and the 31st skip months that lack them"] = function()
  eq(starts(rec("2024-02-29", "FREQ=YEARLY;COUNT=3"), "2024-01-01", "2040-12-31"), { "2024-02-29", "2028-02-29", "2032-02-29" })
  eq(starts(rec("2026-01-31", "FREQ=MONTHLY;COUNT=4"), "2026-01-01", "2026-12-31"), { "2026-01-31", "2026-03-31", "2026-05-31", "2026-07-31" })
end

T["expansion within a range: excludes occurrences outside, includes overlapping spans, far future"] = function()
  local ev = rec("2026-11-02", "FREQ=WEEKLY", { ["end"] = "2026-11-04" })
  eq(starts(ev, "2026-11-17", "2026-11-18"), { "2026-11-16" }) -- 11/16~18 overlaps the range
  eq(starts(ev, "2030-01-01", "2030-01-07"), { "2029-12-31", "2030-01-07" }) -- jumps straight 4 years ahead (the 12/31~1/2 span overlaps)
  eq(recur.expand(ev, date.ymd(2026, 11, 9), date.ymd(2026, 11, 9))[1]["end"], "2026-11-11") -- keeps the duration (end - start)
  eq(starts(ev, "2026-01-01", "2026-10-31"), {}) -- before the start
end

T["EXDATE excludes; COUNT counts excluded occurrences too"] = function()
  local ev = rec("2026-11-04", "FREQ=WEEKLY;COUNT=3", { exdate = { "2026-11-11" } })
  eq(starts(ev, "2026-01-01", "2027-01-01"), { "2026-11-04", "2026-11-18" })
  eq(#starts(ev, "2026-01-01", "2027-01-01", { all = true }), 3)
end

T["last: COUNT expands past 10 years; skips EXDATE; never-matching rule ends"] = function()
  eq(date.format(recur.last(rec("2026-01-01", "FREQ=YEARLY;COUNT=15"))), "2040-01-01")
  eq(date.format(recur.last(rec("2026-01-01", "FREQ=YEARLY;COUNT=15", { exdate = { "2040-01-01" } }))), "2039-01-01")
  eq(date.format(recur.last(rec("2026-01-01", "FREQ=DAILY;COUNT=100000"))), date.format(date.ymd(2026, 1, 1) + 99999))
  eq(recur.last(rec("2026-01-01", "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30;COUNT=3")), nil)
end

T["last: UNTIL finds sparse occurrences more than 10 years before the cutoff"] = function()
  local ev = rec("2026-12-16", "FREQ=YEARLY;INTERVAL=12;UNTIL=20601231")
  eq(recur.last(ev), date.ymd(2050, 12, 16))
  ev.exdate = { "2050-12-16" }
  eq(recur.last(ev), date.ymd(2038, 12, 16))
  ev.exdate = { "2026-12-16", "2038-12-16", "2050-12-16" }
  eq(recur.last(ev), nil)
end

T["last: UTC UNTIL includes valid starts on the following local date"] = function()
  local ev = rec("2026-12-16T00:00", "FREQ=DAILY;UNTIL=20261216T160000Z", { tz = "Asia/Seoul" })
  eq(recur.last(ev), date.ymd(2026, 12, 17))
  ev.rrule = "FREQ=DAILY;UNTIL=20261216T145959Z"
  eq(recur.last(ev), date.ymd(2026, 12, 16))
end

T["an override occurrence replaces the master occurrence"] = function()
  local m = model.new()
  m:add(rec("2026-11-04", "FREQ=WEEKLY;COUNT=3", { exdate = { "2026-11-11" } }))
  m:add({ id = "O", title = "수정본", start = "2026-11-12", parent = "R", recurrence_id = "2026-11-11" })
  m:expand(2026)
  local function titles(d)
    return vim.tbl_map(function(e)
      return e.title
    end, m:events_on(date.parse_iso(d)))
  end
  eq(titles("2026-11-11"), {})
  eq(titles("2026-11-12"), { "수정본" })
  eq(titles("2026-11-18"), { "r" })
  eq(m:events_on(date.parse_iso("2026-11-18"))[1]._occ, "R")
  -- Deleting the master removes its occurrences too
  m:remove("R")
  eq(titles("2026-11-18"), {})
end

T["invalid rrule / aliases / description"] = function()
  eq(recur.parse("FREQ=HOURLY") == nil, true)
  eq(recur.parse("BYDAY=MO") == nil, true)
  eq(recur.normalize("weekdays"), "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR")
  eq(recur.normalize("Daily"), "FREQ=DAILY")
  eq(recur.normalize("bogus") == nil, true)
  eq(recur.describe("FREQ=WEEKLY;BYDAY=WE"), "매주 수요일")
  eq(recur.describe("FREQ=MONTHLY;BYDAY=-1FR"), "매월 마지막 금요일")
  eq(recur.truncate("FREQ=WEEKLY;COUNT=5", date.ymd(2026, 11, 11)), "FREQ=WEEKLY;UNTIL=20261110")
  eq(recur.remaining(rec("2026-11-04", "FREQ=WEEKLY;COUNT=5"), date.ymd(2026, 11, 18)), "FREQ=WEEKLY;COUNT=3")
end

-- ===== recurring.json storage / lock / watch =====
T["recurring.json: storage format, no year field, separate from year files"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ id = "R", start = "2026-11-04", rrule = "FREQ=WEEKLY", exdate = { "2026-11-11" } })))
  assert(store:add(H.event({ id = "N", start = "2026-11-05" })))
  local rf = H.read(dir .. "/default/recurring.json")
  assert(rf:find('"events"', 1, true) and not rf:find('"year"', 1, true))
  assert(rf:find('"rrule": "FREQ=WEEKLY"', 1, true) and rf:find('"exdate"', 1, true))
  assert(not H.read(dir .. "/default/2026.json"):find('"R"', 1, true))
  -- Re-read
  local b = H.store({ dir = dir })
  eq(b:recurring_events()[1].id, "R")
  eq(#b:events_for_year(2026), 1)
  -- Removing the rrule moves it to a year file; deleting leaves a tombstone
  local ev = vim.deepcopy(b:recurring_events()[1])
  ev.rrule = nil
  assert(b:update(ev))
  eq(#b:recurring_events(), 0)
  eq(#b:events_for_year(2026), 2)
end

T["recurring.json: lock convention (ordered after year files, creates .lock)"] = function()
  local store, dir = H.store()
  local lock = require("calendric.storage.lock")
  assert(store:add(H.event({ id = "R", start = "2026-11-04", rrule = "FREQ=DAILY" })))
  local h = assert(lock.acquire(dir .. "/default/recurring.json"))
  eq(vim.uv.fs_stat(dir .. "/default/recurring.json.lock") ~= nil, true)
  local old = lock.defaults.timeout_ms
  lock.defaults.timeout_ms = 100
  local ok, err = store:add(H.event({ id = "R2", start = "2026-11-05", rrule = "FREQ=DAILY" }))
  lock.defaults.timeout_ms = old
  eq(ok, nil)
  assert(err:find("recurring.json.lock", 1, true))
  lock.release({ h })
  assert(store:add(H.event({ id = "R2", start = "2026-11-05", rrule = "FREQ=DAILY" })))
  eq(vim.uv.fs_stat(dir .. "/default/recurring.json.lock"), nil)
end

T["recurring.json: merging external changes (newer updated wins)"] = function()
  local a, dir = H.store()
  assert(a:add(H.event({ id = "R", title = "a", start = "2026-11-04", rrule = "FREQ=DAILY" })))
  local b = H.store({ dir = dir })
  local ev = vim.deepcopy(b:recurring_events()[1])
  ev.title, ev.updated = "b", "2099-01-01T00:00:00Z"
  assert(b:update(ev))
  assert(a:add(H.event({ id = "R3", start = "2026-11-06", rrule = "FREQ=DAILY" })))
  local titles = {}
  for _, e in ipairs(a:recurring_events()) do
    titles[e.id] = e.title
  end
  eq(titles.R, "b")
  eq(vim.tbl_count(titles), 2)
end

local function wait(cond)
  return vim.wait(2000, cond, 10)
end

T["recurring.json watch: applies only external edits, ignores our own writes"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ id = "R", title = "a", start = "2026-11-04", rrule = "FREQ=DAILY" })))
  store:recurring_events()
  local calls = {}
  store.on_change = function(cal, key)
    calls[#calls + 1] = { cal, key }
  end
  local w = require("calendric.storage.watch").start(store)
  assert(store:add(H.event({ id = "R2", start = "2026-11-05", rrule = "FREQ=DAILY" })))
  vim.wait(400, function() return false end, 10)
  eq(calls, {})
  H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = { { id = "R", title = "외부", start = "2026-11-04", rrule = "FREQ=DAILY", updated = "2099-01-01T00:00:00Z" } } }))
  assert(wait(function() return #calls > 0 end))
  vim.wait(300, function() return false end, 10)
  eq(calls, { { "default", "recurring" } })
  eq(store:load_year("default", "recurring")[1].title, "외부")
  w:stop()
end

T["invalid recurrence diagnostics survive retries and identify skipped masters"] = function()
  local _, err = recur.normalize("FREQ=HOURLY")
  eq(err, "unsupported FREQ: HOURLY")
  local _, retry = recur.normalize("FREQ=HOURLY")
  eq(retry, err)
  for _, rule in ipairs({
    "FREQ=DAILY;COUNT=3;UNTIL=20261231",
    "BYDAY=2TU;FREQ=WEEKLY",
    "FREQ=DAILY;BYDAY=-2FR",
  }) do
    eq(recur.normalize(rule), nil)
  end
  local notify, warning = vim.notify, nil
  vim.notify = function(msg, level)
    warning = { msg, level }
  end
  local m = model.new()
  local ok, added = pcall(m.add, m, rec("2026-12-22", "FREQ=HOURLY", { title = "Hourly ping" }))
  vim.notify = notify
  eq(ok, true)
  eq(added, nil)
  eq(m:get("R"), nil)
  eq(warning, { 'calendric: skipping "Hourly ping" (R): unsupported FREQ: HOURLY', vim.log.levels.WARN })
end

T["describes recurrence positions and signed ordinals"] = function()
  eq(recur.describe("FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1"), "매월 월요일,화요일,수요일,목요일,금요일 중 마지막")
  eq(recur.describe("FREQ=MONTHLY;BYDAY=-2FR"), "매월 끝에서 2번째 금요일")
  eq(recur.describe("FREQ=YEARLY;BYYEARDAY=-2"), "매년 연중 끝에서 2번째 날")
  eq(recur.describe("FREQ=YEARLY;BYWEEKNO=2"), "매년 연중 2번째 주")
end

T["first match checks long intervals, impossible filters and exact UNTIL"] = function()
  eq(recur.first(rec("2026-12-22", "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30")), nil)
  eq(recur.first(rec("2027-12-22", "FREQ=YEARLY;INTERVAL=101;BYMONTH=2;BYMONTHDAY=29")), date.parse_iso("2128-02-29"))
  eq(recur.first(rec("2026-12-22T09:30", "FREQ=DAILY;UNTIL=20261222T003000Z", { tz = "Asia/Seoul" })), date.parse_iso("2026-12-22"))
  eq(recur.first(rec("2026-12-22T09:30", "FREQ=DAILY;UNTIL=20261222T002959Z", { tz = "Asia/Seoul" })), nil)
end

T["recurring holiday counts re-place sensitive events and deduplicate adjacent expansions"] = function()
  local m = model.new({ holiday_calendars = { "holidays" } })
  local j = date.parse_iso("2026-12-31")
  m:add(rec("2026-12-30", "FREQ=DAILY;COUNT=5", { id = "standup", skip_weekend = "weekend+holiday" }))
  m:expand_range(j, j + 1)
  eq(#m:events_on(j), 1)
  for _, id in ipairs({ "h1", "h2" }) do
    m:add(rec("2026-12-31", "FREQ=YEARLY", { id = id, calendar = "holidays" }))
  end
  eq(m.hdays[j], 2)
  eq(#m:events_on(j), 2)
  m:remove("h1")
  eq(m:events_on(j)[1]._occ, "h2")
  m:remove("h2")
  eq(m.hdays[j], nil)
  eq(m:events_on(j)[1]._occ, "standup")
end

return T
