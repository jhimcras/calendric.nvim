-- Virtual cursor state { date = "YYYY-MM-DD", slot = nil|minutes, event_idx = nil|n, lane = nil|n } and movement rules
-- lane: in the all-day area, the all-day row number (week/day views); in a time slot, the overlap lane number (day view only) (nil = 1)
local date = require("calendric.date")

local M = {}

function M.new(d)
  return { date = type(d) == "number" and date.format(d) or d or date.format(date.today()) }
end

function M.jdn(c)
  return date.parse_iso(c.date)
end

-- While weekends are hidden, move a weekend date to the next Monday
local function snap(j, opts)
  if opts.hide_weekend and opts.view ~= "day" and date.is_weekend(j) then
    local monday = j + (date.weekday(j) == 6 and 2 or 1)
    return monday <= date.MAX_JDN and monday or monday - 3
  end
  return j
end

--- While weekends are hidden, move the cursor to the next Monday if it is on a weekend.
--- Remember the date before moving, and when weekends become visible again (weekends shown, day view), restore the
--- original date if the cursor has not moved (keeps the date across view switches).
function M.snap(c, opts)
  local u = c.unsnap
  if u and c.date == u.to and snap(date.parse_iso(u.from), opts) == date.parse_iso(u.from) then
    c.date, c.unsnap = u.from, nil
    return
  end
  local d = date.format(snap(M.jdn(c), opts))
  if d ~= c.date then
    c.unsnap = { from = c.date, to = d }
    c.date = d
  end
end

local function step(j, n, opts)
  j = j + n
  if opts.hide_weekend and opts.view ~= "day" then
    while date.is_weekend(j) do
      j = j + n
    end
  end
  return j
end

--- opts: { week_start = 0|1, hide_weekend = bool, view = "month"|"week"|"day",
---          slot_minutes, first_slot, last_slot (week/day views: j/k slot movement range, minutes),
---          nav = { allday_rows, lanes(jdn, slot) } (week/day views: all-day row count / overlap lane count of a slot from the last render) }
--- In the week/day views j/k move between time slots (slot=nil: all-day area). Other movements keep slot.
--- In the week/day views (nav), j/k step through all-day events one row at a time before entering the slots. In the day view h/l step through overlap lanes before going to the previous/next day.
--- dir: left right up down top bottom week_start week_end next_month prev_month next_year prev_year today
function M.move(c, dir, opts)
  opts = opts or {}
  local j = M.jdn(c)
  local ws = opts.week_start or 1
  local grid = opts.view == "week" or opts.view == "day"
  local slot = grid and c.slot or nil
  local nav = grid and opts.nav or nil
  local lanes = opts.view == "day" and nav -- overlap lane movement in time slots (day view only)
  local lane = nav and (slot == nil or lanes) and c.lane or nil
  if grid and (dir == "up" or dir == "down") then
    local sm, first, last = opts.slot_minutes or 60, opts.first_slot or 0, opts.last_slot or 1440
    local rows = nav and nav.allday_rows or 1
    local row = slot == nil and (lane or 1) or nil -- row in the all-day area
    if dir == "down" then
      if row and row < rows then
        lane = row + 1
      else
        lane = slot ~= nil and lane or nil -- keep the lane between slots (the renderer clamps it to the range)
        slot = slot == nil and first or math.min(slot + sm, math.max(last, slot))
      end
    elseif row then
      lane = row > 1 and row - 1 or nil
    elseif slot - sm >= first then
      slot = slot - sm
    else
      slot, lane = nil, rows > 1 and rows or nil -- to the last row of the all-day area
    end
  elseif lanes and slot ~= nil and dir == "left" and (lane or 1) > 1 then
    lane = lane - 1
  elseif lanes and slot ~= nil and dir == "right" and (lane or 1) < nav.lanes(j, slot) then
    lane = (lane or 1) + 1
  elseif dir == "top" or dir == "bottom" then
    lane = nil
    -- Week/day views: top (all-day area) / bottom (last time slot). No movement in the month view
    if grid then
      if dir == "top" then
        slot = nil
      else
        slot = opts.last_slot or slot
      end
    end
  elseif dir == "left" then
    j = step(j, -1, opts)
    if lanes and slot ~= nil then
      lane = math.huge -- rightmost lane of the previous day (the renderer clamps it to the range)
    end
  elseif dir == "right" then
    j = step(j, 1, opts)
    if slot ~= nil then
      lane = nil
    end
  elseif dir == "up" then
    j = j - 7
  elseif dir == "down" then
    j = j + 7
  elseif dir == "week_start" then
    j = date.week_start(j, ws)
    j = snap(j, opts)
  elseif dir == "week_end" then
    j = date.week_end(j, ws)
    if opts.hide_weekend and opts.view ~= "day" then
      while date.is_weekend(j) do
        j = j - 1
      end
    end
  elseif dir == "next_month" then
    j = snap(date.add_months(j, 1), opts)
  elseif dir == "prev_month" then
    j = snap(date.add_months(j, -1), opts)
  elseif dir == "next_year" then
    j = snap(date.add_years(j, 1), opts)
  elseif dir == "prev_year" then
    j = snap(date.add_years(j, -1), opts)
  elseif dir == "today" then
    j = snap(date.today(), opts)
  else
    error("unknown cursor move: " .. tostring(dir))
  end
  if j < date.MIN_JDN or j > date.MAX_JDN then
    return c
  end
  c.date, c.slot, c.event_idx, c.unsnap, c.lane = date.format(j), slot, nil, nil, lane ~= 1 and lane or nil
  return c
end

--- Move to the given date. If weekends are hidden and the date is a weekend, returns "day" (switch to the day view needed).
function M.goto_date(c, d, opts)
  opts = opts or {}
  local j = type(d) == "number" and d or date.parse_iso(d)
  c.date, c.slot, c.event_idx, c.unsnap, c.lane = date.format(j), nil, nil, nil, nil
  if opts.hide_weekend and opts.view ~= "day" and date.is_weekend(j) then
    return "day"
  end
end

return M
