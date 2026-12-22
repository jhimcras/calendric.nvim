-- RRULE parsing and occurrence expansion (RFC 5545 §3.3.10, daily or coarser). Expansion is based on the wall clock (date+time) of the event tz.
local date = require("calendric.date")

local M = {}

local WD = { SU = 0, MO = 1, TU = 2, WE = 3, TH = 4, FR = 5, SA = 6 }
local FREQS = { DAILY = true, WEEKLY = true, MONTHLY = true, YEARLY = true }
local floor = math.floor
-- Number of periods per Gregorian cycle for each frequency.
local CYCLE = { DAILY = 146097, WEEKLY = 20871, MONTHLY = 4800, YEARLY = 400 }
local MAX_JDN = date.ymd(9999, 12, 31)

local function ints(v, lo, hi, name)
  local out = {}
  for tok in v:gmatch("[^,]+") do
    local n = tonumber(tok)
    if not n or n ~= floor(n) or n == 0 or math.abs(n) > hi or n < -hi or (lo > 0 and n < 0) then
      return nil, "invalid " .. name .. ": " .. tok
    end
    out[#out + 1] = n
  end
  return out
end

local function parse_until(v)
  local y, m, d, rest = v:match("^(%d%d%d%d)%-?(%d%d)%-?(%d%d)(.*)$")
  local j = y and date.parse_iso(string.format("%s-%s-%s", y, m, d))
  if not j then
    return nil, "invalid UNTIL: " .. v
  end
  local u = { jdn = j }
  local h, mi, s, z = rest:match("^T(%d%d):?(%d%d):?(%d%d)(Z?)$")
  if h then
    u.secs, u.utc = h * 3600 + mi * 60 + s, z == "Z"
    u.wall = (j - date.EPOCH_JDN) * 86400 + u.secs
  elseif rest ~= "" then
    return nil, "invalid UNTIL: " .. v
  end
  return u
end

local parsed = {}

--- "FREQ=MONTHLY;BYDAY=-1FR" -> rule | nil, err
function M.parse(str)
  if type(str) ~= "string" then
    return nil, "rrule must be a string"
  end
  local entry = parsed[str]
  if not entry then
    local rule, err = M._parse(str)
    entry = { rule = rule, err = err }
    parsed[str] = entry
  end
  return entry.rule, entry.err
end

function M._parse(str)
  local r = { interval = 1, wkst = 1 }
  local body = tostring(str):gsub("^%s*RRULE:", "")
  for part in body:gmatch("[^;]+") do
    local k, v = part:match("^%s*(%a+)%s*=%s*(.-)%s*$")
    k = k and k:upper()
    if not k or v == "" then
      return nil, "invalid rrule: " .. part
    end
    local e
    if k == "FREQ" then
      r.freq = v:upper()
      if not FREQS[r.freq] then
        return nil, "unsupported FREQ: " .. v
      end
    elseif k == "INTERVAL" or k == "COUNT" then
      local n = tonumber(v)
      if not n or n < 1 or n ~= floor(n) then
        return nil, "invalid " .. k .. ": " .. v
      end
      r[k:lower()] = n
    elseif k == "UNTIL" then
      r.until_, e = parse_until(v)
    elseif k == "WKST" then
      r.wkst = WD[v:upper()]
      if not r.wkst then
        return nil, "invalid WKST: " .. v
      end
    elseif k == "BYDAY" then
      r.byday = {}
      for tok in v:gmatch("[^,]+") do
        local n, wd = tok:upper():match("^([+-]?%d*)(%a%a)$")
        if not wd or not WD[wd] or (n ~= "" and not tonumber(n)) or tonumber(n) == 0 or math.abs(tonumber(n) or 0) > 53 then
          return nil, "invalid BYDAY: " .. tok
        end
        r.byday[#r.byday + 1] = { wd = WD[wd], n = tonumber(n) }
      end
    elseif k == "BYMONTHDAY" then
      r.bymonthday, e = ints(v, 0, 31, k)
    elseif k == "BYMONTH" then
      r.bymonth, e = ints(v, 1, 12, k)
    elseif k == "BYYEARDAY" then
      r.byyearday, e = ints(v, 0, 366, k)
    elseif k == "BYWEEKNO" then
      r.byweekno, e = ints(v, 0, 53, k)
    elseif k == "BYSETPOS" then
      r.bysetpos, e = ints(v, 0, 366, k)
    else
      return nil, "unsupported rrule part: " .. k
    end
    if e then
      return nil, e
    end
  end
  if not r.freq then
    return nil, "FREQ is required"
  end
  if r.count and r.until_ then
    return nil, "rrule COUNT and UNTIL cannot be combined"
  end
  if r.freq == "DAILY" or r.freq == "WEEKLY" or (r.freq == "YEARLY" and r.byweekno) then
    for _, b in ipairs(r.byday or {}) do
      if b.n then
        return nil, "ordinal BYDAY is not allowed with " .. (r.byweekno and r.freq == "YEARLY" and "BYWEEKNO" or ("FREQ=" .. r.freq))
      end
    end
  end
  return r
end

-- Week number: first week = the first week with at least 4 days of the year (per WKST). Returns the year the week belongs to, the week number, and the number of weeks in that year
local function first_week(y, wkst)
  return date.week_start(date.ymd(y, 1, 4), wkst)
end
local function weekno(j, wkst)
  local ws = date.week_start(j, wkst)
  local wy = date.to_ymd(ws + 3)
  local f = first_week(wy, wkst)
  return wy, (ws - f) / 7 + 1, (first_week(wy + 1, wkst) - f) / 7
end

local function has(list, v, neg_base)
  for _, x in ipairs(list) do
    if x == v or x == v - neg_base - 1 then
      return true
    end
  end
  return false
end

--- Occurrences of recurring event ev that overlap [from, to] (JDN). Returns { {start=, end=}, ... } (ascending by original start date)
--- opts.all=true ignores EXDATE.
function M.expand(ev, from, to, opts)
  local r = M.parse(ev.rrule or "")
  local d0 = date.parse_iso(ev.start or "")
  if not r or not d0 then
    return {}
  end
  local timepart = ev.start:match("T(%d%d:%d%d)")
  local dur, etime = 0, nil
  if ev["end"] then
    dur = math.max(0, (date.parse_iso(ev["end"]) or d0) - d0)
    etime = ev["end"]:match("T(%d%d:%d%d)")
  end
  local ex = {}
  if not (opts and opts.all) then
    for _, x in ipairs(ev.exdate or {}) do
      ex[x:sub(1, 10)] = true
    end
  end
  local y0, m0, dd0 = date.to_ymd(d0)
  local wd0 = date.weekday(d0)
  local freq, I, wkst = r.freq, r.interval, r.wkst

  local byday, bymonthday, bymonth = r.byday, r.bymonthday, r.bymonth
  if freq == "WEEKLY" and not byday then
    byday = { { wd = wd0 } }
  elseif freq == "MONTHLY" and not (bymonthday or byday or r.byyearday) then
    bymonthday = { dd0 }
  elseif freq == "YEARLY" then
    if r.byweekno and not byday then
      byday = { { wd = wd0 } }
    elseif not (r.byyearday or bymonthday or byday or r.byweekno) then
      bymonthday, bymonth = { dd0 }, bymonth or { m0 }
    end
  end
  local month_scope = freq == "MONTHLY" or (freq == "YEARLY" and bymonth ~= nil)
  local ordinal = freq == "MONTHLY" or freq == "YEARLY"

  local function matches(j)
    local y, m, d = date.to_ymd(j)
    local dim = date.days_in_month(y, m)
    if bymonth and not has(bymonth, m, 12) then
      return false
    end
    if bymonthday and not has(bymonthday, d, dim) then
      return false
    end
    if r.byyearday then
      local ylen = date.is_leap(y) and 366 or 365
      if not has(r.byyearday, j - date.ymd(y, 1, 1) + 1, ylen) then
        return false
      end
    end
    if r.byweekno and freq == "YEARLY" then
      local _, wn, nw = weekno(j, wkst)
      if not has(r.byweekno, wn, nw) then
        return false
      end
    end
    if byday then
      local wd, ok = date.weekday(j), false
      for _, b in ipairs(byday) do
        if b.wd == wd then
          if not (b.n and ordinal) then
            ok = true
          elseif month_scope then
            ok = b.n == floor((d - 1) / 7) + 1 or b.n == -(floor((dim - d) / 7) + 1)
          else
            local yd, ylen = j - date.ymd(y, 1, 1), date.is_leap(y) and 366 or 365
            ok = b.n == floor(yd / 7) + 1 or b.n == -(floor((ylen - 1 - yd) / 7) + 1)
          end
          if ok then
            break
          end
        end
      end
      if not ok then
        return false
      end
    end
    return true
  end

  -- (start, end) of period n. With BYWEEKNO the period is still the calendar year, and each date is picked by its own week number
  local base = y0 * 12 + m0 - 1
  local wk0 = date.week_start(d0, wkst)
  local function period(n)
    if freq == "DAILY" then
      local j = d0 + n * I
      return j, j
    elseif freq == "WEEKLY" then
      local j = wk0 + 7 * I * n
      return j, j + 6
    elseif freq == "MONTHLY" then
      local t = base + n * I
      local y, m = floor(t / 12), t % 12 + 1
      return date.ymd(y, m, 1), date.ymd(y, m, date.days_in_month(y, m))
    end
    local y = y0 + n * I
    return date.ymd(y, 1, 1), date.ymd(y, 12, 31)
  end

  local lo = from - dur
  local first_only = opts and opts.first
  local n = 0
  if not r.count and lo > d0 then
    if freq == "DAILY" then
      n = floor((lo - d0) / I) - 1
    elseif freq == "WEEKLY" then
      n = floor((lo - wk0) / (7 * I)) - 1
    elseif freq == "MONTHLY" then
      local ly, lm = date.to_ymd(lo)
      n = floor((ly * 12 + lm - 1 - base) / I) - 1
    else
      n = floor((date.to_ymd(lo) - y0) / I) - 1
    end
    n = math.max(0, n)
  end

  local u = r.until_
  local function past_until(j)
    if not u then
      return false
    end
    if not u.secs then
      return j > u.jdn
    end
    local wall = (j - date.EPOCH_JDN) * 86400
    if timepart then
      wall = wall + timepart:sub(1, 2) * 3600 + timepart:sub(4, 5) * 60
    end
    if u.utc and ev.tz and timepart then
      local ok, utc = pcall(require("calendric.tz").to_utc, ev.tz, wall)
      wall = ok and utc or wall
    end
    return wall > u.wall
  end

  -- opts.last=true returns only the start JDN of the last non-excluded occurrence (or nil), without building the list.
  -- The calendar repeats every 400 years (146097 days), so 400*INTERVAL years without an occurrence means there are no more.
  local last_only = opts and opts.last
  local out, count, last, seen = {}, 0, nil, d0
  while true do
    local ps, pe = period(n)
    -- Period zero may start before DTSTART, so also inspect its next cycle.
    if (first_only and (n > CYCLE[freq] or ps > to or (u and ps > u.jdn + (u.utc and 1 or 0))))
      or ps - 7 > to or (last_only and ps - seen > 146097 * I) then
      break
    end
    local cands = {}
    for j = ps, pe do
      if matches(j) then
        cands[#cands + 1] = j
      end
    end
    if r.bysetpos then
      local sel = {}
      for _, p in ipairs(r.bysetpos) do
        local c = cands[p > 0 and p or #cands + p + 1]
        if c then
          sel[c] = true
        end
      end
      cands = vim.tbl_keys(sel)
      table.sort(cands)
    end
    for _, j in ipairs(cands) do
      if j >= d0 then
        if (r.count and count >= r.count) or past_until(j) then
          if last_only or first_only then
            return last
          end
          return out
        end
        count, seen = count + 1, j
        if first_only and j <= to then
          return j
        elseif last_only then
          if next(ex) == nil or not ex[date.format(j)] then
            last = j
          end
        elseif j + dur >= from and j <= to and not ex[date.format(j)] then
          out[#out + 1] = {
            start = date.format(j) .. (timepart and ("T" .. timepart) or ""),
            ["end"] = ev["end"] and (date.format(j + dur) .. (etime and ("T" .. etime) or "")) or nil,
          }
        end
      end
    end
    n = n + 1
  end
  if last_only or first_only then
    return last
  end
  return out
end

--- First matching start date, ignoring exception dates. Nil when no recurrence can occur.
function M.first(ev)
  local start = date.parse_iso(ev.start or "")
  if start and M.parse(ev.rrule) then
    return M.expand(ev, start, MAX_JDN, { first = true, all = true })
  end
end

local WINDOW = 3660

--- Start date (JDN) of the next (dir=1)/previous (dir=-1) occurrence after `after` (JDN) | nil. Searches only within a 10-year range.
function M.nearest(ev, after, dir)
  local list
  if dir > 0 then
    list = M.expand(ev, after + 1, after + WINDOW)
    for _, o in ipairs(list) do
      local j = date.parse_iso(o.start)
      if j > after then
        return j
      end
    end
  else
    list = M.expand(ev, after - WINDOW, after - 1)
    for i = #list, 1, -1 do
      local j = date.parse_iso(list[i].start)
      if j < after then
        return j
      end
    end
  end
end

--- Start date (JDN) of the last occurrence of a finite recurrence (COUNT/UNTIL) | nil. nil for an infinite recurrence.
--- COUNT expands from the start; UNTIL searches backward in growing ranges down to the start.
function M.last(ev)
  local r = M.parse(ev.rrule or "")
  local d0 = date.parse_iso(ev.start or "")
  if not (r and d0 and (r.count or r.until_)) then
    return nil
  end
  if not r.until_ then
    return M.expand(ev, d0, math.huge, { last = true })
  end
  -- A UTC cutoff can include starts on the following local date; expand checks the exact instant.
  local hi, width = r.until_.jdn + (r.until_.utc and 1 or 0), 128
  while hi >= d0 do
    local lo = math.max(d0, hi - width + 1)
    local list = M.expand(ev, lo, hi)
    if #list > 0 then
      return date.parse_iso(list[#list].start)
    end
    hi, width = lo - 1, width * 4
  end
end

--- Change KEY in an rrule string (val=nil removes it)
function M.set(rrule, key, val)
  local parts, done = {}, false
  for part in rrule:gmatch("[^;]+") do
    if part:match("^%s*(%a+)"):upper() == key then
      if val and not done then
        parts[#parts + 1], done = key .. "=" .. val, true
      end
    else
      parts[#parts + 1] = part
    end
  end
  if val and not done then
    parts[#parts + 1] = key .. "=" .. val
  end
  return table.concat(parts, ";")
end

--- Set UNTIL so the recurrence stops before jdn (removes COUNT)
function M.truncate(rrule, jdn)
  return M.set(M.set(rrule, "COUNT", nil), "UNTIL", (date.format(jdn - 1):gsub("-", "")))
end

--- rrule of the new recurring event split off for "this and following occurrences": COUNT becomes the remaining count
function M.remaining(ev, jdn)
  local r = M.parse(ev.rrule)
  if not (r and r.count) then
    return ev.rrule
  end
  local before = #M.expand(ev, date.parse_iso(ev.start), jdn - 1, { all = true })
  return M.set(ev.rrule, "COUNT", tostring(math.max(1, r.count - before)))
end

local ALIASES = {
  daily = "FREQ=DAILY",
  weekly = "FREQ=WEEKLY",
  monthly = "FREQ=MONTHLY",
  yearly = "FREQ=YEARLY",
  weekdays = "FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR",
}

--- Edit buffer input (alias or RRULE) -> rrule string | nil, err
function M.normalize(s)
  local v = ALIASES[s:lower()] or s:gsub("^[Rr][Rr][Uu][Ll][Ee]:", "")
  local r, err = M.parse(v)
  if not r then
    return nil, err
  end
  return v
end

local DAY_NAMES = { [0] = "일", "월", "화", "수", "목", "금", "토" }

local function ordinal_name(n)
  if n == -1 then
    return "마지막"
  end
  if n < 0 then
    return "끝에서 " .. -n .. "번째"
  end
  return n .. "번째"
end

--- Human-readable recurrence rule, in Korean (e.g. "매주 수요일" = every Wednesday)
function M.describe(rrule)
  local r = M.parse(rrule or "")
  if not r then
    return tostring(rrule)
  end
  local f = r.freq
  local unit = { DAILY = "일", WEEKLY = "주", MONTHLY = "개월", YEARLY = "년" }
  local parts = { r.interval == 1 and ({ DAILY = "매일", WEEKLY = "매주", MONTHLY = "매월", YEARLY = "매년" })[f] or (r.interval .. unit[f] .. "마다") }
  if r.bymonth then
    parts[#parts + 1] = table.concat(vim.tbl_map(function(m) return m .. "월" end, r.bymonth), ",")
  end
  if r.bymonthday then
    parts[#parts + 1] = table.concat(vim.tbl_map(function(d) return d == -1 and "마지막 날" or (d < 0 and ("끝에서 " .. -d .. "번째 날") or (d .. "일")) end, r.bymonthday), ",")
  end
  if r.byday then
    parts[#parts + 1] = table.concat(vim.tbl_map(function(b)
      local n = b.n and (ordinal_name(b.n) .. " ") or ""
      return n .. DAY_NAMES[b.wd] .. "요일"
    end, r.byday), ",")
  end
  if r.byyearday then
    parts[#parts + 1] = "연중 " .. table.concat(vim.tbl_map(ordinal_name, r.byyearday), ", ") .. " 날"
  end
  if r.byweekno then
    parts[#parts + 1] = "연중 " .. table.concat(vim.tbl_map(ordinal_name, r.byweekno), ", ") .. " 주"
  end
  if r.bysetpos then
    parts[#parts + 1] = "중 " .. table.concat(vim.tbl_map(ordinal_name, r.bysetpos), ", ")
  end
  if r.count then
    parts[#parts + 1] = "(" .. r.count .. "회)"
  end
  if r.until_ then
    parts[#parts + 1] = "(" .. date.format(r.until_.jdn) .. "까지)"
  end
  return table.concat(parts, " ")
end

return M
