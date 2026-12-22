-- Week view (the day view shares build): all-day area + time slot grid
local date = require("calendric.date")
local layout = require("calendric.view.layout")
local highlight = require("calendric.highlight")
local month = require("calendric.view.month")
local tz = require("calendric.tz")

local M = {}

local DAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local KDAYS = { [0] = "일", "월", "화", "수", "목", "금", "토" }
local TZ_W = 5 -- width of the time scale column ("09:00")

local function minutes(hhmm)
  return hhmm and (hhmm:sub(1, 2) * 60 + hhmm:sub(4, 5)) or nil
end

--- Event text in the starting cell of a time slot (width avail): `09:30-10:15 Title` if it fits, otherwise `09:30 Title`.
--- Cells where adding the time would leave the title narrower than MIN_TITLE cells (or the whole title if shorter) show the title only.
--- loc: location appended as ` · location` when the whole fits (layout.with_location); nil to leave it out
local MIN_TITLE = 6
local function timed_text(info, title, avail, loc)
  local need = math.min(vim.fn.strdisplaywidth(title), MIN_TITLE)
  local t = info.time
  for _, label in ipairs({ info.time2 and info.time2 ~= t and (t .. "-" .. info.time2) or t, t }) do
    if avail - #label - 1 >= need then
      return label .. " " .. layout.fit(layout.with_location(title, loc, avail - #label - 1), avail - #label - 1)
    end
  end
  return layout.fit(layout.with_location(title, loc, avail), avail)
end

--- Location of a timed event block t for slot row i starting at minute m (slot length sm). t.title_row: row where its title was drawn.
--- A block taller than one row shows its location on its own in the row after its title (fitted to the width); a one-row block
--- appends it to the title line when it fits. Returns: location to append to the title line, location line text (nil if none)
local function block_location(t, m, sm, i)
  local loc = t.ev.location
  if type(loc) ~= "string" or not loc:find("%S") then
    return nil, nil
  end
  if t.t1 >= m or i == 0 then -- title row
    return t.t2 <= m + sm and loc or nil, nil
  end
  return nil, t.title_row == i - 1 and layout.oneline(loc) or nil
end

local function rule(l, m, r, widths)
  local segs, line = {}, layout.char("─")
  for i, w in ipairs(widths) do
    segs[i] = string.rep(line, w)
  end
  return layout.corner(l) .. table.concat(segs, layout.char(m)) .. layout.corner(r)
end

--- Date label `30(Thu)`: `12/30(Wed)` or `2027/1/3(Sun)` if the year/month differs from the reference date ref (labels use Korean weekday names)
local function day_label(j, ref)
  local y, m, d = date.to_ymd(j)
  local ry, rm = date.to_ymd(ref)
  return (y ~= ry and (y .. "/" .. m .. "/") or m ~= rm and (m .. "/") or "") .. d .. "(" .. KDAYS[date.weekday(j)] .. ")"
end

--- Period display of an all-day area item: only off-screen start/end dates, as `27(Fri) - 30(Thu)`, `- 30(Thu)`, `27(Fri) -`.
--- nil if both are visible. shown: set of visible dates, first/last: first/last visible day (basis for omitting year/month)
function M.period(s, e, shown, first, last)
  local a = not shown[s] and day_label(s, first)
  local b = not shown[e] and day_label(e, last)
  if a or b then
    return (a and (a .. " ") or "") .. "-" .. (b and (" " .. b) or "")
  end
end

--- Time zones of the time scale columns (display time zone + extra_timezones)
local function zones(opts)
  return vim.list_extend({ opts.local_tz }, opts.extra_timezones or {})
end

--- Time zone abbreviation (DST-aware) at UTC epoch utc (default: now)
function M.abbr(zone, utc)
  local ok, _, _, abbr = pcall(tz.to_local, zone, utc or os.time())
  return ok and abbr or zone
end

--- UTC epoch of wall-clock stamp ("YYYY-MM-DDTHH:MM") in zone. nil on failure
function M.stamp_utc(stamp, zone)
  local ok, utc = pcall(tz.to_utc, zone, (tz.parse_stamp(stamp)))
  return ok and utc or nil
end

--- opts: model, store, today (JDN), cursor, width, week_start, hide_weekend, slot_minutes (minutes|"auto"), height (window height when "auto"), day_start, day_end,
---       local_tz, extra_timezones, now (wall-clock epoch in the display time zone|nil), hit(ev)|nil,
---       panel_width (week view right detail panel width | nil), panel_top (the week view builds the panel here from the cursor date),
---       days (list of JDNs; the cursor date's week if omitted), allday ({items, ncol}; model:week if omitted),
---       col_header (column title line; day view), panel({width, lines = list of lines, titles = {line number -> event}|nil (title lines),
---       owners = {line number -> event}|nil (lines of each event block), top = scroll offset|nil}|nil; day view detail panel: the whole body below the column titles is one cell, shown from the line after the top-th)
--- cursor.lane: in the all-day area, the all-day row number (week/day views); in a time slot, the overlap lane number (day view) (nil = 1). Clamped here if out of range.
--- Returns { lines, hls, header(winbar), locate(jdn, slot, lane) -> {row, col, end_col}|nil, range = {first, last} (slot start minutes),
---        hit(row, col) -> { jdn, slot|nil (all-day area), lane|nil, ev|nil } | nil (0-based buffer line, display column; for the mouse),
---        events_at(jdn, slot, lane) -> events in that cell, nav = { allday_rows, lanes(jdn, slot) } (day view cursor movement),
---        panel = { top (offset clamped to range), max (max offset), rows (body line count), col (panel start display column) } | nil,
---        emphasis = set of event ids to emphasize in the detail panel }
function M.build(opts)
  local model, cj = opts.model, require("calendric.cursor").jdn(opts.cursor)
  local header_at = M.stamp_utc(date.format(cj) .. "T12:00", opts.local_tz)
  local days, items, weekend = opts.days, nil, {}
  if not days then
    local wk = date.week_start(cj, opts.week_start)
    local w = model:week(wk, opts.hide_weekend, true)
    days, items, weekend = {}, w.items, w.weekend
    for i, off in ipairs(w.cols) do
      days[i] = wk + off
    end
  else
    items = opts.allday
  end
  local ncol = #days
  local zs = zones(opts)
  local panel = opts.panel
  if not opts.days and opts.panel_width then -- week view right detail panel: events on the cursor date
    panel = require("calendric.view.day").panel(model, cj, opts.panel_width, opts.panel_top)
  end
  local widths = layout.columns(opts.width - #zs * (TZ_W + 1) - (panel and panel.width + 1 or 0), ncol)
  local all = {}
  for _ = 1, #zs do
    all[#all + 1] = TZ_W
  end
  vim.list_extend(all, widths)
  if panel then
    all[#all + 1] = panel.width
  end

  local bar = layout.char("│")
  local lines, hls, cpos = {}, {}, {}
  local cells = {} -- [row] = { {x1, x2, ci, ci2} } (display columns [x1, x2) )
  local function push(text)
    lines[#lines + 1] = text
    return #lines - 1
  end
  -- specs: { {text, group, ci, ci2}... } (tz columns, day columns (may be merged), panel, in order). The caller fits the text display width.
  local function row(specs)
    local r = #lines
    local parts, col = { bar }, #bar
    local cp, x, cl = {}, 1, {}
    for _, sp in ipairs(specs) do
      local w = vim.fn.strdisplaywidth(sp.text)
      cl[#cl + 1] = { x, x + w, sp.ci, sp.ci and (sp.ci2 or sp.ci) }
      x = x + w + 1
      if sp.segs then
        local bc = col
        for _, sg in ipairs(sp.segs) do
          if sg.group then
            hls[#hls + 1] = { row = r, col = bc, end_col = bc + #sg.text, group = sg.group }
          end
          if sg.accent then
            hls[#hls + 1] = highlight.accent(r, bc, bc + 1, sg.accent)
          end
          bc = bc + #sg.text
        end
      elseif sp.group then
        hls[#hls + 1] = { row = r, col = col, end_col = col + #sp.text, group = sp.group }
      end
      if sp.now then
        hls[#hls + 1] = { row = r, col = col, end_col = col + #sp.text, group = "CalendricNowEvent" }
      end
      if sp.lead then
        hls[#hls + 1] = highlight.accent(r, col, col + 1, sp.accent)
      end
      if sp.trail then
        hls[#hls + 1] = highlight.accent(r, col + #sp.text - 1, col + #sp.text, sp.accent)
      end
      for c = sp.ci or 1, sp.ci and (sp.ci2 or sp.ci) or 0 do
        cp[c] = { col = col, end_col = col + #sp.text }
      end
      parts[#parts + 1], col = sp.text, col + #sp.text
      parts[#parts + 1], col = bar, col + #bar
    end
    cpos[r], cells[r] = cp, cl
    push(table.concat(parts))
    return r
  end
  local blank = function(w)
    return string.rep(" ", w)
  end
  local function tz_cells(label_of, group_of)
    local out = {}
    for i = 1, #zs do
      out[i] = { text = layout.fit(label_of(i), TZ_W), group = group_of and group_of(i) }
    end
    return out
  end
  local pbody = {} -- body lines the detail panel is appended to (filled at the end of the build)
  local function with_panel(r)
    pbody[#pbody + 1] = r
    return r
  end

  push(rule("┌", "┬", "┐", all))
  if opts.col_header then
    local hdr = tz_cells(function(i)
      return M.abbr(zs[i], header_at)
    end)
    hdr[#hdr + 1] = { text = layout.fit(opts.col_header[1], widths[1]), group = "CalendricHeader" }
    if panel then
      hdr[#hdr + 1] = { text = layout.fit(opts.col_header[2], panel.width), group = "CalendricHeader" }
    end
    row(hdr)
    push(rule("├", "┼", "┤", all))
  end

  -- All-day area (grows by one line per lane)
  local starts, nlane = {}, 1
  for _, it in ipairs(items) do
    starts[it.lane] = starts[it.lane] or {}
    starts[it.lane][it.c1] = it
    nlane = math.max(nlane, it.lane)
  end
  local first_allday = #lines
  local shown = {}
  for _, j in ipairs(days) do
    shown[j] = true
  end
  local row_items = {} -- [row] = items by start column of the lane (all-day area)
  for l = 1, nlane do
    local specs = tz_cells(function(i)
      return (l == 1 and i == 1) and " 종일" or ""
    end)
    local ci = 1
    while ci <= ncol do
      local it, last = starts[l] and starts[l][ci], ci
      local text, group, w, accent, lead, trail
      if it then
        last = it.c2
        w = layout.span_width(widths, ci, last)
        local info = model.info[it.ev.id]
        text, lead, trail = month.item_text(it, w, nil, M.period(info.s, info.e, shown, days[1], days[ncol]))
        group = highlight.for_event(it.ev, opts.hit and opts.hit(it.ev) and "CalendricSearch" or highlight.event_group(opts.store:color(it.ev)))
        accent = highlight.for_event(it.ev, highlight.accent_group(opts.store:color(it.ev)))
      else
        w = widths[ci]
        text = blank(w)
      end
      specs[#specs + 1] = { text = text, group = group, ci = ci, ci2 = last, accent = accent, lead = lead, trail = trail }
      ci = last + 1
    end
    local r = with_panel(row(specs))
    row_items[r] = starts[l]
  end
  with_panel(push(rule("├", "┼", "┤", panel and vim.list_slice(all, 1, #all - 1) or all)))

  -- Time range: day_start~day_end by default, extended if events fall outside it
  local lo, hi = opts.day_start * 60, opts.day_end * 60
  local timed = {}
  for ci, j in ipairs(days) do
    local list = {}
    for _, ev in ipairs(model:events_on(j)) do
      local info = model.info[ev.id]
      if info.time and info.e == info.s then
        local t1 = minutes(info.time)
        local t2 = math.max(minutes(info.time2) or t1, t1 + 1)
        list[#list + 1] = { ev = ev, t1 = t1, t2 = t2 }
        lo, hi = math.min(lo, t1), math.max(hi, t2)
      end
    end
    -- Time-overlapping events get lanes (side-by-side vertical columns) per connected group
    local order = {}
    for k, t in ipairs(list) do
      order[k] = t
    end
    table.sort(order, function(a, b)
      return a.t1 ~= b.t1 and a.t1 < b.t1 or (a.t1 == b.t1 and a.t2 > b.t2)
    end)
    local lane_end, cl_end, group = {}, -1, {}
    for _, t in ipairs(order) do
      if t.t1 >= cl_end then
        lane_end, group = {}, {}
      end
      local l = 1
      while lane_end[l] and lane_end[l] > t.t1 do
        l = l + 1
      end
      lane_end[l] = t.t2
      t.lane, t.group = l, group
      group.n = math.max(group.n or 0, l)
      cl_end = t.t1 >= cl_end and t.t2 or math.max(cl_end, t.t2)
    end
    timed[ci] = list
  end
  local sm = opts.slot_minutes
  local nslots
  if sm == "auto" then
    -- Choose the step so slot rows fill the window height (24 rows if none): the smallest step that fits the range,
    -- and leftover rows widen the range backward (up to 24:00) → forward (from 00:00). Scrolls if even 60 minutes overflows.
    local avail = math.max(1, (opts.height or 24 + #lines + 1) - #lines - 1)
    local lo0
    for _, c in ipairs({ 10, 15, 20, 30, 60 }) do
      sm, lo0 = c, math.floor(lo / c) * c
      if math.ceil((hi - lo0) / c) <= avail then
        break
      end
    end
    lo = lo0
    nslots = math.max(1, math.ceil((hi - lo) / sm))
    local more = math.max(0, avail - nslots)
    local after = math.min(more, math.floor((1440 - lo) / sm) - nslots)
    nslots = nslots + math.max(0, after)
    local before = math.min(more - math.max(0, after), math.floor(lo / sm))
    lo, nslots = lo - before * sm, nslots + before
  else
    lo = math.floor(lo / sm) * sm
    nslots = math.max(1, math.ceil((hi - lo) / sm))
  end
  local now_slot
  local today_ci
  for ci, j in ipairs(days) do
    if j == opts.today then
      today_ci = ci
    end
  end
  if opts.now and today_ci and math.floor(opts.now / 86400) + date.EPOCH_JDN == opts.today then -- only on now's own date
    local m = math.floor(opts.now % 86400 / 60)
    local i = math.floor((m - lo) / sm)
    if i >= 0 and i < nslots then
      now_slot = i
    end
  end
  local stamp_day = date.format(cj)
  local slot_row, slot_at = {}, {} -- slot_at[row] = { m, evs[ci] }
  local slot_sub = {} -- ["slotrow:col"] = { {x1, x2, ev, lane} } (cells per overlap lane, display column offsets within the cell)
  local slot_lanes = {} -- ["slotrow:col"] = { [lane] = {b1, b2} } (byte offsets within the cell per overlap lane)
  local slot_cells = {} -- ["slotrow:col"] = { cell = event spanning the slot, nl = number of lanes drawn side by side }
  local slot_row_n = 0
  for i = 0, nslots - 1 do
    local m = lo + i * sm
    local hhmm = string.format("%02d:%02d", math.floor(m / 60), m % 60)
    local specs = tz_cells(function(k)
      if k == 1 then
        return hhmm
      end
      local c = tz.convert(stamp_day .. "T" .. hhmm, opts.local_tz, zs[k])
      return c and c:sub(12, 16) or ""
    end, function()
      return now_slot == i and "CalendricNow" or nil
    end)
    local slot_evs = {}
    slot_row_n = #lines
    for ci, j in ipairs(days) do
      local cell = {}
      for _, t in ipairs(timed[ci]) do
        if t.t1 < m + sm and t.t2 > m then
          cell[#cell + 1] = t
        end
      end
      local text, group, segs, accent = blank(widths[ci]), nil, nil, nil
      local now_cell = now_slot == i and ci == today_ci
      local nl = 0
      for _, t in ipairs(cell) do
        nl = math.max(nl, t.group.n)
      end
      local lw = nl > 1 and math.floor(widths[ci] / nl) or 0
      if lw >= 1 then
        -- Show overlapping events side by side, one lane each
        -- A lane can hold several non-overlapping events within one slot: show the earliest that starts in the slot, count the rest as (+N)
        local bylane, more = {}, {}
        local function start_key(t)
          return t.t1 >= m and t.t1 or math.huge
        end
        for _, t in ipairs(cell) do
          local b = bylane[t.lane]
          if b then
            more[t.lane] = (more[t.lane] or 0) + 1
          end
          if not b or start_key(t) < start_key(b) then
            bylane[t.lane] = t
          end
        end
        segs, text = {}, ""
        local sub, lpos = {}, {}
        local x, bx = 0, 0
        for l = 1, nl do
          local w = lw + (l <= widths[ci] - lw * nl and 1 or 0)
          local t = bylane[l]
          local seg = { text = blank(w), group = not t and now_cell and "CalendricNowSlot" or nil } -- empty lanes keep the current time slot background
          if t then
            seg.group = highlight.for_event(t.ev, opts.hit and opts.hit(t.ev) and "CalendricSearch" or highlight.event_group(opts.store:color(t.ev)))
            seg.accent = highlight.for_event(t.ev, highlight.accent_group(opts.store:color(t.ev))) -- left vertical bar
            local loc, loc_line = block_location(t, m, sm, i)
            if t.t1 >= m or i == 0 then
              local suffix = more[l] and (" (+" .. more[l] .. ")") or ""
              if w - 1 - #suffix < 1 then
                suffix = ""
              end
              seg.text = " " .. timed_text(model.info[t.ev.id], layout.title(t.ev), w - 1 - #suffix, loc) .. suffix
              t.title_row = i
            elseif loc_line and w >= 2 then
              seg.text = " " .. layout.fit(loc_line, w - 1)
            end
            sub[#sub + 1] = { x, x + w, t.ev, l }
          end
          lpos[l] = { bx, bx + #seg.text }
          segs[#segs + 1], text, x, bx = seg, text .. seg.text, x + w, bx + #seg.text
        end
        slot_evs[ci] = cell[1].ev
        slot_sub[slot_row_n .. ":" .. ci] = sub
        slot_lanes[slot_row_n .. ":" .. ci] = lpos
      elseif #cell > 0 then
        slot_evs[ci] = cell[1].ev
        local pick = cell[1]
        if j == cj and opts.cursor.slot == m and opts.cursor.event_idx then
          pick = cell[math.min(opts.cursor.event_idx, #cell)]
        end
        group = highlight.for_event(pick.ev, opts.hit and opts.hit(pick.ev) and "CalendricSearch" or highlight.event_group(opts.store:color(pick.ev)))
        accent = highlight.for_event(pick.ev, highlight.accent_group(opts.store:color(pick.ev))) -- left vertical bar
        local loc, loc_line = block_location(pick, m, sm, i)
        if pick.t1 >= m or i == 0 then -- title only in the start slot (the first slot if it starts outside the range)
          local suffix = #cell > 1 and (" (+" .. (#cell - 1) .. ")") or ""
          local avail = widths[ci] - 1
          local title = layout.title(pick.ev)
          if avail - #suffix < 1 then
            suffix = ""
          end
          text = " " .. timed_text(model.info[pick.ev.id], title, avail - #suffix, loc) .. suffix
          pick.title_row = i
        elseif loc_line and #cell == 1 and widths[ci] >= 2 then -- location line only when this cell shows nothing but the block
          text = " " .. layout.fit(loc_line, widths[ci] - 1)
        end
      end
      slot_cells[slot_row_n .. ":" .. ci] = { cell = cell, nl = segs and nl or 1 }
      if not group and not segs and now_cell then
        group = "CalendricNowSlot" -- current time slot: background only on today's column cells without events
      end
      -- Cells with events in the current time slot keep the event colors and get the CalendricNowEvent overlay (underline) instead
      specs[#specs + 1] = { text = text, group = group, ci = ci, segs = segs, accent = accent, lead = accent ~= nil, now = now_cell and #cell > 0 }
    end
    slot_row[i] = with_panel(row(specs))
    slot_at[slot_row[i]] = { m = m, evs = slot_evs }
  end
  push(rule("└", "┴", "┘", all))

  local header = { "%#CalendricHeader#" }
  for i = 1, #zs do
    header[#header + 1] = " " .. layout.fit(M.abbr(zs[i], header_at), TZ_W)
  end
  for ci, j in ipairs(days) do
    local g = highlight.weekday_group(date.weekday(j))
    local label = j >= date.MIN_JDN and j <= date.MAX_JDN and (DAYS[date.weekday(j)] .. " " .. select(3, date.to_ymd(j))) or ""
    -- Events only on the hidden weekend: their count after the Friday date, in the longest form that fits
    local extra
    local n, rest = weekend[ci], widths[ci] - #label
    for _, text in ipairs(n and { " +주말" .. n, " +" .. n, "+" .. n, "+" } or {}) do
      if vim.fn.strdisplaywidth(text) <= rest then
        extra = layout.fit(text, rest)
        break
      end
    end
    label = extra and label or layout.fit(label, widths[ci])
    if j == opts.today then
      -- Today: CalendricToday on the text only, so the underline does not extend into the padding
      local text = label:gsub("%s+$", "")
      header[#header + 1] = " %#CalendricToday#" .. text .. "%#CalendricHeader#" .. label:sub(#text + 1)
    else
      header[#header + 1] = (g and "%#" .. g .. "#" or "") .. " " .. label .. (g and "%#CalendricHeader#" or "")
    end
    if extra then
      header[#header + 1] = "%#CalendricWeekend#" .. extra .. "%#CalendricHeader#"
    end
  end
  if panel and not opts.col_header then
    header[#header + 1] = " 상세"
  end

  local index = {}
  for ci, j in ipairs(days) do
    index[j] = ci
  end
  local function hit(r, col)
    for _, c in ipairs(cells[r] or {}) do
      if c[3] and col >= c[1] and col < c[2] + 1 then
        local ci, x = c[3], c[1]
        -- For merged cells (all-day events), the clicked column decides the date
        for k = c[3], c[4] do
          ci = k
          if col < x + widths[k] + 1 then
            break
          end
          x = x + widths[k] + 1
        end
        local ev, lane
        if slot_at[r] then
          local subs = slot_sub[r .. ":" .. ci]
          if subs then
            -- Overlap lane cell: the event only when over a lane that has one (an empty lane has no event)
            for _, sb in ipairs(subs) do
              if col - x >= sb[1] and col - x < sb[2] then
                ev, lane = sb[3], sb[4]
              end
            end
          else
            ev = slot_at[r].evs[ci]
          end
        else
          for c1, it in pairs(row_items[r] or {}) do
            if ci >= c1 and ci <= it.c2 then
              ev = it.ev
            end
          end
          lane = r - first_allday + 1
        end
        if days[ci] < date.MIN_JDN or days[ci] > date.MAX_JDN then
          return nil
        end
        return { jdn = days[ci], slot = slot_at[r] and slot_at[r].m or nil, lane = lane, ev = ev }
      end
    end
  end
  local function slot_key(j, slot)
    local r = index[j] and slot_row[math.floor((slot - lo) / sm)]
    return r and (r .. ":" .. index[j])
  end
  local function lanes(j, slot)
    local sc = slot_cells[slot_key(j, slot) or ""]
    return sc and sc.nl or 1
  end
  -- Events in the cursor cell: the lane-th row in the all-day area, overlap lane `lane` in a time slot (the whole slot if there are no lanes)
  local function events_at(j, slot, lane)
    local ci, out = index[j], {}
    if not ci then
      return out
    end
    if not slot then
      for c1, it in pairs(row_items[first_allday + (lane or 1) - 1] or {}) do
        if ci >= c1 and ci <= it.c2 then
          out[#out + 1] = it.ev
        end
      end
      return out
    end
    local sc = slot_cells[slot_key(j, slot) or ""]
    for _, t in ipairs(sc and sc.cell or {}) do
      if sc.nl <= 1 or t.lane == (lane or 1) then
        out[#out + 1] = t.ev
      end
    end
    return out
  end

  local c = opts.cursor
  if c.lane then
    local n = c.slot == nil and nlane or lanes(cj, c.slot)
    c.lane = n > 1 and math.min(c.lane, n) or nil
  end
  -- Detail panel title emphasis: stronger for the cursor cell's events (or the picked event, if any)
  local evs
  if c.slot and not opts.days then -- week view time slot: the whole cell regardless of overlap lanes (the cursor cell basis used by actions)
    evs = vim.tbl_map(function(t)
      return t.ev
    end, (slot_cells[slot_key(cj, c.slot) or ""] or {}).cell or {})
  else
    evs = events_at(cj, c.slot, c.lane)
  end
  local cur = require("calendric.view.day").emphasis(evs, c.event_idx)
  local pinfo
  if panel then
    local max = math.max(0, #panel.lines - #pbody)
    pinfo = { top = math.max(0, math.min(panel.top or 0, max)), max = max, rows = #pbody, col = vim.fn.strdisplaywidth(lines[pbody[1] + 1]) }
    for k, r in ipairs(pbody) do
      local text, tev = layout.fit(panel.lines[k + pinfo.top] or "", panel.width), (panel.titles or {})[k + pinfo.top]
      local owner, col = (panel.owners or {})[k + pinfo.top], #lines[r + 1]
      local block = owner and cur[owner.id]
      if block then -- emphasized event: background box over the whole block, panel width
        hls[#hls + 1] = { row = r, col = col, end_col = col + #text, group = "CalendricPanelBlock" }
      end
      if tev then
        hls[#hls + 1] = { row = r, col = col, end_col = col + #(text:gsub("%s+$", "")), group = block and "CalendricPanelTitleCursor" or "CalendricPanelTitle" }
      end
      lines[r + 1] = lines[r + 1] .. text .. bar
    end
  end

  return {
    events_at = events_at,
    emphasis = cur,
    nav = { allday_rows = nlane, lanes = lanes },
    panel = pinfo,
    hit = hit,
    lines = lines,
    hls = hls,
    header = (table.concat(header):gsub("%s+$", "")),
    range = { first = lo, last = lo + (nslots - 1) * sm },
    slot_minutes = sm,
    locate = function(j, slot, lane)
      local ci = index[j]
      if not ci then
        return nil
      end
      local r = first_allday + (not slot and lane or 1) - 1
      if slot then
        r = slot_row[math.floor((slot - lo) / sm)]
      end
      local p = r and cpos[r] and cpos[r][ci]
      local lp = p and slot and lane and slot_lanes[r .. ":" .. ci]
      if lp and lp[lane] then
        return { row = r, col = p.col + lp[lane][1], end_col = p.col + lp[lane][2] }
      end
      return p and { row = r, col = p.col, end_col = p.end_col }
    end,
  }
end

return M
