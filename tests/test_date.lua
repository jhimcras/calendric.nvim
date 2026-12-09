local eq = MiniTest.expect.equality
local date = require("calendric.date")
local H = require("helpers")

local T = MiniTest.new_set()

T["JDN round trip"] = function()
  for _, ymd in ipairs({ { 1970, 1, 1 }, { 2000, 2, 29 }, { 2026, 11, 24 }, { 1900, 3, 1 }, { 2100, 12, 31 } }) do
    local j = date.ymd(unpack(ymd))
    eq({ date.to_ymd(j) }, ymd)
  end
  eq(date.ymd(1970, 1, 1), date.EPOCH_JDN)
  eq(date.ymd(2026, 11, 25) - date.ymd(2026, 11, 24), 1)
  -- Round trip over a continuous range
  for j = date.ymd(1999, 12, 1), date.ymd(2001, 3, 31) do
    eq(date.ymd(date.to_ymd(j)), j)
  end
end

T["leap years and days per month"] = function()
  eq(date.is_leap(1900), false)
  eq(date.is_leap(2000), true)
  eq(date.is_leap(2024), true)
  eq(date.is_leap(2026), false)
  eq(date.days_in_month(2024, 2), 29)
  eq(date.days_in_month(1900, 2), 28)
  eq(date.days_in_month(2000, 2), 29)
  eq(date.days_in_month(2026, 4), 30)
  eq(date.days_in_month(2026, 12), 31)
end

T["weekday calculation"] = function()
  eq(date.weekday(date.ymd(2026, 11, 2)), 1) -- Mon
  eq(date.weekday(date.ymd(2026, 11, 8)), 0) -- Sun
  eq(date.weekday(date.ymd(2000, 1, 1)), 6) -- Sat
  eq(date.weekday(date.ymd(1970, 1, 1)), 4) -- Thu
  eq(date.is_weekend(date.ymd(2026, 11, 7)), true)
  eq(date.is_weekend(date.ymd(2026, 11, 6)), false)
end

T["week start/end per week start day"] = function()
  local wed = date.ymd(2026, 11, 4)
  eq(date.format(date.week_start(wed, 1)), "2026-11-02")
  eq(date.format(date.week_end(wed, 1)), "2026-11-08")
  eq(date.format(date.week_start(wed, 0)), "2026-11-01")
  eq(date.format(date.week_end(wed, 0)), "2026-11-07")
  -- The start day itself, and Sunday (last day of the week when weeks start on Monday)
  eq(date.format(date.week_start(date.ymd(2026, 11, 2), 1)), "2026-11-02")
  eq(date.format(date.week_start(date.ymd(2026, 11, 8), 1)), "2026-11-02")
  eq(date.format(date.week_start(date.ymd(2026, 11, 8), 0)), "2026-11-08")
end

T["month/year movement clamps to the last day of the month"] = function()
  eq(date.format(date.add_months(date.ymd(2026, 1, 31), 1)), "2026-02-28")
  eq(date.format(date.add_months(date.ymd(2024, 1, 31), 1)), "2024-02-29")
  eq(date.format(date.add_months(date.ymd(2026, 3, 31), -1)), "2026-02-28")
  eq(date.format(date.add_months(date.ymd(2026, 12, 15), 1)), "2027-01-15")
  eq(date.format(date.add_months(date.ymd(2026, 1, 15), -1)), "2025-12-15")
  eq(date.format(date.add_months(date.ymd(2026, 1, 15), -13)), "2024-12-15")
  eq(date.format(date.add_years(date.ymd(2024, 2, 29), 1)), "2025-02-28")
  eq(date.format(date.add_years(date.ymd(2024, 2, 29), 4)), "2028-02-29")
end

T["format/parse_iso"] = function()
  eq(date.format(date.ymd(2026, 1, 5)), "2026-01-05")
  eq(date.parse_iso("2026-11-02T13:00"), date.ymd(2026, 11, 2))
  eq(date.parse_iso("2026-02-30"), nil)
  eq(date.parse_iso("garbage"), nil)
end

T["parse (goto expressions)"] = function()
  local restore = H.mock_today(2026, 11, 24) -- Tuesday
  local function p(s)
    local j, err = date.parse(s)
    return j and date.format(j) or nil, err
  end
  eq(p("2026-11-02"), "2026-11-02")
  eq(p("11-02"), "2026-11-02")
  eq(p("2-29"), nil) -- 2026 is not a leap year
  eq(p("+3d"), "2026-11-27")
  eq(p("-1w"), "2026-11-17")
  eq(p("+1m"), "2026-12-24")
  eq(p("+1y"), "2027-11-24")
  eq(p("next friday"), "2026-11-27")
  eq(p("next tuesday"), "2026-12-01") -- if today is Tuesday, next week
  eq(p("Next Mon"), "2026-11-30")
  eq(date.format(date.parse("+2d", date.ymd(2026, 12, 30))), "2027-01-01") -- with base given
  restore()
end

T["parse invalid input"] = function()
  for _, bad in ipairs({ "", "abc", "2026-13-01", "2026-02-30", "13-01", "+3x", "next funday", "3d" }) do
    local j, err = date.parse(bad, date.ymd(2026, 11, 24))
    eq(j, nil)
    eq(type(err), "string")
  end
end

T["parse rejects relative dates outside 0000-9999"] = function()
  local base = date.ymd(2026, 11, 24)
  for _, bad in ipairs({ "+99999999d", "-99999999d", "+9999999w", "+99999999m", "-99999999m", "+99999999y",
    "-99999999y", "+8000y", "-2027y", "+" .. string.rep("9", 400) .. "d", "+" .. string.rep("9", 400) .. "y" }) do
    local j, err = date.parse(bad, base)
    eq(j, nil)
    eq(err, "invalid date: " .. bad)
  end
  -- The boundaries themselves are accepted
  eq(date.format(date.parse("+" .. (date.ymd(9999, 12, 31) - base) .. "d", base)), "9999-12-31")
  eq(date.format(date.parse("-2026y", base)), "0000-11-24")
  eq(date.format(date.parse("+7973y", base)), "9999-11-24")
end

return T
