-- JDN-based date arithmetic. Dates are handled as integer JDNs. 0=Sunday ... 6=Saturday.
local M = {}

local EPOCH_JDN = 2440588 -- 1970-01-01
M.EPOCH_JDN = EPOCH_JDN

local floor = math.floor

function M.is_leap(y)
  return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0
end

local MDAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
function M.days_in_month(y, m)
  if m == 2 and M.is_leap(y) then
    return 29
  end
  return MDAYS[m]
end

function M.ymd(y, m, d)
  local a = floor((14 - m) / 12)
  local y2 = y + 4800 - a
  local m2 = m + 12 * a - 3
  return d + floor((153 * m2 + 2) / 5) + 365 * y2 + floor(y2 / 4) - floor(y2 / 100) + floor(y2 / 400) - 32045
end

M.MIN_JDN, M.MAX_JDN = M.ymd(0, 1, 1), M.ymd(9999, 12, 31)

function M.to_ymd(jdn)
  local a = jdn + 32044
  local b = floor((4 * a + 3) / 146097)
  local c = a - floor(146097 * b / 4)
  local d = floor((4 * c + 3) / 1461)
  local e = c - floor(1461 * d / 4)
  local m = floor((5 * e + 2) / 153)
  local day = e - floor((153 * m + 2) / 5) + 1
  local month = m + 3 - 12 * floor(m / 10)
  local year = 100 * b + d - 4800 + floor(m / 10)
  return year, month, day
end

function M.weekday(jdn)
  return (jdn + 1) % 7
end

function M.is_weekend(jdn)
  local w = M.weekday(jdn)
  return w == 0 or w == 6
end

--- week_start: 1=Monday, 0=Sunday
function M.week_start(jdn, ws)
  return jdn - (M.weekday(jdn) - ws) % 7
end

function M.week_end(jdn, ws)
  return M.week_start(jdn, ws) + 6
end

function M.add_months(jdn, n)
  local y, m, d = M.to_ymd(jdn)
  local t = y * 12 + (m - 1) + n
  local ny, nm = floor(t / 12), t % 12 + 1
  return M.ymd(ny, nm, math.min(d, M.days_in_month(ny, nm)))
end

function M.add_years(jdn, n)
  return M.add_months(jdn, 12 * n)
end

function M.format(jdn)
  return string.format("%04d-%02d-%02d", M.to_ymd(jdn))
end

--- "YYYY-MM-DD" (only the date part, even if followed by T..) -> jdn, nil if invalid
function M.parse_iso(s)
  local y, m, d = tostring(s):match("^(%d%d%d%d)-(%d%d)-(%d%d)")
  if not y then
    return nil
  end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  if m < 1 or m > 12 or d < 1 or d > M.days_in_month(y, m) then
    return nil
  end
  return M.ymd(y, m, d)
end

--- Today (JDN) in the display time zone. Tests replace this function to mock it.
function M.today()
  local tz = require("calendric.tz") -- lazy: calendric.tz requires this module
  return floor(tz.to_local(tz.local_zone(), os.time()) / 86400) + EPOCH_JDN
end

local WEEKDAYS = { sunday = 0, monday = 1, tuesday = 2, wednesday = 3, thursday = 4, friday = 5, saturday = 6 }
local function weekday_by_name(s)
  for name, n in pairs(WEEKDAYS) do
    if s == name or (#s >= 3 and name:sub(1, #s) == s) then
      return n
    end
  end
end

local MIN_JDN, MAX_JDN = M.ymd(0, 1, 1), M.ymd(9999, 12, 31)

--- Parse a goto expression: `2026-11-02`, `11-02`, `+3d`, `-1w`, `next friday`.
--- Relative expressions are based on base (JDN, default today). Returns nil, error message on failure.
function M.parse(expr, base)
  base = base or M.today()
  local s = vim.trim(tostring(expr or "")):lower()
  local j = M.parse_iso(s)
  if j and s:match("^%d%d%d%d%-%d%d%-%d%d$") then
    return j
  end
  local mm, dd = s:match("^(%d%d?)-(%d%d?)$")
  if mm then
    local y = M.to_ymd(base)
    mm, dd = tonumber(mm), tonumber(dd)
    if mm >= 1 and mm <= 12 and dd >= 1 and dd <= M.days_in_month(y, mm) then
      return M.ymd(y, mm, dd)
    end
  end
  local sign, n, unit = s:match("^([+-])(%d+)([dwmy])$")
  if sign then
    n = tonumber(n) * (sign == "-" and -1 or 1)
    local r
    if unit == "d" then
      r = base + n
    elseif unit == "w" then
      r = base + 7 * n
    elseif math.abs(unit == "y" and 12 * n or n) <= 12 * 10000 then -- larger month counts break add_months
      r = unit == "m" and M.add_months(base, n) or M.add_years(base, n)
    end
    -- Only dates representable as YYYY-MM-DD (years 0000-9999)
    if r and r >= MIN_JDN and r <= MAX_JDN then
      return r
    end
  end
  local name = s:match("^next%s+(%a+)$")
  local wd = name and weekday_by_name(name)
  if wd then
    return base + ((wd - M.weekday(base) - 1) % 7) + 1
  end
  return nil, "invalid date: " .. tostring(expr)
end

return M
