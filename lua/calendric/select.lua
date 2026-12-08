-- Selection computation. Region r = { mode = "char"|"line"|"block", date, slot (start point), to = { date, slot } (other end) }.
-- If r is omitted, visual mode (s.vis); if to is omitted, the virtual cursor.
local date = require("calendric.date")

local M = {}

local DAY = 1440

local function hidden(s, j)
  return require("calendric.config").options.hide_weekend and s.view ~= "day" and date.is_weekend(j)
end

-- Month view: whole days
local function month_days(s, mode, d1, d2, aj, cj)
  local ws = require("calendric.config").options.week_start
  local out = {}
  if mode == "block" then
    local ca, cc = aj - date.week_start(aj, ws), cj - date.week_start(cj, ws)
    for wk = date.week_start(d1, ws), date.week_start(d2, ws), 7 do
      for j = wk + math.min(ca, cc), wk + math.max(ca, cc) do
        out[#out + 1] = not hidden(s, j) and j or nil
      end
    end
    return out
  end
  if mode == "line" then
    d1, d2 = date.week_start(d1, ws), date.week_end(d2, ws)
    while hidden(s, d1) do
      d1 = d1 + 1
    end
    while hidden(s, d2) do
      d2 = d2 - 1
    end
  end
  for j = d1, d2 do
    out[#out + 1] = j
  end
  return out
end

--- Selection: { [jdn] = { allday = whether the all-day cell is included, t1, t2 = time range (minutes, [t1, t2)) | nil } }
--- The month view selects whole days. The week/day views select by time slot:
---   char: continuous time from the start point to the cursor. If the ends are on different days, an end in the all-day cell means that whole day
---         (if both ends are in the all-day cell, only the all-day cells).
---   line: the same slot rows on all visible days. block: the same slot rows between the two dates.
function M.cover(s, r)
  r = r or s.vis
  local to = r.to or s.cursor
  local aj, cj = date.parse_iso(r.date), date.parse_iso(to.date)
  local d1, d2 = math.min(aj, cj), math.max(aj, cj)
  local out = {}
  if s.view == "month" then
    for _, j in ipairs(month_days(s, r.mode, d1, d2, aj, cj)) do
      out[j] = { allday = true, t1 = 0, t2 = DAY }
    end
    return out
  end
  local opts = require("calendric.config").options
  local sm, mode = s.slot_minutes or opts.slot_minutes, r.mode
  local pa, pc = r.slot or -1, to.slot or -1 -- the all-day cell is above the first slot
  local lo, hi = math.min(pa, pc), math.max(pa, pc)
  if mode == "char" and d1 ~= d2 and hi >= 0 then
    local p1, p2 = aj < cj and pa or pc, aj < cj and pc or pa
    for j = d1, d2 do
      out[j] = { allday = true, t1 = 0, t2 = DAY }
    end
    if p1 >= 0 then
      out[d1] = { allday = false, t1 = p1, t2 = DAY }
    end
    if p2 >= 0 then
      out[d2] = { allday = false, t1 = 0, t2 = math.min(p2 + sm, DAY) }
    end
    return out
  end
  if mode == "line" and s.view == "week" then
    d1, d2 = date.week_start(d1, opts.week_start), date.week_end(d2, opts.week_start)
  end
  for j = d1, d2 do
    if mode == "char" or not hidden(s, j) then
      out[j] = { allday = lo < 0, t1 = hi >= 0 and math.max(lo, 0) or nil, t2 = hi >= 0 and math.min(hi + sm, DAY) or nil }
    end
  end
  return out
end

local function sorted_days(cover)
  local days = vim.tbl_keys(cover)
  table.sort(days)
  return days
end

--- Start position of the region (paste anchor): { jdn, slot = start time (minutes)|nil, week = whether to paste by week }
function M.origin(s, r)
  local cover = M.cover(s, r)
  local j = sorted_days(cover)[1]
  local c = cover[j]
  return { jdn = j, slot = not c.allday and c.t1 or nil, week = r.mode == "line" and s.view ~= "day" }
end

local function stamp(j, m)
  m = math.min(m, DAY - 1) -- clamp 24:00 to 23:59 so it does not roll over to the next day
  return string.format("%sT%02d:%02d", date.format(j), math.floor(m / 60), m % 60)
end

--- List of new-event { start, end, all_day } for each contiguous span of the selection
function M.pieces(cover)
  local runs = {}
  for _, j in ipairs(sorted_days(cover)) do
    local c, last = cover[j], runs[#runs]
    local p = last and last.e == j - 1 and cover[j - 1]
    if p and ((not p.t1 and not c.t1) or (p.t2 == DAY and c.t1 == 0)) then
      last.e = j
    else
      runs[#runs + 1] = { s = j, e = j }
    end
  end
  return vim.tbl_map(function(r)
    local a, b = cover[r.s], cover[r.e]
    if a.allday and b.allday and (not b.t1 or b.t2 == DAY) then
      return { start = date.format(r.s), ["end"] = date.format(r.e), all_day = true }
    end
    return { start = stamp(r.s, a.t1), ["end"] = stamp(r.e, b.t2), all_day = false }
  end, runs)
end

local function minutes(hhmm)
  return hhmm:sub(1, 2) * 60 + hhmm:sub(4, 5)
end

-- (overlaps, fully contained) of the event's part on day j against that day's selection c
local function match_day(info, j, c)
  if c.allday and (info.e > info.s or not info.time) then
    return true, true -- event shown in the all-day area
  end
  if not (info.time and c.t1) then
    return false, false
  end
  local a = j == info.s and minutes(info.time) or 0
  local b = j == info.e and minutes(info.time2 or info.time) or DAY
  b = math.max(b, a + 1)
  return a < c.t2 and b > c.t1, a >= c.t1 and b <= c.t2
end

--- Events in the selection (by visible date, sorted by date). inside = true: only fully contained events; otherwise all overlapping events
function M.events(s, inside, r)
  local cover = M.cover(s, r)
  local days = sorted_days(cover)
  require("calendric.render").ensure_years(s, days[1], days[#days]) -- the selection may extend off screen
  local seen, out = {}, {}
  local function contained(ev, info)
    for d = info.s, info.e do
      -- Days that are not shown (exception dates, skipped weekends, etc.) are ignored
      if vim.tbl_contains(s.model:events_on(d), ev) and not (cover[d] and select(2, match_day(info, d, cover[d]))) then
        return false
      end
    end
    return true
  end
  for _, j in ipairs(days) do
    for _, ev in ipairs(hidden(s, j) and {} or s.model:events_on(j)) do
      local info = s.model.info[ev.id]
      if not seen[ev.id] and match_day(info, j, cover[j]) then
        seen[ev.id] = true
        if not inside or contained(ev, info) then
          out[#out + 1] = ev
        end
      end
    end
  end
  return out
end

return M
