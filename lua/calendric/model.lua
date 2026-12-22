-- Event index. by_day[jdn] = { ev, ... } (span events are registered on every date they cover)
local date = require("calendric.date")
local recur = require("calendric.recur")
local floor = math.floor

local Model = {}
Model.__index = Model

local M = {}

--- opts.display_tz: convert timed events to this time zone to determine their dates (nil = no conversion)
--- opts.visible: function(ev) -> boolean. Used to exclude hidden calendars
--- opts.holiday_calendars: list of calendar names treated as holidays (for skip_weekend = "weekend+holiday")
function M.new(opts)
  opts = opts or {}
  local hcals = {}
  for _, c in ipairs(opts.holiday_calendars or {}) do
    hcals[c] = true
  end
  return setmetatable({
    hcals = hcals, -- set of holiday calendar names
    hdays = {}, -- jdn -> number of holiday events covering that day
    hsens = {}, -- ids of holiday-sensitive ("weekend+holiday") events
    events = {}, -- id -> ev (recurring events are expanded occurrences: id = "masterid@originalstartdate", _occ = master id, _orig = original start date)
    masters = {}, -- id -> recurring master (only occurrences go into by_day)
    occs = {}, -- master id -> { occurrence id = true }
    exp_months = {}, -- months whose occurrences have been expanded (year*12+month-1)
    info = {}, -- id -> { s = jdn, e = jdn, time = "HH:MM"|nil, time2 = end time, ds/de = start/end in the display time zone }
    by_day = {},
    cache = {}, -- week_key -> week layout
    display_tz = opts.display_tz,
    visible = opts.visible,
  }, Model)
end

-- Whether the event is hidden on the date: skip_weekend = true (weekends) | "weekend+holiday" (weekends and holidays)
function Model:_skips(ev, d)
  local sk = ev.skip_weekend
  if not sk then
    return false
  end
  return date.is_weekend(d) or (sk == "weekend+holiday" and not self.hcals[ev.calendar] and self.hdays[d] ~= nil)
end

