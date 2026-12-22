local eq = MiniTest.expect.equality
local date = require("calendric.date")
local cursor = require("calendric.cursor")
local H = require("helpers")

local T = MiniTest.new_set()

local function mv(start, dir, opts)
  local c = cursor.new(start)
  cursor.move(c, dir, opts)
  return c.date
end

T["hjkl movement"] = function()
  eq(mv("2026-11-04", "right"), "2026-11-05")
  eq(mv("2026-11-04", "left"), "2026-11-03")
  eq(mv("2026-11-04", "down"), "2026-11-11")
  eq(mv("2026-11-04", "up"), "2026-10-28")
end

T["crossing month/year boundaries"] = function()
  eq(mv("2026-11-30", "right"), "2026-12-01")
  eq(mv("2026-12-31", "right"), "2027-01-01")
  eq(mv("2027-01-01", "left"), "2026-12-31")
  eq(mv("2026-12-29", "down"), "2027-01-05")
  eq(mv("2026-03-01", "up"), "2026-02-22")
  eq(mv("2026-01-31", "next_month"), "2026-02-28")
  eq(mv("2026-01-15", "prev_month"), "2025-12-15")
  eq(mv("2024-02-29", "next_year"), "2025-02-28")
  eq(mv("2026-11-24", "prev_year"), "2025-11-24")
end

T["movement resets slot/event_idx"] = function()
  local c = cursor.new("2026-11-04")
  c.slot, c.event_idx = 600, 2
  cursor.move(c, "right")
  eq({ c.slot, c.event_idx }, { nil, nil })
end

T["week start/end movement"] = function()
  eq(mv("2026-11-04", "week_start", { week_start = 1 }), "2026-11-02")
  eq(mv("2026-11-04", "week_end", { week_start = 1 }), "2026-11-08")
  eq(mv("2026-11-04", "week_start", { week_start = 0 }), "2026-11-01")
  eq(mv("2026-11-04", "week_end", { week_start = 0 }), "2026-11-07")
end

T["gg/G: top (all-day) / last slot of the week/day views"] = function()
  local c = cursor.new("2026-11-04")
  c.slot = 600
  local o = { view = "week", first_slot = 480, last_slot = 1200 }
  cursor.move(c, "bottom", o)
  eq({ c.date, c.slot }, { "2026-11-04", 1200 })
  cursor.move(c, "top", o)
  eq({ c.date, c.slot }, { "2026-11-04", nil })
  c.slot = 600
  cursor.move(c, "bottom", { view = "month" })
  eq(c.slot, nil)
end

T["today"] = function()
  local restore = H.mock_today(2026, 11, 24)
  eq(cursor.new().date, "2026-11-24")
  eq(mv("2020-01-01", "today"), "2026-11-24")
  restore()
end

T["hide_weekend: skips weekends"] = function()
  local o = { hide_weekend = true, week_start = 1 }
  eq(mv("2026-11-06", "right", o), "2026-11-09") -- Fri -> Mon of the next week
  eq(mv("2026-11-09", "left", o), "2026-11-06") -- Mon -> Fri of the previous week
  eq(mv("2026-11-04", "right", o), "2026-11-05")
  eq(mv("2026-11-04", "week_start", o), "2026-11-02")
  eq(mv("2026-11-04", "week_end", o), "2026-11-06") -- Friday
  eq(mv("2026-11-04", "down", o), "2026-11-11")
  -- Mon-Fri even in weeks starting on Sunday
  local o0 = { hide_weekend = true, week_start = 0 }
  eq(mv("2026-11-04", "week_start", o0), "2026-11-02")
  eq(mv("2026-11-04", "week_end", o0), "2026-11-06")
  -- If a month/year jump lands on a weekend, the next Monday
  eq(mv("2026-01-31", "next_month", o), "2026-03-02") -- 2/28 (Sat) -> 3/2 (Mon)
  eq(mv("2026-11-04", "next_month", o), "2026-12-04")
end

T["hide_weekend: no skipping in the day view"] = function()
  eq(mv("2026-11-06", "right", { hide_weekend = true, view = "day" }), "2026-11-07")
end

T["goto to a weekend date switches to the day view"] = function()
  local c = cursor.new("2026-11-04")
  eq(cursor.goto_date(c, "2026-11-07", { hide_weekend = true, view = "month" }), "day")
  eq(c.date, "2026-11-07")
  eq(cursor.goto_date(c, "2026-11-09", { hide_weekend = true, view = "month" }), nil)
  eq(cursor.goto_date(c, "2026-11-07", { hide_weekend = false, view = "month" }), nil)
  eq(cursor.goto_date(c, date.ymd(2026, 11, 14), { hide_weekend = true, view = "day" }), nil)
  eq(c.date, "2026-11-14")
end

T["day and week steps stop at the representable date boundaries"] = function()
  for _, dir in ipairs({ "left", "up" }) do
    eq(mv("0000-01-01", dir), "0000-01-01")
  end
  for _, dir in ipairs({ "right", "down" }) do
    eq(mv("9999-12-31", dir), "9999-12-31")
  end
end

return T
