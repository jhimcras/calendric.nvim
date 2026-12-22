-- Functions targeted by keymaps. They operate on the current session (require("calendric").session).
local date = require("calendric.date")
local oneline = require("calendric.view.layout").oneline

local M = {}

local function session()
  return require("calendric").session
end

-- Options passed to cursor movement/snap (including the view and slot range)
local function cursor_opts(s)
  local o = require("calendric.config").options
  return {
    week_start = o.week_start,
    hide_weekend = o.hide_weekend,
    view = s.view,
    slot_minutes = s.slot_minutes or o.slot_minutes,
    first_slot = s.range and s.range.first,
    last_slot = s.range and s.range.last,
  }
end

-- Months moved by ]m [m ]y [y
local MONTH_STEPS = { next_month = 1, prev_month = -1, next_year = 12, prev_year = -12 }
local MIN_JDN, MAX_JDN = date.ymd(0, 1, 1), date.ymd(9999, 12, 31)

local function mover(dir)
  return function()
    local s = session()
    if not s then
      return
    end
    local render = require("calendric.render")
    if MONTH_STEPS[dir] then
      -- Month/year motions move count months/years at once from the original day (repeating one step would clamp 01-31 to 02-28 on the way)
      local cursor = require("calendric.cursor")
      local months = MONTH_STEPS[dir] * vim.v.count1
      local t = math.abs(months) <= 12 * 10000 and date.add_months(cursor.jdn(s.cursor), months) -- larger month counts break add_months
      if not (t and t >= MIN_JDN and t <= MAX_JDN) then
        return -- only dates representable as YYYY-MM-DD (years 0000-9999)
      end
      local o = cursor_opts(s)
      cursor.move(s.cursor, dir, o) -- slot/lane/selection handling of a month move
      s.cursor.date = date.format(t)
      cursor.snap(s.cursor, o) -- hidden weekend → next Monday, as in a single move
      s.cursor.unsnap = nil
      return render.refresh(s)
    end
    -- h/j/k/l repeat count times (2j = 2 weeks later, 3l = 3 days later). In the week/day views j/k move count slots
    local n = (dir == "left" or dir == "down" or dir == "up" or dir == "right") and vim.v.count1 or 1
    for i = 1, n do
      local o = cursor_opts(s)
      if s.view ~= "month" then
        o.nav = s.nav -- move by all-day row / (day view) overlap lane
        if i > 1 then
          render.refresh(s) -- the date may have changed, so rebuild the lane info
          o.nav = s.nav
        end
      end
      require("calendric.cursor").move(s.cursor, dir, o)
    end
    render.refresh(s)
  end
end

for _, dir in ipairs({ "left", "down", "up", "right", "top", "bottom", "week_start", "week_end", "next_month", "prev_month", "next_year", "prev_year", "today" }) do
  M[dir] = mover(dir)
end

-- today: center today on screen after moving
local move_today = M.today
M.today = function()
  move_today()
  local s = session()
  if s then
    require("calendric.render").center(s)
  end
end

-- Display column (0-based) in the buffer line at the mouse position (getmousepos format). nil outside the main window
local function mouse_col(s, pos)
  if not (pos and pos.winid == s.win and pos.line > 0) then
    return nil
  end
  local line = vim.api.nvim_buf_get_lines(s.buf, pos.line - 1, pos.line, false)[1] or ""
  -- column is a byte position (line length + 1 past the end of the line), so convert it to a display column
  return vim.fn.strdisplaywidth(line:sub(1, math.max(pos.column - 1, 0)))
end

-- Virtual scrolling (<C-e> <C-y> <C-f> <C-b>, mouse wheel). In the day view with a detail panel, the keys scroll the panel.
-- The mouse wheel (all views) scrolls the panel only when the pointer is over the detail panel columns, otherwise the calendar
local function scroller(lines, wheel)
  return function()
    local s = session()
    if not s then
      return
    end
    local render = require("calendric.render")
    local p = (s.view == "day" or wheel) and s.panel
    if p and wheel then
      local pos = vim.fn.getmousepos()
      if p.bottom then
        p = pos.winid == s.win and pos.line - 1 >= p.row0 and p
      else
        local col = mouse_col(s, pos)
        p = col and col >= p.col and p
      end
    end
    local n = type(lines) == "function" and lines(s, p) or lines
    if p then
      render.scroll_panel(s, n)
    else
      render.scroll(s, n)
    end
  end
end
local function page(s, p)
  return math.max(1, (p and p.rows or require("calendric.render").view_height(s)) - 2)
end
M.scroll_down = scroller(1)
M.scroll_up = scroller(-1)
M.wheel_down = scroller(3, true)
M.wheel_up = scroller(-3, true)
M.page_down = scroller(page)
M.page_up = scroller(function(s, p)
  return -page(s, p)
end)
M.scroll_cursor = function()
  local s = session()
  if s then
    require("calendric.render").scroll_cursor(s)
  end
end
M.scroll_cursor_top = function()
  local s = session()
  if s then
    require("calendric.render").scroll_cursor_top(s)
  end
end

-- ===== Event CRUD =====
local UNDO_MAX = 50

local function push_undo(s, ops)
  s.undo = s.undo or {}
  table.insert(s.undo, ops)
  s.redo = nil
  if #s.undo > UNDO_MAX then
    table.remove(s.undo, 1)
  end
end

local function err(msg)
  vim.notify("calendric: " .. tostring(msg), vim.log.levels.ERROR)
end

local function stamp()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

-- Apply one storage-unit operation to the store + model.
-- op: {"add", ev} | {"update", ev} | {"remove", id}. Returns: the undo operation | nil, err
-- rollback=true: undoing a failed multi-event operation. The content never changed, so updated keeps its original value
local function exec(s, op, rollback)
  local kind, x = op[1], op[2]
  local ok, e, inv
  if kind == "add" then
    ok, e = s.store:add(x, rollback)
    inv = { "remove", x.id }
  elseif kind == "update" then
    local old = vim.deepcopy(s.model:get(x.id) or s.store:get(x.id)) -- events of other years may not be in the model
    if not rollback then
      x.updated = stamp()
    end
    ok, e = s.store:update(x)
    inv = { "update", old }
  else
    local old = vim.deepcopy(s.model:get(x) or s.store:get(x)) -- events of other years may not be in the model
    ok, e = s.store:remove(x)
    inv = { "add", old }
  end
  if not ok then
    return nil, e
  end
  if kind == "remove" then
    s.model:remove(x)
  else
    s.model:add(x)
  end
  return inv
end

-- Apply the operations in order as one store batch, so each file is locked, merged and written once however many
-- events change. If any fails (or the final write does), undo those already applied so the store and model stay as
-- they were. Returns: list of inverse operations (in application order) | nil, err
-- Each inverse operation records in .expect the `updated` its event has right after this change (false: absent), so
-- undo/redo can tell whether the event was changed externally since. check=true: refuse with nil, CONFLICT if any
-- operation's event no longer matches its .expect (checked after the batch has merged the files from disk)
local CONFLICT = {}
local function op_id(op)
  return op[1] == "remove" and op[2] or op[2].id
end
local function run_ops(s, ops, check)
  local files = {}
  for _, op in ipairs(ops) do
    vim.list_extend(files, s.store:files_of(op[1], op[2]))
    if op.file then
      files[#files + 1] = op.file
    end
  end
  local done, applied = {}, false
  local function rollback()
    for i = #done, 1, -1 do
      exec(s, done[i], true)
    end
    return true
  end
  local ok, e = s.store:batch(files, function()
    local seen = {}
    for _, op in ipairs(check and ops or {}) do
      local id = op_id(op)
      if op.expect ~= nil and not seen[id] then -- only the first op per id sees the state before this batch
        local cur = s.store:get(id)
        if (cur and cur.updated or false) ~= op.expect then
          return nil, CONFLICT
        end
      end
      seen[id] = true
    end
    for _, op in ipairs(ops) do
      local inv, xe = exec(s, op)
      if not inv then
        rollback()
        return nil, xe
      end
      local cur = s.store:get(op_id(op))
      inv.expect = cur and cur.updated or false
      local loc = s.store.loc[op_id(op)]
      inv.file = loc and { loc.cal, loc.year }
      done[#done + 1] = inv
    end
    applied = true
    return true
  end)
  if not ok then
    if applied then -- writing the files failed: undo in memory and write the original contents back
      s.store:batch(files, rollback)
    end
    return nil, e
  end
  return done
end

-- Apply the operations in order. If any fails, undo those already applied and return nil, err.
-- On success, record them as one undo step and redraw.
local function apply_ops(s, ops)
  -- If a read-only calendar is involved, refuse before writing anything (so rollback writes don't change updated)
  for _, op in ipairs(ops) do
    local kind, x = op[1], op[2]
    local loc = s.store.loc[kind == "remove" and x or x.id]
    local cals = { loc and loc.cal }
    if kind ~= "remove" then
      cals[#cals + 1] = x.calendar or (loc and loc.cal) or s.store.default_calendar
    end
    for _, cal in pairs(cals) do
      local ok, e = s.store:_check_writable(cal)
      if not ok then
        return nil, e
      end
    end
  end
  local done, e = run_ops(s, ops)
  if not done then
    return nil, e
  end
  push_undo(s, done)
  s.cursor.event_idx = nil
  require("calendric.render").draw(s)
  -- Events saved to a hidden calendar are not drawn (§6.7), so say where they went
  local hidden = {}
  for _, op in ipairs(ops) do
    local cal = op[1] ~= "remove" and op[2].calendar
    if cal and not hidden[cal] and not s.store:is_visible(cal) then
      hidden[cal] = true
      vim.notify(string.format("calendric: saved to hidden calendar '%s' (gC to show it)", s.store:info(cal).title), vim.log.levels.WARN)
    end
  end
  return true
end

local function strip(ev)
  ev._occ, ev._orig = nil, nil
  return ev
end

-- Scope for editing/deleting occurrence occ of a recurring event (§5.1)
local SCOPES = { "이번 회차만", "이후 모든 회차", "모든 회차" }
local SCOPE_NAMES = { "this", "following", "all" }

-- Whether recurring event m has no occurrence before date d (with_ex: count excluded ones too)
local function none_before(m, d, with_ex)
  local d0 = date.parse_iso(m.start)
  return #require("calendric.recur").expand(m, d0, date.parse_iso(d) - 1, { all = with_ex }) == 0
end

local function choose_scope(s, occ, cb)
  vim.ui.select(SCOPES, { prompt = "Recurring event: " .. oneline(occ.title) }, function(_, i)
    if not i then
      return
    end
    local scope = SCOPE_NAMES[i]
    local m = s.model.masters[occ._occ]
    if scope == "following" and none_before(m, occ._orig, true) then
      scope = "all" -- starting from the first occurrence is the same as all
    end
    cb(scope, m)
  end)
end

-- Override events of master m (recurrence_id >= from). Searches the whole store so occurrences moved to other years are found too
local function overrides(s, m, from)
  local list = {}
  for _, e in ipairs((s.store:all_events())) do
    if e.parent == m.id and not e._occ and (e.recurrence_id or "") >= from then
      list[#list + 1] = e
    end
  end
  return list
end

-- Keep override e as a standalone event: clear its link to a master that is removed (or no longer has its occurrence)
local function detach(e)
  local e2 = vim.deepcopy(e)
  e2.parent, e2.recurrence_id = nil, nil
  return { "update", e2 }
end

-- Shift a date/date-time stamp by n days (keeping any time part)
local function shift_days(x, n)
  return date.format(date.parse_iso(x) + n) .. x:sub(11)
end

-- The start of recurring event m moved by n days in new: shift new's exdate and the recurrence_id of m's overrides (from `from`) along,
-- so skipped/overridden occurrences stay skipped instead of reviving next to their override (§5.1). Returns the override update ops
local function shift_exceptions(s, m, new, n, from)
  if n == 0 then
    return {}
  end
  new.exdate = new.exdate and vim.tbl_map(function(x)
    return shift_days(x, n)
  end, new.exdate)
  local ops = {}
  for _, e in ipairs(overrides(s, m, from)) do
    local e2 = vim.deepcopy(e)
    e2.recurrence_id = shift_days(e.recurrence_id, n)
    ops[#ops + 1] = { "update", e2 }
  end
  return ops
end

-- "This occurrence only": add to the master's exdate + create the edited copy as a separate event
local function override_ops(s, occ, ev)
  local m = vim.deepcopy(s.model.masters[occ._occ])
  m.exdate = vim.list_extend(m.exdate or {}, { occ._orig })
  local o = strip(vim.deepcopy(ev))
  o.id, o.rrule, o.updated = nil, nil, nil
  o.parent, o.recurrence_id = m.id, occ._orig
  return { { "update", m }, { "add", o } }
end

-- "This and following occurrences": set UNTIL on the master and split off a new recurring event (later overrides are linked to the new event)
local function following_ops(s, occ, ev)
  local m = vim.deepcopy(s.model.masters[occ._occ])
  local d = occ._orig
  local new = strip(vim.deepcopy(ev))
  new.id, new.parent, new.recurrence_id, new.updated = require("calendric.storage.json").new_id(), nil, nil, nil
  local keep, moved = {}, {}
  for _, x in ipairs(m.exdate or {}) do
    table.insert(x < d and keep or moved, x)
  end
  m.exdate, new.exdate = #keep > 0 and keep or nil, #moved > 0 and moved or nil
  m.rrule = require("calendric.recur").truncate(m.rrule, date.parse_iso(d))
  -- No occurrence would remain on the truncated master (earlier ones all excluded): remove it instead
  local ops = { none_before(m, d) and { "remove", m.id } or { "update", m }, { "add", new } }
  local shifted = {}
  for _, op in ipairs(shift_exceptions(s, m, new, date.parse_iso(new.start) - date.parse_iso(d), d)) do
    shifted[op[2].id] = op[2]
  end
  for _, e in ipairs(overrides(s, m, d)) do
    local e2 = shifted[e.id] or vim.deepcopy(e)
    e2.parent = new.id
    ops[#ops + 1] = { "update", e2 }
  end
  if ops[1][1] == "remove" then -- overrides of the earlier (excluded) occurrences would lose their master
    for _, e in ipairs(overrides(s, m, "")) do
      if e.recurrence_id < d then
        ops[#ops + 1] = detach(e)
      end
    end
  end
  return ops
end

local delete_ops

-- Register filled by y/d/c/x and used by p: { events = list of event copies, origin = select.origin() } | nil
local register

local function make_register(events, origin)
  return { events = vim.deepcopy(events), origin = origin }
end

--- Save an event (new/edit) + update the model + redraw. Returns true | nil, err
--- ctx = { scope = "this"|"following", occ = occurrence }: edit an occurrence of a recurring event
--- ctx = { replace = list of events, reg }: events deleted along with the save (one undo step), and the register to set once saved
function M.save(s, ev, is_new, ctx)
  local ops
  if ctx and ctx.scope and not s.model.masters[ctx.occ._occ] then
    -- The recurring master was deleted externally (Overwrite): save the edited occurrence(s) as a new standalone event
    ev = strip(vim.deepcopy(ev))
    ev.id, ev.parent, ev.recurrence_id, ev.updated = nil, nil, nil, nil
    ops = { { "add", ev } }
  elseif ctx and ctx.scope then
    ops = (ctx.scope == "this" and override_ops or following_ops)(s, ctx.occ, ev)
  else
    ops = delete_ops(s, ctx and ctx.replace or {})
    local m = not is_new and ev.rrule and s.model.masters[ev.id] -- "all occurrences": the master itself is edited
    local shifted = {}
    if m then
      ev = vim.deepcopy(ev)
      shifted = shift_exceptions(s, m, ev, date.parse_iso(ev.start) - date.parse_iso(m.start), "")
    end
    ops[#ops + 1] = { is_new and "add" or "update", ev }
    vim.list_extend(ops, shifted)
  end
  local ok, e = apply_ops(s, ops)
  if ok and ctx and ctx.reg then
    register = ctx.reg
  end
  return ok, e
end

-- Events in the cell (slot, lane) of date j: in the week view, all-day row / timed events spanning the slot only;
-- in the day view, all-day row / events in the overlap lane (all-day rows and overlap lanes as of the last render)
local function events_in(s, j, slot, lane)
  if s.events_at and (s.view == "day" or s.view == "week" and slot == nil) then
    return s.events_at(j, slot, lane)
  end
  local list = s.model:events_on(j)
  if s.view ~= "week" then
    return list
  end
  local sm, out = s.slot_minutes or require("calendric.config").options.slot_minutes, {}
  local function mins(t)
    return t:sub(1, 2) * 60 + t:sub(4, 5)
  end
  for _, ev in ipairs(list) do
    local info = s.model.info[ev.id]
    local timed = info.time and info.e == info.s
    if slot == nil then
      if not timed then
        out[#out + 1] = ev
      end
    elseif timed then
      local t1 = mins(info.time)
      if t1 < slot + sm and math.max(info.time2 and mins(info.time2) or t1, t1 + 1) > slot then
        out[#out + 1] = ev
      end
    end
  end
  return out
end

-- Events in the current cursor cell
local function cell_events(s)
  return events_in(s, require("calendric.cursor").jdn(s.cursor), s.cursor.slot, s.cursor.lane)
end

-- Pick one event in the cursor cell: the selected event (event_idx) > the only one if there is one > vim.ui.select.
-- none(list): message (without the date) when filter leaves nothing, given the unfiltered candidates
local function pick_event(s, cb, filter, none)
  local all = cell_events(s)
  local i = s.cursor.event_idx
  local list = all
  if i and all[i] then
    list = { all[i] } -- if an event is selected, target only that one
  end
  local cands = list
  if filter then
    list = vim.tbl_filter(filter, list)
  end
  if #list == 0 then
    local msg = none and none(cands) or ("no " .. (filter and "editable " or "") .. "events")
    vim.notify("calendric: " .. msg .. " on " .. s.cursor.date)
    return
  end
  if #list == 1 then
    return cb(list[1])
  end
  local labels = {}
  for k, e in ipairs(list) do
    labels[k] = oneline(e.title)
  end
  require("calendric.editor").pick_item(list, labels, "Select event", function(ev)
    if ev then
      cb(ev)
    end
  end, s.win)
end

local function cycle_event(dir)
  return function()
    local s = session()
    if not s or s.view ~= "month" then -- month view only (does nothing in the week/day views)
      return
    end
    local list = cell_events(s)
    if #list == 0 then
      return
    end
    local i = ((s.cursor.event_idx or (dir > 0 and 0 or 1)) - 1 + dir) % #list + 1
    s.cursor.event_idx = i
    vim.api.nvim_echo({ { string.format("[%d/%d] %s", i, #list, oneline(list[i].title)) } }, false, {})
    require("calendric.render").refresh(s)
  end
end
M.next_event = cycle_event(1)
M.prev_event = cycle_event(-1)

-- Cell order key for week/day view event traversal (]e / [e): all-day area (-1) → time slots, then lane, then index within the cell
local function before(a, b)
  for k = 1, 3 do
    if a[k] ~= b[k] then
      return a[k] < b[k]
    end
  end
  return false
end

-- First day the event is visible (excluding exception dates; with weekends hidden in the week view, the first shown
-- weekday, nil if none). Multi-day events in the week view stop only on this day
local function first_shown(s, ev)
  local hide = s.view == "week" and require("calendric.config").options.hide_weekend
  local info = s.model.info[ev.id]
  local d, last = info.fs or info.s, info.fe or info.e
  -- after a hidden weekend, the next weekday can itself be an exception date
  while d <= last and hide and (date.is_weekend(d) or not vim.tbl_contains(s.model.by_day[d] or {}, ev)) do
    d = d + 1
  end
  return d <= last and d or nil
end

-- Whether to stop at the event on day j: the day view stops at every event visible that day, the week view only on the event's first visible day
local function stops_on(s, ev, j)
  return s.view == "day" or first_shown(s, ev) == j
end

-- Stops on rendered day j (in cell order): the first cell each event appears in, { key, slot, lane }
local function event_stops(s, j)
  local cells = {}
  for l = 1, s.nav.allday_rows do
    cells[#cells + 1] = { nil, l }
  end
  for m = s.range.first, s.range.last, s.slot_minutes do
    for l = 1, s.view == "day" and s.nav.lanes(j, m) or 1 do
      cells[#cells + 1] = { m, l }
    end
  end
  local stops, seen = {}, {}
  for _, c in ipairs(cells) do
    for i, ev in ipairs(events_in(s, j, c[1], (s.view == "day" or c[1] == nil) and c[2] or nil)) do
      if stops_on(s, ev, j) and not seen[ev.id] then
        seen[ev.id] = true
        stops[#stops + 1] = { key = { c[1] or -1, c[2], i }, slot = c[1], lane = c[2] }
      end
    end
  end
  return stops
end

-- Move to the next (dir=1)/previous (dir=-1) event from the cursor. If none on the cursor date, search the next/previous days within a year
-- (the week view crosses weeks); if none, do nothing. Does not work in the month view
local function goto_event(dir)
  return function()
    local s = session()
    if not s or s.view == "month" then
      return
    end
    local render, c = require("calendric.render"), s.cursor
    local j = require("calendric.cursor").jdn(c)
    local slot = c.slot and s.range.first + math.floor((c.slot - s.range.first) / s.slot_minutes) * s.slot_minutes
    local cur = { slot or -1, c.lane or 1, c.event_idx or 1 }
    local stops, pick = event_stops(s, j), nil
    for k = dir > 0 and 1 or #stops, dir > 0 and #stops or 1, dir do
      if dir > 0 and before(cur, stops[k].key) or dir < 0 and before(stops[k].key, cur) then
        pick = stops[k]
        break
      end
    end
    if not pick then
      local hide = s.view == "week" and require("calendric.config").options.hide_weekend
      for d = j + dir, j + dir * 366, dir do
        if not (hide and date.is_weekend(d)) then
          render.ensure_years(s, d, d)
          local found
          for _, ev in ipairs(s.model:events_on(d)) do
            found = found or stops_on(s, ev, d)
          end
          if found then
            c.date, c.slot, c.lane, c.event_idx, c.unsnap = date.format(d), nil, nil, nil, nil
            render.refresh(s) -- redraw with that day's (week's) slot range and lanes
            stops = event_stops(s, d)
            pick = stops[dir > 0 and 1 or #stops]
            break
          end
        end
      end
    end
    if pick then
      c.slot, c.lane, c.event_idx, c.unsnap = pick.slot, (s.view == "day" or pick.slot == nil) and pick.lane ~= 1 and pick.lane or nil, pick.key[3], nil
      render.refresh(s)
    end
  end
end
M.goto_next_event = goto_event(1)
M.goto_prev_event = goto_event(-1)

-- Shift by n days (and dm minutes if it has a time)
local function shift_stamp(stamp, n, dm)
  local j, h, m = date.parse_iso(stamp) + n, stamp:match("T(%d%d):(%d%d)")
  if not h or (dm or 0) == 0 then
    return date.format(j) .. stamp:sub(11)
  end
  local t = h * 60 + m + dm
  return string.format("%sT%02d:%02d%s", date.format(j + math.floor(t / 1440)), math.floor(t % 1440 / 60), t % 60, stamp:sub(17))
end

-- Fill new with {start, end} copies of the event shifted by n days (and dm minutes for timed events) in the display time zone.
-- If the event's time zone differs from the display time zone, shift on the display time zone's wall clock and convert back, so it lands on the chosen date even across DST boundaries.
local function shift_event(s, ev, new, n, dm)
  local _, _, _, _, ds, de = s.model:span(ev)
  local dtz = s.model.display_tz
  if dtz and ev.tz and ev.tz ~= dtz and ev.start:find("T", 1, true) then
    local tz = require("calendric.tz")
    local target_start = shift_stamp(ds, n, dm)
    local target_end = ev["end"] and shift_stamp(de, n, dm)
    local start = tz.convert(target_start, dtz, ev.tz)
    local finish = target_end and tz.convert(target_end, dtz, ev.tz)
    new.start = start or shift_stamp(ev.start, n, dm)
    new["end"] = ev["end"] and (finish or shift_stamp(ev["end"], n, dm)) or nil
    if (not ev.rrule or ev._occ) and start and (not target_end or finish) then
      local function loses_instant(target)
        local utc = tz.to_utc(dtz, (tz.parse_stamp(target)))
        return tz.to_utc(ev.tz, (tz.to_local(ev.tz, utc))) ~= utc
      end
      -- The later occurrence of a repeated wall-clock time cannot be stored in ev.tz.
      if loses_instant(target_start) or (target_end and loses_instant(target_end)) then
        new.tz = "UTC"
        new.start = tz.convert(target_start, dtz, new.tz)
        new["end"] = target_end and tz.convert(target_end, dtz, new.tz)
      end
    end
  else
    new.start = shift_stamp(ev.start, n, dm)
    new["end"] = ev["end"] and shift_stamp(ev["end"], n, dm) or nil
  end
  if new.exdate then -- shift exclusion dates too, keeping the event's pattern
    new.exdate = vim.tbl_map(function(x)
      return shift_stamp(x, n)
    end, new.exdate)
  end
  return new
end

-- ===== visual mode / bulk operations =====
-- This is not real visual mode but a selection based on the virtual cursor (selection computation lives in select.lua).
-- During visual mode, visual_keymaps are layered over keymaps.
local MODE_NAMES = { char = "VISUAL", line = "VISUAL LINE", block = "VISUAL BLOCK" }

local function set_visual(s, vis)
  s.vis = vis
  require("calendric").set_keymaps(s)
  vim.api.nvim_echo({ { vis and ("-- " .. MODE_NAMES[vis.mode] .. " --") or "" } }, false, {})
end

-- Like vim: start / switch while keeping the start point if in another mode / end if in the same mode
local function visual(mode)
  return function()
    local s = session()
    if not s then
      return
    end
    if not s.vis then
      set_visual(s, { mode = mode, date = s.cursor.date, slot = s.cursor.slot })
    elseif s.vis.mode ~= mode then
      set_visual(s, vim.tbl_extend("force", s.vis, { mode = mode }))
    else
      set_visual(s, nil)
    end
    require("calendric.render").place_cursor(s)
  end
end
M.select_toggle = visual("char")
M.select_row = visual("line")
M.select_col = visual("block")

--- Keep the selection and move the cursor to the other end (vim's visual o)
function M.visual_swap()
  local s = session()
  if not (s and s.vis) then
    return
  end
  local c, v = s.cursor, s.vis
  s.vis = { mode = v.mode, date = c.date, slot = c.slot }
  c.date, c.slot, c.event_idx, c.unsnap, c.lane = v.date, v.slot, nil, nil, nil
  require("calendric.cursor").snap(c, cursor_opts(s)) -- weekends may have been hidden during the selection
  require("calendric.render").refresh(s)
end

function M.select_clear()
  local s = session()
  if s and s.vis then
    set_visual(s, nil)
    require("calendric.render").place_cursor(s)
  end
end

local function batch_run(s, ops)
  local ok, e = apply_ops(s, ops)
  if not ok then
    return err(e)
  end
  if s.vis then
    set_visual(s, nil)
  end
  require("calendric.render").place_cursor(s)
  return true
end

local function editable(s, ev)
  local loc = s.store.loc[ev.id]
  return not (loc and s.store:info(loc.cal).readonly)
end

-- Delete operations: remove regular events; exclude only that occurrence (exdate) for recurring events. Skip events that disappeared in the meantime
function delete_ops(s, list)
  local ops, masters = {}, {}
  for _, ev in ipairs(list) do
    if not s.model.events[ev.id] then
      -- already gone
    elseif ev._occ then
      local m = masters[ev._occ]
      if not m then
        m = vim.deepcopy(s.model.masters[ev._occ])
        masters[ev._occ] = m
        ops[#ops + 1] = { "update", m }
      end
      m.exdate = vim.list_extend(m.exdate or {}, { ev._orig })
    else
      ops[#ops + 1] = { "remove", ev.id }
    end
  end
  return ops
end

-- Events in the selection that can be deleted (excluding read-only calendars)
local function deletable(s, inside, r)
  return vim.tbl_filter(function(ev)
    return editable(s, ev._occ and s.model.masters[ev._occ] or ev)
  end, require("calendric.select").events(s, inside, r))
end

-- Pick the events to delete in a picker (cb is not called if cancelled)
local function pick_deletable(s, list, cb)
  local labels = {}
  for i, ev in ipairs(list) do
    labels[i] = s.model.info[ev.id].ds:gsub("T", " ") .. " " .. (ev.rrule and "↻" or "") .. oneline(ev.title)
  end
  require("calendric.editor").pick_items(list, labels, "Delete (<Space>: mark)", cb, s.win)
end

-- Shared arguments of the three actions below. r: target region, inside: only fully contained events / all overlapping events,
-- pick: pick the events to delete in a picker
local function delete_region(s, r, inside, pick)
  local list = deletable(s, inside, r)
  if #list == 0 then
    if inside and #deletable(s, false, r) > 0 then
      return vim.notify("calendric: events extend beyond the range (use D to delete overlapping events)")
    end
    return vim.notify("calendric: no editable events in range")
  end
  local function go(picked)
    local reg = make_register(picked, require("calendric.select").origin(s, r))
    if batch_run(s, delete_ops(s, picked)) then
      register = reg
      vim.notify(string.format("calendric: deleted %d event(s) (u to undo)", #picked))
    end
  end
  if not pick then
    return go(list)
  end
  pick_deletable(s, list, go)
end

-- Add an event filling the region's dates/times. replace: events deleted along with the save (not deleted if cancelled).
-- If the region splits into several spans (block etc.), prompt for a title and add one event per span
local function add_region(s, r, replace)
  local select = require("calendric.select")
  local pieces = select.pieces(select.cover(s, r))
  local reg = #replace > 0 and make_register(replace, select.origin(s, r)) or nil
  if #pieces == 1 then
    if s.vis then
      set_visual(s, nil)
      require("calendric.render").place_cursor(s)
    end
    return require("calendric.editor").open(s, nil, { init = pieces[1], replace = replace, reg = reg })
  end
  vim.ui.input({ prompt = string.format("Title for %d events: ", #pieces) }, function(input)
    if not input or not input:match("%S") then
      return
    end
    local ops, tz = delete_ops(s, replace), require("calendric.tz")
    for _, p in ipairs(pieces) do
      local f = vim.tbl_extend("force", p, { title = vim.trim(input) })
      ops[#ops + 1] = { "add", require("calendric.editor").apply({ calendar = s.store.default_calendar }, f, tz.home_zone(), tz.local_zone()) }
    end
    if batch_run(s, ops) then
      register = reg or register
    end
  end)
end

-- Delete events and add. If there is nothing to delete, just add
local function change_region(s, r, inside, pick)
  local list = deletable(s, inside, r)
  if not pick or #list == 0 then
    return add_region(s, r, list)
  end
  pick_deletable(s, list, function(picked)
    add_region(s, r, picked)
  end)
end

-- Copy events to the register (including read-only events)
local function yank_region(s, r, inside)
  local list = require("calendric.select").events(s, inside, r)
  if #list == 0 then
    return vim.notify("calendric: no events in range")
  end
  register = make_register(list, require("calendric.select").origin(s, r))
  if s.vis then
    set_visual(s, nil)
    require("calendric.render").place_cursor(s)
  end
  vim.notify(string.format("calendric: yanked %d event(s)", #list))
end

-- Current selection of visual mode (fixed so it does not change if the cursor moves while the picker is open)
local function visual_region(s)
  return vim.tbl_extend("force", s.vis, { to = { date = s.cursor.date, slot = s.cursor.slot } })
end

local function on_visual(fn, ...)
  local args = { ... }
  return function()
    local s = session()
    if s and s.vis then
      fn(s, visual_region(s), unpack(args))
    end
  end
end
M.visual_add = on_visual(add_region, {})
--- Do nothing: blocks normal mode keys (a, i) in visual mode
function M.visual_nop() end
M.visual_delete = on_visual(delete_region, true)
M.visual_delete_overlap = on_visual(delete_region, false)
M.visual_delete_pick = on_visual(delete_region, true, true)
M.visual_delete_pick_overlap = on_visual(delete_region, false, true)
M.visual_change = on_visual(change_region, true)
M.visual_change_overlap = on_visual(change_region, false)
M.visual_change_pick = on_visual(change_region, true, true)
M.visual_change_pick_overlap = on_visual(change_region, false, true)
M.visual_yank = on_visual(yank_region, true)
M.visual_yank_overlap = on_visual(yank_region, false)

-- ===== Operators (d{motion} etc.) =====
local MOTIONS = { "left", "right", "up", "down", "top", "bottom", "week_start", "week_end", "next_month", "prev_month", "next_year", "prev_year", "today" }

-- Read the [count]{motion} after an operator without a timeout. Returns: the motion action (its name if the same operator is pressed again), count | nil (cancelled)
local function read_motion(op)
  local keymaps, keys = require("calendric.config").options.keymaps, {}
  for _, name in ipairs(vim.list_extend({ op }, MOTIONS)) do
    local lhs = keymaps[name] or {}
    for _, k in ipairs(type(lhs) == "table" and lhs or { lhs }) do
      keys[vim.api.nvim_replace_termcodes(k, true, true, true)] = name
    end
  end
  local count, seq = "", ""
  while true do
    local ok, ch = pcall(vim.fn.getcharstr)
    if not ok then
      return nil -- <C-c>
    end
    if seq == "" and ch:match("^%d$") and (ch ~= "0" or count ~= "") then
      count = count .. ch
    else
      seq = seq .. ch
      if keys[seq] then
        return keys[seq], tonumber(count) or 1
      end
      local more = false
      for k in pairs(keys) do
        more = more or vim.startswith(k, seq)
      end
      if not more then
        return nil
      end
    end
  end
end

-- Region covered by the motion from the cursor | nil (no target). Like vim, h/l/0/month/year motions/today exclude the end (exclusive), $ includes it,
-- and j/k/gg/G and a repeated operator are linewise. Horizontal motions in the week/day views target only the same slot cells within the visible dates.
local function motion_region(s, op, name, n)
  local cursor, o, cur = require("calendric.cursor"), cursor_opts(s), s.cursor
  local grid = s.view ~= "month"
  local to = { date = cur.date, slot = cur.slot }
  if name == op or name == "up" or name == "down" or name == "top" or name == "bottom" then
    if not grid and (name == "top" or name == "bottom") then
      return nil -- no motion in the month view
    end
    local dir = name == op and "down" or name
    for _ = 1, name == op and n - 1 or (dir == "up" or dir == "down") and n or 1 do
      cursor.move(to, dir, o)
    end
    if (name == "up" or name == "down") and to.date == cur.date and to.slot == cur.slot then
      return nil
    end
    return { mode = "line", date = cur.date, slot = cur.slot, to = to }
  end
  local horizontal = name == "left" or name == "right"
  if grid and not (horizontal or name == "week_start" or name == "week_end") then
    return nil
  end
  if MONTH_STEPS[name] then
    -- count months/years at once, as in the plain ]m [m ]y [y
    local months = MONTH_STEPS[name] * n
    local t = math.abs(months) <= 12 * 10000 and date.add_months(cursor.jdn(cur), months)
    if not (t and t >= MIN_JDN and t <= MAX_JDN) then
      return nil
    end
    to.date = date.format(t)
    cursor.snap(to, o)
  else
    for _ = 1, horizontal and n or 1 do
      cursor.move(to, name, o)
    end
  end
  local cj, tj = cursor.jdn(cur), cursor.jdn(to)
  local a, b = math.min(cj, tj), math.max(cj, tj)
  if name ~= "week_end" then
    b = cursor.jdn(cursor.move({ date = date.format(b) }, "left", o)) -- skip hidden weekends
  end
  if grid then
    local lo = s.view == "week" and date.week_start(cj, o.week_start) or cj
    a, b = math.max(a, lo), math.min(b, s.view == "week" and lo + 6 or cj)
  end
  if a > b then
    return nil
  end
  return { mode = grid and "block" or "char", date = date.format(a), slot = cur.slot, to = { date = date.format(b), slot = cur.slot } }
end

local function operator(op, fn, inside)
  M[op] = function()
    local s = session()
    if not s then
      return
    end
    if s.vis then
      return fn(s, visual_region(s), inside)
    end
    local n = vim.v.count1 -- read before waiting for keys
    local name, m = read_motion(op)
    if not name or session() ~= s then
      return
    end
    local r = motion_region(s, op, name, n * m)
    if r then
      fn(s, r, inside)
    end
  end
end
operator("operator_delete", delete_region, true)
operator("operator_delete_overlap", delete_region, false)
operator("operator_change", change_region, true)
operator("operator_change_overlap", change_region, false)
operator("operator_yank", yank_region, true)
operator("operator_yank_overlap", yank_region, false)

--- Paste the register's events at the cursor position. Keeps the offsets from the origin; linewise (yy/dd/V) keeps the weekday and places them in the cursor's week.
--- Times move only when both the copy source and paste target are time slots. Recurring occurrences become regular events.
--- In visual mode, like vim, fully contained events are deleted and the paste goes to the selection start (linewise events keep the weekday only in a V selection); the deleted events go into the register.
function M.paste()
  local s = session()
  if not s then
    return
  end
  if not register then
    return vim.notify("calendric: nothing to paste")
  end
  local select, origin = require("calendric.select"), register.origin
  local at = { jdn = require("calendric.cursor").jdn(s.cursor), slot = s.view ~= "month" and s.cursor.slot or nil }
  local ops, cut = {}, nil
  if s.vis then
    local r = visual_region(s)
    local list = deletable(s, true, r)
    at = select.origin(s, r)
    ops = delete_ops(s, list)
    cut = #list > 0 and make_register(list, at) or nil
  end
  local ws = require("calendric.config").options.week_start
  local n = at.jdn - origin.jdn
  if origin.week and (at.week or not s.vis) then
    n = date.week_start(at.jdn, ws) - date.week_start(origin.jdn, ws)
  elseif origin.week then -- linewise events into a v/<C-v> selection: the first event goes to the selection start
    local first
    for _, ev in ipairs(register.events) do
      local j = s.model:span(ev)
      first = math.min(first or j, j)
    end
    n = at.jdn - first
  end
  local dm = origin.slot and at.slot and at.slot - origin.slot or 0
  local copies = vim.v.count1
  for _ = 1, copies do
    for _, ev in ipairs(register.events) do
      local new = shift_event(s, ev, vim.deepcopy(ev), n, dm)
      if ev._occ then
        new.rrule, new.exdate, new.skip_weekend = nil, nil, nil
      elseif new.skip_weekend and date.is_weekend(date.parse_iso(new.start)) then
        new.skip_weekend = nil
      end
      strip(new)
      new.id, new.updated, new.parent, new.recurrence_id, new.source = nil, nil, nil, nil, nil
      if s.store:info(new.calendar).readonly then
        new.calendar = s.store.default_calendar
      end
      ops[#ops + 1] = { "add", new }
    end
  end
  local count = copies * #register.events
  if batch_run(s, ops) then
    register = cut or register
    vim.notify(string.format("calendric: pasted %d event(s)", count))
  end
end

function M.new()
  local s = session()
  if s and s.vis then
    return M.visual_add()
  end
  if s then
    require("calendric.editor").open(s, nil)
  end
end

--- Edit float (scope picker for recurring events)
function M.edit()
  local s = session()
  if not s then
    return
  end
  pick_event(s, function(ev)
    local editor = require("calendric.editor")
    if not ev._occ then
      return editor.open(s, ev)
    end
    choose_scope(s, ev, function(scope, m)
      if scope == "all" then
        return editor.open(s, m)
      end
      local base = strip(vim.deepcopy(ev)) -- the id stays the occurrence id (to detect external changes while editing)
      if scope == "this" then
        base.rrule, base.exdate = nil, nil
      else
        base.rrule = require("calendric.recur").remaining(m, date.parse_iso(ev._orig))
      end
      editor.open(s, base, { scope = scope, occ = ev })
    end)
  end, function(ev) -- events of read-only calendars such as holidays are excluded from editing
    return editable(s, ev)
  end)
end

--- Check/uncheck a TODO event. An occurrence of a recurring event is toggled as that occurrence only (override)
function M.toggle_done()
  local s = session()
  if not s then
    return
  end
  if s.vis then -- it acts on one event only, so it must not look like it applied to the whole selection
    vim.notify("calendric: toggle_done is not available in visual mode")
    return
  end
  pick_event(s, function(ev)
    local new = strip(vim.deepcopy(ev))
    new.done = not ev.done
    local ok, e
    if ev._occ then
      new.rrule, new.exdate = nil, nil
      ok, e = M.save(s, new, false, { scope = "this", occ = ev })
    else
      ok, e = apply_ops(s, { { "update", new } })
    end
    if not ok then
      err(e)
    end
  end, function(ev) -- TODO events of writable calendars only
    return ev.done ~= nil and editable(s, ev._occ and s.model.masters[ev._occ] or ev)
  end, function(cands)
    for _, ev in ipairs(cands) do
      if ev.done ~= nil then
        return "no editable TODO events" -- TODOs of read-only calendars only
      end
    end
    return "no TODO events"
  end)
end

-- Delete one event. On success, put reg into the register
local function run(s, ops, reg)
  local ok, e = apply_ops(s, ops)
  if not ok then
    return err(e)
  end
  register = reg
end

-- Register for a single event: its start date/time is the origin, so pasting starts it at the cursor
local function single_register(s, ev)
  local jdn, _, time = s.model:span(ev)
  local h, m = (time or ""):match("(%d+):(%d+)")
  return make_register({ ev }, { jdn = jdn, slot = h and h * 60 + m or nil })
end

-- Delete recurring occurrences: after the scope picker (which doubles as confirmation), ask whether to also delete linked overrides.
-- Deleting multiple occurrences cannot be pasted back, so the register is cleared
local function delete_recurring(s, occ)
  choose_scope(s, occ, function(scope, m)
    m = vim.deepcopy(m)
    local d = occ._orig
    if scope == "this" then
      m.exdate = vim.list_extend(m.exdate or {}, { d })
      return run(s, { { "update", m } }, single_register(s, occ))
    end
    -- Removing the master (all, or no occurrence left before d) covers the overrides of earlier occurrences too
    local removed = scope == "all" or none_before(m, d)
    local ovs = overrides(s, m, removed and "" or d)
    local function go(with_overrides)
      local ops = { removed and { "remove", m.id } or { "update", vim.tbl_extend("force", m, { rrule = require("calendric.recur").truncate(m.rrule, date.parse_iso(d)) }) } }
      for _, e in ipairs(ovs) do
        ops[#ops + 1] = with_overrides and { "remove", e.id } or detach(e) -- kept ones become standalone events
      end
      run(s, ops)
    end
    if #ovs == 0 then
      return go(false)
    end
    require("calendric.editor").confirm("Delete", string.format("Also delete %d modified occurrence(s)?", #ovs), function(yes)
      if yes ~= nil then
        go(yes)
      end
    end, s.win)
  end)
end

function M.delete()
  local s = session()
  if not s then
    return
  end
  if s.vis then
    return M.visual_delete_pick()
  end
  pick_event(s, function(ev)
    if ev._occ then
      return delete_recurring(s, ev)
    end
    local function do_delete()
      run(s, { { "remove", ev.id } }, single_register(s, ev))
    end
    if not require("calendric.config").options.confirm_delete then
      return do_delete()
    end
    require("calendric.editor").confirm("Delete", "Delete '" .. oneline(ev.title) .. "'?", function(yes)
      if yes then
        do_delete()
      end
    end, s.win)
  end, function(ev) -- events of read-only calendars such as holidays cannot be deleted
    return editable(s, ev._occ and s.model.masters[ev._occ] or ev)
  end)
end

-- Apply a saved list of operations in reverse from the end. Returns: list of inverse operations (in application order) | nil, err
-- On failure, undo what was already applied so the store and model stay as they were
local function replay(s, ops, force)
  local rev = {}
  for i = #ops, 1, -1 do
    rev[#rev + 1] = ops[i]
  end
  local invs, e = run_ops(s, rev, not force)
  if not invs then
    return nil, e
  end
  s.cursor.event_idx = nil
  require("calendric.render").draw(s)
  return invs
end

-- Undo/redo one step from stack `from`, pushing its inverse onto stack `to`. If an event of the step was changed or
-- deleted externally since, ask before overwriting it (§6.6); on Cancel the step stays where it was
local function step(from, to, none, msg)
  local s = session()
  local ops = s and s[from] and table.remove(s[from])
  if not ops then
    return vim.notify("calendric: nothing to " .. none)
  end
  local function go(force)
    local invs, e = replay(s, ops, force)
    if not invs then
      table.insert(s[from], ops) -- put it back so it can be retried after a failure (lock timeout etc.)
      if e ~= CONFLICT then
        return err(e)
      end
      vim.ui.select({ "Overwrite", "Cancel" }, { prompt = "Event was changed externally." }, function(choice)
        if choice == "Overwrite" and s[from][#s[from]] == ops then -- still the step to undo/redo
          table.remove(s[from])
          go(true)
        end
      end)
      return
    end
    s[to] = s[to] or {}
    table.insert(s[to], invs)
    vim.notify(msg) -- the changed event may be off screen
  end
  go(false)
end

function M.undo()
  step("undo", "redo", "undo", "calendric: undone")
end

function M.redo()
  step("redo", "undo", "redo", "calendric: redone")
end

--- Quick add (:Calendric add {spec})
function M.quick_add(spec)
  local s = session()
  local editor = require("calendric.editor")
  local f, e = editor.parse_quick(spec)
  if not f then
    return err(e)
  end
  local tz = require("calendric.tz")
  local ok, serr = M.save(s, editor.apply({}, f, tz.home_zone(), tz.local_zone()), true)
  if not ok then
    err(serr)
  end
end

-- ===== Display toggles =====
local set_view

--- Turn the detail panel on/off (kept across view changes)
function M.toggle_panel()
  local s = session()
  if not s then
    return
  end
  s.panel_on = not s.panel_on
  require("calendric.viewstate").save(s)
  require("calendric.render").draw(s)
end

function M.toggle_weekend()
  local s = session()
  if not s then
    return
  end
  local o = require("calendric.config").options
  o.hide_weekend = not o.hide_weekend
  s.hide_weekend_override = o.hide_weekend
  require("calendric.viewstate").save(s)
  require("calendric.cursor").snap(s.cursor, cursor_opts(s))
  require("calendric.render").draw(s)
end

--- Toggle calendar visibility (vim.ui.select)
function M.calendars()
  local s = session()
  if not s then
    return
  end
  local names = s.store:calendars()
  vim.ui.select(names, { prompt = "Toggle calendar", format_item = function(name)
    local info = s.store:info(name)
    return string.format("[%s] %s", info.hidden and " " or "x", info.title)
  end }, function(name)
    if name then
      s.store:set_hidden(name, s.store:is_visible(name))
      s.model.cache = {}
      s.cursor.event_idx = nil
      require("calendric.render").draw(s)
    end
  end)
end

-- Move the cursor to the date and show it (a weekend date with weekends hidden switches to the day view)
local function goto_jdn(s, j, redraw)
  if require("calendric.cursor").goto_date(s.cursor, j, cursor_opts(s)) == "day" then
    set_view("day", true)
  end
  local render = require("calendric.render")
  if redraw then
    render.draw(s) -- redraw even when the date is already on screen (e.g. a new search highlight)
  else
    render.refresh(s)
  end
end

--- Go to the given date (:Calendric goto {expr})
function M.goto_date(expr)
  local s = session()
  local j, e = date.parse(expr)
  if not j then
    return err(e)
  end
  goto_jdn(s, j)
end

-- ===== Mouse =====
--- Convert the mouse position (getmousepos format) to { jdn, slot, ev }. nil outside the main window or over empty areas.
function M.mouse_hit(s, pos)
  local col = s.hit_at and mouse_col(s, pos)
  if not col then
    return nil
  end
  if s.view == "month" and pos.winrow <= require("calendric.render").HEADER_H then
    return nil -- over the weekday header (overlay)
  end
  if s.panel and s.panel.bottom and pos.line - 1 >= s.panel.row0 then
    return nil -- over the bottom detail panel (overlay)
  end
  return s.hit_at(pos.line - 1, col)
end

-- Move the cursor (date/slot/event) to the click position. Returns hit if moved, otherwise nil.
local function click_cursor()
  local s = session()
  if not s then
    return
  end
  local h = M.mouse_hit(s, vim.fn.getmousepos())
  if not h then
    return
  end
  local c = s.cursor
  if require("calendric.cursor").goto_date(c, h.jdn, cursor_opts(s)) == "day" then
    set_view("day", true)
  end
  c.slot = h.slot
  c.lane = (s.view == "day" or s.view == "week" and h.slot == nil) and h.lane or nil
  if h.ev then
    for i, ev in ipairs(cell_events(s)) do
      if ev.id == h.ev.id then
        c.event_idx = i
      end
    end
  end
  require("calendric.render").refresh(s)
  return h
end

--- Click: move the cursor to that date (slot in the week/day views), selecting the event if over one
function M.click()
  click_cursor()
end

--- Double click: edit the event if over one, new event on an empty cell
function M.double_click()
  local s = session()
  local h = click_cursor()
  if not (s and h) then
    return
  end
  if h.ev then
    M.edit()
  else
    M.new()
  end
end

-- ===== View switching =====
-- auto: switched to show a hidden weekend date, not chosen by the user; the view before it stays the saved one (s.saved_view)
function set_view(name, auto)
  local s = session()
  if not s then
    return
  end
  local chosen = not auto and (s.view ~= name or s.saved_view ~= nil)
  s.saved_view = auto and (s.saved_view or s.view) or nil
  if s.view ~= name then
    if s.vis then
      set_visual(s, nil) -- each view has a different selection unit
    end
    s.view = name
    s.cursor.event_idx, s.cursor.lane = nil, nil
    if name == "month" then
      s.weeks, s.anchor = nil, nil -- re-anchor the month view virtual scroll on the cursor
    end
    require("calendric.cursor").snap(s.cursor, cursor_opts(s))
  end
  if chosen then
    require("calendric.viewstate").save(s)
  end
  require("calendric.render").draw(s)
end
function M.view_month()
  set_view("month")
end
function M.view_week()
  set_view("week")
end
function M.view_day()
  set_view("day")
end

--- :Calendric view {month|week|day}
function M.view(name)
  if not ({ month = true, week = true, day = true })[name] then
    return err("usage: view {month|week|day}")
  end
  set_view(name)
end

-- ===== Search =====
-- redraw: draw the view even if the cursor does not move or nothing matches
-- count: how many matches to move
local function search_step(s, dir, redraw, count)
  if not s.search then
    return vim.notify("calendric: no previous search")
  end
  local search = require("calendric.search")
  local matches = search.find(s.store, s.model, s.search.pattern)
  -- 'ignorecase'/'smartcase' changed since the highlight was drawn: redraw it with the current case mode
  redraw = redraw or (s.hl_on and select(2, search.compile(s.search.pattern)) ~= s.hl_ic)
  local j = require("calendric.cursor").jdn(s.cursor)
  for _ = 1, count or 1 do
    j = j and search.step(s.model, matches, j, dir)
  end
  if not j then
    if redraw then
      require("calendric.render").draw(s)
    end
    return vim.notify("calendric: pattern not found: " .. s.search.pattern)
  end
  goto_jdn(s, j, redraw)
end

-- Start a search: store the pattern (highlight on), then go to the first match
local function start_search(s, pattern, dir)
  s.search = { pattern = pattern, dir = dir }
  pcall(function()
    vim.v.hlsearch = 1
  end)
  search_step(s, dir, true) -- one draw shows the highlight at the match (no extra draw of the current month first)
end

local function searcher(dir)
  return function()
    local s = session()
    if not s then
      return
    end
    vim.ui.input({ prompt = dir > 0 and "/" or "?" }, function(input)
      if input and input ~= "" then
        start_search(s, input, dir)
      end
    end)
  end
end
M.search = searcher(1)
M.search_back = searcher(-1)

--- [count]n / [count]N: next/previous match relative to the original search direction
function M.search_next()
  local s = session()
  if s then
    search_step(s, s.search and s.search.dir or 1, nil, vim.v.count1)
  end
end
function M.search_prev()
  local s = session()
  if s then
    search_step(s, -(s.search and s.search.dir or 1), nil, vim.v.count1)
  end
end

--- :Calendric search {pattern}: provide a quickfix list and also start n/N search
function M.search_quickfix(pattern)
  local s = session()
  local search = require("calendric.search")
  if pattern == "" then
    return err("usage: search {pattern}")
  end
  local matches, _, _, first = search.find(s.store, s.model, pattern)
  if #matches == 0 then -- like :vimgrep, no empty list and the focus stays on the calendar
    return vim.notify("calendric: pattern not found: " .. pattern)
  end
  local items = {}
  for _, ev in ipairs(matches) do
    local j = first[ev]
    if j then -- a recurring event with no occurrence has no date to list
      local _, _, time = s.model:span(ev) -- start time in the display time zone, like the date
      items[#items + 1] = {
        text = string.format("%s %s%s%s", date.format(j), time or "", ev.rrule and "↻" or "", oneline(ev.title)),
        user_data = { id = ev.id, date = date.format(j), calendar = ev.calendar },
      }
    end
  end
  vim.fn.setqflist({}, " ", { title = "Calendric: " .. pattern, items = items })
  s.search = { pattern = pattern, dir = 1 }
  pcall(function()
    vim.v.hlsearch = 1
  end)
  require("calendric.render").draw(s)
  vim.cmd("copen")
  -- Entries have no file position so the default <CR> does nothing; move the calendar cursor to the selected event's date instead
  vim.keymap.set("n", "<CR>", function()
    local item = vim.fn.getqflist()[vim.fn.line(".")]
    local d = item and type(item.user_data) == "table" and item.user_data.date
    local cur = require("calendric").session
    local j = d and date.parse_iso(d)
    if not (j and cur and cur.win and vim.api.nvim_win_is_valid(cur.win)) then
      return vim.cmd("normal! \r")
    end
    -- The event may have moved (date/calendar) or been deleted after the list was built: use where it is now
    local id = item.user_data.id
    local ev = id and (cur.store:get(id) or (cur.store:all_events() and cur.store:get(id)))
    if id and not ev then
      return vim.notify("calendric: event no longer exists; search again", vim.log.levels.WARN)
    end
    -- Don't jump to an empty date if the event belongs to a calendar hidden after the list was built (§6.7)
    local cal = ev and ev.calendar or item.user_data.calendar
    if cal and not cur.store:is_visible(cal) then
      return vim.notify(string.format("calendric: calendar '%s' is hidden", cur.store:info(cal).title), vim.log.levels.WARN)
    end
    if ev then
      j = require("calendric.search").first_day(cur.model, ev)
      if not j then
        return vim.notify("calendric: event has no occurrence; search again", vim.log.levels.WARN)
      end
    end
    vim.api.nvim_set_current_win(cur.win)
    goto_jdn(cur, j)
  end, { buffer = 0, desc = "calendric: jump to event date" })
end

-- ===== Details / reload =====
--- Show the selected event's details in a float
function M.detail()
  local s = session()
  if not s then
    return
  end
  pick_event(s, function(ev)
    local o = require("calendric.config").options
    local lines = require("calendric.view.day").detail(s.model, s.store, ev, { local_tz = require("calendric.tz").local_zone(), extra_timezones = o.extra_timezones })
    local width = 10
    for _, l in ipairs(lines) do
      width = math.max(width, vim.fn.strdisplaywidth(l))
    end
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local win = vim.api.nvim_open_win(buf, false, {
      relative = "win",
      win = s.win,
      width = math.min(width, math.max(1, vim.api.nvim_win_get_width(s.win) - 2)),
      height = math.min(#lines, math.max(1, vim.api.nvim_win_get_height(s.win) - 2)),
      row = 0,
      col = 0,
      style = "minimal",
      border = o.border,
      focusable = false,
    })
    vim.api.nvim_create_autocmd({ "CursorMoved", "BufLeave" }, {
      buffer = s.buf,
      once = true,
      callback = function()
        pcall(vim.api.nvim_win_close, win, true)
      end,
    })
  end)
end

--- Reload the store (R, :Calendric reload)
function M.reload()
  local s = session()
  if s then
    require("calendric.render").reload_all(s)
  end
end

-- Show the events in the current display zone: their dates/times in the model depend on it, so rebuild it
local function rezone(s)
  s.model.display_tz = require("calendric.tz").local_zone()
  s.model:clear()
  s.loaded, s.rec_loaded = {}, nil
  s.cursor.event_idx = nil
  require("calendric.render").draw(s)
  vim.notify("calendric: display time zone: " .. s.model.display_tz)
end

--- Temporarily change the display time zone (:Calendric timezone {zone}); with no zone, restore the configured/OS zone
function M.timezone(zone)
  local s = session()
  local tz = require("calendric.tz")
  if zone and zone ~= "" and not tz.exists(zone) then
    return err("unknown time zone: " .. zone)
  end
  tz.set_display_zone(zone ~= "" and zone or nil)
  if s then
    rezone(s)
  end
end

--- Detect the OS time zone again; if it changed, show the events in the new zone (unless another one is displayed temporarily)
function M.redetect_timezone()
  local tz = require("calendric.tz")
  tz.redetect(function()
    local s = session()
    if s and s.model.display_tz ~= tz.local_zone() then
      rezone(s)
    end
  end)
end

function M.close()
  require("calendric").close()
end

return M
