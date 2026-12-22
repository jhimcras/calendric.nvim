-- Event search (§4.4): match title/location/description/tags with a vim regex (respects 'ignorecase'/'smartcase')
local date = require("calendric.date")
local recur = require("calendric.recur")

local M = {}

-- Whether the pattern has an uppercase letter outside a `\x` escape (Unicode-aware, like vim's 'smartcase')
local function has_upper(pattern)
  local p = vim.fn.substitute(pattern, [[\\.]], "", "g")
  return vim.fn.tolower(p) ~= p
end

--- Pattern -> match(text) -> boolean, ignore-case flag in effect. Falls back to substring search if the vim regex is invalid.
function M.compile(pattern)
  local ic = vim.o.ignorecase and not (vim.o.smartcase and has_upper(pattern))
  local ok, re = pcall(vim.regex, (ic and "\\c" or "\\C") .. pattern)
  if ok then
    return function(text)
      return re:match_str(text) ~= nil
    end, ic
  end
  local needle = ic and pattern:lower() or pattern
  return function(text)
    return (ic and text:lower() or text):find(needle, 1, true) ~= nil
  end, ic
end

--- Whether any of the event's title/location/description/tags matches
function M.matches(match, ev)
  if match(ev.title or "") or (type(ev.location) == "string" and match(ev.location)) or (ev.desc and match(ev.desc)) then
    return true
  end
  for _, t in ipairs(ev.tags or {}) do
    if match(t) then
      return true
    end
  end
  return false
end

--- Days past `after` (JDN) that must be expanded to cover every occurrence that can still be the next (dir=1)/previous (dir=-1) one | nil if none.
--- Backward: down to the start date. Forward: up to the last occurrence of a finite recurrence; an endless one repeats with the
--- 400-year calendar cycle (146097 days per INTERVAL period unit), so a cycle past the start date/last EXDATE holds an occurrence if any exists.
--- One day of slack on each side since the time zone difference can shift a date a day.
local function reach(ev, after, dir)
  local r, d0 = recur.parse(ev.rrule or ""), date.parse_iso(ev.start or "")
  if not (r and d0) then
    return nil
  end
  local w
  if dir < 0 then
    w = after - d0 + 2
  elseif r.until_ then
    w = r.until_.jdn - after + 2
  elseif r.count then
    local last = recur.last(ev)
    w = last and last - after + 2
  else
    local base = math.max(after, d0)
    for _, x in ipairs(ev.exdate or {}) do
      base = math.max(base, date.parse_iso(x:sub(1, 10)) or base)
    end
    w = base - after + 146097 * r.interval + 2
  end
  return w and w > 0 and w or nil
end

--- Day actually shown for the next (dir=1)/previous (dir=-1) occurrence of a recurring event after `after` (JDN) (honors weekend/holiday skipping).
--- For a multi-day occurrence, the first shown day. Dates use the display time zone like the month view (model:span).
--- Original dates are expanded with one day of slack since the time zone difference can shift them a day. nil if none.
--- Expands the nearest range first and widens only when nothing is found (occurrences of a narrow range equal the near end of a wide range's list),
--- up to the range that can still hold an occurrence (reach).
local function nearest_shown(model, ev, after, dir, initial_window)
  local w, limit = initial_window or 128, nil
  while true do
    local list = dir > 0 and recur.expand(ev, after, after + w) or recur.expand(ev, after - w, after)
    local n = #list
    for i = 1, n do
      local o = list[dir > 0 and i or n + 1 - i]
      local j, e = model:span({ start = o.start, ["end"] = o["end"], tz = ev.tz })
      if not j then
        return nil -- past 9999-12-31
      end
      if (dir > 0 and j > after) or (dir < 0 and j < after) then
        for d = j, e do
          if not model:_skips(ev, d) then
            if dir > 0 or d < after then
              return d
            end
            break
          end
        end
      end
    end
    limit = limit or reach(ev, after, dir)
    if not limit or w >= limit then
      return nil
    end
    w = math.min(w * 4, limit)
  end
end

--- First day an event is shown (JDN). For recurring events, the first occurrence that is not excluded or skipped (nil if none)
function M.first_day(model, ev)
  if not ev.rrule then
    return model:first_day(ev)
  end
  local d0 = model:span(ev)
  return d0 and nearest_shown(model, ev, d0 - 1, 1, 4)
end

--- Matching events from all year files of visible calendars + recurring masters (sorted by date). A recurring event counts once (its master).
--- Returns matches (list of ev), match, errors, first shown day by event
function M.find(store, model, pattern)
  local match = M.compile(pattern)
  -- A plain ASCII word pattern matches a decoded string only if it also matches the raw JSON text (these characters are
  -- never escaped, unless as \uXXXX), so year files without a hit need not be decoded (fast first search over many years)
  local keep
  if pattern:find("^[A-Za-z0-9 _-]+$") then
    keep = function(raw)
      return raw:find("\\u", 1, true) ~= nil or match(raw)
    end
  end
  local all, errs = store:all_events(keep)
  local out = {}
  for _, ev in ipairs(all) do
    if store:is_visible(ev.calendar) and M.matches(match, ev) then
      out[#out + 1] = ev
    end
  end
  local first = {}
  for _, ev in ipairs(out) do
    first[ev] = M.first_day(model, ev)
  end
  table.sort(out, function(a, b)
    local ja, jb = first[a], first[b]
    if ja ~= jb then
      return (ja or 0) < (jb or 0)
    end
    return a.id < b.id
  end)
  return out, match, errs, first
end

--- Next (dir=1)/previous (dir=-1) matching date from `from` (JDN). Wraps around to the other end when there are no more
--- (when wrapping, recurring events use their first/last valid occurrence, and backward wrap of an endless recurrence uses its start date). nil if nothing matches.
function M.step(model, matches, from, dir)
  local best
  local function consider(j)
    if j and (not best or (dir > 0 and j < best) or (dir < 0 and j > best)) then
      best = j
    end
  end
  for _, ev in ipairs(matches) do
    if ev.rrule then
      consider(nearest_shown(model, ev, from, dir))
    else
      local j = model:first_day(ev)
      consider(j and ((dir > 0 and j > from) or (dir < 0 and j < from)) and j or nil)
    end
  end
  if best then
    return best
  end
  for _, ev in ipairs(matches) do
    if ev.rrule then
      local d0 = model:span(ev)
      local last = dir < 0 and d0 and recur.last(ev) -- original date: may be a day later in the display time zone
      if dir > 0 then
        consider(M.first_day(model, ev))
      elseif last then
        consider(nearest_shown(model, ev, last + 2, -1))
      else -- endless recurrence: its start date (a finite one without occurrences has no date)
        local r = recur.parse(ev.rrule)
        consider(d0 and r and not (r.count or r.until_) and d0)
      end
    else
      consider(model:first_day(ev))
    end
  end
  return best
end

return M