-- If holiday calendar events were added/removed in [s, e], update the holiday dates and re-place the overlapping holiday-sensitive events
function Model:_holiday_changed(s, e, delta)
  for d = s, e do
    local n = (self.hdays[d] or 0) + delta
    self.hdays[d] = n > 0 and n or nil
  end
  local redo = {}
  for id in pairs(self.hsens) do
    local info = self.info[id]
    if info and info.s <= e and info.e >= s then
      redo[#redo + 1] = self.events[id]
    end
  end
  for _, ev in ipairs(redo) do
    self:remove(ev.id)
    self:add(ev)
  end
end

local tz_warned = {} -- "id tz" already reported because the time zone could not be resolved (report only once)

-- Event's (start JDN, end JDN, start time, end time, start, end in the display time zone)
function Model:span(ev)
  local s, e = ev.start, ev["end"] or ev.start
  if self.display_tz and ev.tz and ev.tz ~= self.display_tz and s:find("T", 1, true) then
    local tz = require("calendric.tz")
    local cs, err = tz.convert(s, ev.tz, self.display_tz)
    local key = tostring(ev.id) .. " " .. ev.tz
    if not cs and ev.id and not tz_warned[key] then
      tz_warned[key] = true
      vim.notify(
        string.format("calendric: %s; showing event %q (%s) without conversion", err, tostring(ev.title), ev.id),
        vim.log.levels.WARN
      )
    end
    s = cs or s
    e = e:find("T", 1, true) and tz.convert(e, ev.tz, self.display_tz) or e
  end
  local sj = date.parse_iso(s)
  local ej = date.parse_iso(e) or sj
  if sj and ej < sj then
    ej = sj
  end
  local time, time2 = s:match("T(%d%d:%d%d)"), e:match("T(%d%d:%d%d)")
  -- The end is exclusive: a timed event ending at 00:00 ends at 24:00 of the previous day
  if time and time2 == "00:00" and ej > sj then
    ej, time2 = ej - 1, "24:00"
  end
  return sj, ej, time, time2, s, e
end

--- First day the event is shown (honoring exception dates and weekend skipping). The start date if it is never shown
function Model:first_day(ev)
  local s, e = self:span(ev)
  if not s then
    return nil
  end
  local ex = {}
  for _, x in ipairs(ev.exdate or {}) do
    ex[x:sub(1, 10)] = true
  end
  for d = s, e do
    if not self:_skips(ev, d) and not ex[date.format(d)] then
      return d
    end
  end
  return s
end

local function before(a, b, info)
  local ta, tb = info[a.id].time, info[b.id].time
  if (ta ~= nil) ~= (tb ~= nil) then
    return ta ~= nil -- timed events first
  end
  if ta ~= tb then
    return ta < tb
  end
  if a.title ~= b.title then
    return a.title < b.title
  end
  return a.id < b.id
end

--- Add an event (replacing one with the same id). Returns the updated range (s, e) in JDN, or nil, err if the date is invalid
function Model:add(ev)
  if ev.rrule and not ev._occ then
    return self:add_master(ev)
  end
  local s, e, time, time2, ds, de = self:span(ev)
  if not s then
    return nil, "invalid start date: " .. tostring(ev.start)
  end
  if self.events[ev.id] or self.masters[ev.id] then
    self:remove(ev.id)
  end
  self.events[ev.id] = ev
  self.info[ev.id] = { s = s, e = e, time = time, time2 = time2, ds = ds, de = de }
  if ev.skip_weekend == "weekend+holiday" and not self.hcals[ev.calendar] then
    self.hsens[ev.id] = true
  end
  self:_invalidate(s, e)
  local ex = {}
  if not ev._occ then -- exdate of a recurring occurrence is for expansion (a copy of the master), so skip it
    for _, x in ipairs(ev.exdate or {}) do
      ex[x:sub(1, 10)] = true
    end
  end
  local has_ex = next(ex) ~= nil
  local info, infos, by_day = self.info[ev.id], self.info, self.by_day
  local filter = has_ex or ev.skip_weekend
  for d = s, e do
    if not (filter and (self:_skips(ev, d) or (has_ex and ex[date.format(d)]))) then
      info.fs, info.fe = info.fs or d, d -- first/last day actually shown (for deciding the start/end accent)
      local list = by_day[d]
      if not list then
        list = {}
        by_day[d] = list
      end
      local n = #list
      if n == 0 or not before(ev, list[n], infos) then
        list[n + 1] = ev
      else
        local i = n
        while i > 1 and before(ev, list[i - 1], infos) do
          i = i - 1
        end
        table.insert(list, i, ev)
      end
    end
  end
  if self.hcals[ev.calendar] then
    self:_holiday_changed(s, e, 1)
  end
  return s, e
end

-- Expand and add a master's occurrences over the month key (= year*12+month-1) range (with one day of slack on each side for display time zone differences).
-- On the day overlapping an adjacent month, occurrences that already exist are skipped.
function Model:_expand(m, key)
  local occs = self.occs[m.id] or {}
  self.occs[m.id] = occs
  local y, mo = floor(key / 12), key % 12 + 1
  local from, to = date.ymd(y, mo, 1) - 1, date.ymd(y, mo, date.days_in_month(y, mo)) + 1
  for _, o in ipairs(recur.expand(m, from, to)) do
    local id = m.id .. "@" .. o.start:sub(1, 10)
    if not occs[id] then
      local occ = {}
      for k, v in pairs(m) do
        occ[k] = v
      end
      occ._orig = o.start:sub(1, 10)
      occ._occ, occ.id, occ.start, occ["end"] = m.id, id, o.start, o["end"]
      if self:add(occ) then
        occs[id] = true
      end
    end
  end
end

--- Add a recurring master (replacing the same id). Creates occurrences for months already expanded.
function Model:add_master(m)
  local rule, err = recur.parse(m.rrule)
  if not rule then
    vim.notify(string.format("calendric: skipping %q (%s): %s", m.title, m.id, err), vim.log.levels.WARN)
    return nil, err
  end
  self:remove(m.id)
  self.masters[m.id] = m
  for key in pairs(self.exp_months) do
    self:_expand(m, key)
  end
  return true
end

--- Expand occurrences of all masters for the months touched by the date range [j1, j2] (once per month)
function Model:expand_range(j1, j2)
  local y1, m1 = date.to_ymd(j1)
  local y2, m2 = date.to_ymd(j2)
  for key = y1 * 12 + m1 - 1, y2 * 12 + m2 - 1 do
    if not self.exp_months[key] then
      self.exp_months[key] = true
      for _, m in pairs(self.masters) do
        self:_expand(m, key)
      end
    end
  end
end

--- Expand occurrences for the whole year y
function Model:expand(y)
  self:expand_range(date.ymd(y, 1, 1), date.ymd(y, 12, 31))
end

--- Master or regular event (the stored unit, not an occurrence)
function Model:get(id)
  return self.masters[id] or self.events[id]
end

--- Clear everything (reload)
function Model:clear()
  self.events, self.masters, self.occs, self.exp_months, self.info, self.by_day, self.cache = {}, {}, {}, {}, {}, {}, {}
  self.hdays, self.hsens = {}, {}
end

--- Delete by id (with its occurrences if it is a recurring master). Returns the updated range (s, e), or nil if missing
function Model:remove(id)
  if self.masters[id] then
    self.masters[id] = nil
    for oid in pairs(self.occs[id] or {}) do
      self:remove(oid)
    end
    self.occs[id] = nil
    return true
  end
  local info = self.info[id]
  if not info then
    return nil
  end
  for d = info.s, info.e do
    local list = self.by_day[d]
    if list then
      for i, x in ipairs(list) do
        if x.id == id then
          table.remove(list, i)
          break
        end
      end
      if #list == 0 then
        self.by_day[d] = nil
      end
    end
  end
  local ev = self.events[id]
  self.events[id], self.info[id], self.hsens[id] = nil, nil, nil
  self:_invalidate(info.s, info.e)
  if ev and self.hcals[ev.calendar] then
    self:_holiday_changed(info.s, info.e, -1)
  end
  return info.s, info.e
end

-- Invalidate only the layout cache of the affected weeks (±7 days: includes weekend counts attached to the previous week's Friday)
function Model:_invalidate(s, e)
  if next(self.cache) == nil then
    return -- an empty cache (initial load) has nothing to clear
  end
  local cache = self.cache
  for d = s - 7, e + 7 do
    for k = 0, 3 do
      local key = d * 4 + k
      -- Only clear existing keys: assigning nil to a missing key creates a dead hash slot in LuaJIT and bloats the table (slow bulk loads)
      if cache[key] ~= nil then
        cache[key] = nil
      end
    end
  end
end

--- (Visible) events on the date
function Model:events_on(jdn)
  local list = self.by_day[jdn]
  if not list then
    return {}
  end
  if not self.visible then
    return list
  end
  local out = {}
  for _, ev in ipairs(list) do
    if self.visible(ev) then
      out[#out + 1] = ev
    end
  end
  return out
end

local function span_before(a, b, info)
  local ia, ib = info[a.id], info[b.id]
  if ia.s ~= ib.s then
    return ia.s < ib.s
  end
  if ia.e ~= ib.e then
    return ia.e > ib.e -- longer first
  end
  return a.id < b.id
end

--- Lane assignment for one week (starting at JDN wk). Cached per week.
--- allday_only: only all-day/span events (the all-day area of the week/day views)
--- Returns { cols = {weekday offsets...}, items = {...}, weekend = { [column] = n } }
---   item: { ev, c1, c2 (column range), lane (1-based), span, left (continues from the previous column), right (continues into the next column) }
--- Spans (2+ days) are assigned greedily first, ascending by start date and descending by length; single-day events go in the lanes below.
--- With hide_weekend there are no Sat/Sun columns, and events only on the weekend are dropped from items and counted in the Friday column's weekend tally.
function Model:week(wk, hide_weekend, allday_only)
  local key = wk * 4 + (hide_weekend and 1 or 0) + (allday_only and 2 or 0)
  local w = self.cache[key]
  if w then
    return w
  end
  local cols = {}
  for off = 0, 6 do
    if not (hide_weekend and date.is_weekend(wk + off)) then
      cols[#cols + 1] = off
    end
  end
  local spans, singles, by_id = {}, {}, {}
  for ci, off in ipairs(cols) do
    for _, ev in ipairs(self:events_on(wk + off)) do
      local info = self.info[ev.id]
      if allday_only and info.time and info.e == info.s then
        -- Single-day timed events drawn in the time slots are excluded from the all-day area
      elseif info.e > info.s then
        local it = by_id[ev.id]
        if it and it.c2 == ci - 1 then
          it.c2 = ci
        else
          -- Events that skip weekends are split into separate pieces
          it = { ev = ev, c1 = ci, c2 = ci, span = true }
          by_id[ev.id] = it
          spans[#spans + 1] = it
        end
      else
        singles[#singles + 1] = { ev = ev, c1 = ci, c2 = ci, n = #singles }
      end
    end
  end
  table.sort(spans, function(a, b)
    return span_before(a.ev, b.ev, self.info)
  end)
  local items, busy = {}, {}
  local low = {} -- column -> lowest lane that may be free there (every lane below it is busy in that column)
  local function place(it)
    local l = 1
    for c = it.c1, it.c2 do
      l = math.max(l, low[c] or 1)
    end
    while true do
      busy[l] = busy[l] or {}
      local free = true
      for c = it.c1, it.c2 do
        if busy[l][c] then
          free = false
          break
        end
      end
      if free then
        for c = it.c1, it.c2 do
          busy[l][c] = true
          if (low[c] or 1) == l then
            local n = l + 1
            while busy[n] and busy[n][c] do
              n = n + 1
            end
            low[c] = n
          end
        end
        it.lane = l
        items[#items + 1] = it
        return
      end
      l = l + 1
    end
  end
  for _, it in ipairs(spans) do
    local info = self.info[it.ev.id]
    it.left = (info.fs or info.s) < wk + cols[it.c1]
    it.right = (info.fe or info.e) > wk + cols[it.c2]
    place(it)
  end
  -- Within the same cell, events without a time come first and timed events below them (stable sort)
  table.sort(singles, function(a, b)
    local ta, tb = self.info[a.ev.id].time ~= nil, self.info[b.ev.id].time ~= nil
    if ta ~= tb then
      return tb
    end
    return a.n < b.n
  end)
  -- Timed events overlapping on the same day get the overlap mark (to tell them apart in the month view)
  local function range(it)
    local info = self.info[it.ev.id]
    local t1 = tonumber(info.time:sub(1, 2)) * 60 + tonumber(info.time:sub(4, 5))
    local t2 = info.time2 and (tonumber(info.time2:sub(1, 2)) * 60 + tonumber(info.time2:sub(4, 5))) or t1
    return t1, math.max(t2, t1 + 1)
  end
  -- Timed events overlapping on the same day are grouped into one item (parts) and split horizontally
  local bycol = {}
  for _, it in ipairs(singles) do
    if self.info[it.ev.id].time then
      bycol[it.c1] = bycol[it.c1] or {}
      table.insert(bycol[it.c1], it)
    end
  end
  local drop = {}
  for _, list in pairs(bycol) do
    table.sort(list, function(x, y)
      local x1, y1 = range(x), range(y)
      return x1 ~= y1 and x1 < y1 or x.n < y.n
    end)
    local head, hend
    for _, it in ipairs(list) do
      local t1, t2 = range(it)
      if head and t1 < hend then
        head.parts[#head.parts + 1] = it.ev
        hend = math.max(hend, t2)
        drop[it] = true
      else
        head, hend = it, t2
        it.parts = { it.ev }
      end
    end
    for _, it in ipairs(list) do
      if it.parts and #it.parts == 1 then
        it.parts = nil
      end
    end
  end
  local kept = {}
  for _, it in ipairs(singles) do
    if not drop[it] then
      kept[#kept + 1] = it
    end
  end
  singles = kept
  for _, it in ipairs(singles) do
    place(it)
  end
  local weekend = {}
  if hide_weekend then
    for ci, off in ipairs(cols) do
      local fri = wk + off
      if date.weekday(fri) == 5 then
        local n, seen = 0, {}
        for d = fri + 1, fri + 2 do
          for _, ev in ipairs(self:events_on(d)) do
            local info = self.info[ev.id]
            if not seen[ev.id] and info.s > fri and info.e <= fri + 2 then
              seen[ev.id] = true
              n = n + 1
            end
          end
        end
        if n > 0 then
          weekend[ci] = n
        end
      end
    end
  end
  w = { cols = cols, items = items, weekend = weekend }
  self.cache[key] = w
  return w
end

--- Display result when only avail lanes exist. The last lane (avail) becomes `+N` in columns with overflowing events.
--- Returns shown (list of items to show), more[column] = N
--- If a span in the last lane passes through an overflowing column, the whole span is hidden and those columns count it in `+N` too.
function M.clip(w, avail)
  local shown, more = {}, {}
  if avail < 1 then
    return shown, more
  end
  local over, hidden = {}, {}
  for _, it in ipairs(w.items) do
    if it.lane > avail then
      for c = it.c1, it.c2 do
        over[c] = true
      end
    end
  end
  local changed = true
  while changed do
    changed = false
    for _, it in ipairs(w.items) do
      if it.lane == avail and not hidden[it] then
        for c = it.c1, it.c2 do
          if over[c] then
            hidden[it] = true
            break
          end
        end
        if hidden[it] then
          for c = it.c1, it.c2 do
            if not over[c] then
              over[c], changed = true, true
            end
          end
        end
      end
    end
  end
  for _, it in ipairs(w.items) do
    if it.lane > avail or hidden[it] then
      for c = it.c1, it.c2 do
        more[c] = (more[c] or 0) + (it.parts and #it.parts or 1)
      end
    else
      shown[#shown + 1] = it
    end
  end
  return shown, more
end

return M
