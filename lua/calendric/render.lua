-- Buffer/extmark output, namespace management, virtual scrolling
-- The buffer only holds three screens' worth of weeks (one buffer screen above + viewport + one buffer screen below).
-- When the cursor leaves the middle screen, the anchor week is moved to center on the cursor and everything is redrawn.
local highlight = require("calendric.highlight")
local date = require("calendric.date")
local cursor = require("calendric.cursor")
local layout = require("calendric.view.layout")
local month = require("calendric.view.month")

local M = {}

M.ns = vim.api.nvim_create_namespace("calendric")
M.ns_cursor = vim.api.nvim_create_namespace("calendric_cursor")
M.ns_sel = vim.api.nvim_create_namespace("calendric_sel")

local LOCK_WAIT_MS = 500 -- maximum time to wait for an external sync lock to be released (§6.4)
local LOCK_POLL_MS = 50

local function ensure_years(s, first, last)
  if not s.rec_loaded then -- recurring masters: one recurring.json per calendar
    s.rec_loaded = true
    local masters, errs = s.store:recurring_events()
    for _, ev in ipairs(masters) do
      s.model:add(ev)
    end
    for _, err in ipairs(errs) do
      vim.notify("calendric: " .. err, vim.log.levels.WARN)
    end
  end
  local waiting
  for y = (date.to_ymd(first)), (date.to_ymd(last)) do
    if not s.loaded[y] and s.store:is_locked(y) and (vim.uv.hrtime() - (s.lock_since or vim.uv.hrtime())) / 1e6 < LOCK_WAIT_MS then
      -- Under an external lock: don't block the screen; notify, then retry after a short interval (read anyway on timeout)
      s.lock_since = s.lock_since or vim.uv.hrtime()
      waiting = true
    elseif not s.loaded[y] then
      s.loaded[y] = true
      local events, errs = s.store:events_for_year(y, true, function(ev)
        return s.model:span(ev)
      end)
      for _, ev in ipairs(events) do
        -- Spans from the previous year's file come again with this year: re-adding them would rescan every day they cover
        if s.model.events[ev.id] ~= ev then
          s.model:add(ev)
        end
      end
      for _, err in ipairs(errs) do
        vim.notify("calendric: " .. err, vim.log.levels.WARN)
      end
      if #errs > 0 then
        s.failed = s.failed or {}
        s.failed[y] = true
      end
    end
  end
  s.model:expand_range(first, last) -- recurring occurrences are expanded only for months in the visible range
  if waiting then
    if not s.lock_retry then
      vim.notify("calendric: waiting for sync lock...")
      s.lock_retry = true
      vim.defer_fn(function()
        s.lock_retry = nil
        if require("calendric").session == s and vim.api.nvim_buf_is_valid(s.buf) then
          M.draw(s)
        end
      end, LOCK_POLL_MS)
    end
  else
    s.lock_since = nil
  end
end

M.ensure_years = ensure_years

-- Years whose files failed to load are read again (and warn again) once a draw no longer shows them,
-- so coming back to such a year warns again while redraws within it do not
local function forget_failed(s, first, last)
  local y1, y2 = date.to_ymd(first), date.to_ymd(last)
  for y in pairs(s.failed or {}) do
    if y < y1 or y > y2 then
      s.loaded[y], s.failed[y] = nil, nil
    end
  end
end

local function header_h(s)
  return s.view == "month" and M.HEADER_H or 0
end

-- Top line of the logical viewport (in the month view, below the 3 header lines), 0-based
local function topline(s)
  return vim.fn.getwininfo(s.win)[1].topline - 1 + header_h(s)
end

-- Week containing the current viewport top (or buffer line row), and the offset from its date line
local function top_week(s, row)
  local top = row or topline(s)
  for i = #s.weeks, 1, -1 do
    if s.weeks[i].row <= top then
      return { jdn = s.weeks[i].jdn, off = top - s.weeks[i].base }
    end
  end
end

-- Remember the logical top week of the month view. When the window grows, Neovim pulls topline up to fit
-- the short old buffer, so redraws (draw) keep the top week based on this value instead of the window's topline.
local function remember_top(s)
  if s.view == "month" and s.weeks then
    s.top = top_week(s)
  end
end

local function set_topline(s, row)
  local hh = header_h(s)
  local max = math.max(0, vim.api.nvim_buf_line_count(s.buf) - vim.api.nvim_win_get_height(s.win))
  local min = s.view == "month" and s.pad or 0 -- never show the blank padding above the first week
  vim.api.nvim_win_call(s.win, function()
    vim.fn.winrestview({ topline = math.min(math.max(row - hh, min), max) + 1 })
  end)
  remember_top(s)
  M.update_header(s)
end

-- Month view weekday header: a 3-line box (top border, weekdays, separator). Rather than a separate window (which shows the scrollbar too) or winbar (1 line),
-- it is drawn over the top 3 lines of the main window (topline..topline+2) with overlay virt_text. So the logical viewport of the month view
-- starts at topline + HEADER_H (set_topline/topline absorb the offset), and the header is re-applied on every scroll.
local HEADER_H = 3
M.HEADER_H = HEADER_H
M.ns_header = vim.api.nvim_create_namespace("calendric_header")

--- Logical viewport height excluding the header and the bottom detail panel
local function view_height(s)
  local h = vim.api.nvim_win_get_height(s.win) - (s.panel_h or 0)
  return s.view == "month" and math.max(1, h - HEADER_H) or h
end
M.view_height = view_height

-- First buffer line covered by the bottom detail panel (0-based, panel top border). nil if there is no bottom panel
local function bottom_row(s)
  if s.panel_h then
    local info = vim.fn.getwininfo(s.win)[1]
    return info.topline - 1 + info.height - s.panel_h
  end
end

--- Body display width: window width minus the number/sign/fold columns (textoff)
local function text_width(s)
  return vim.api.nvim_win_get_width(s.win) - vim.fn.getwininfo(s.win)[1].textoff
end

-- Apply CalendricBorder to border characters (U+2500~257F, UTF-8 E2 94/95 xx)
local BORDER_PAT = "\226[\148\149][\128-\191]"

-- Color borders only on visible lines with ephemeral extmarks. Cursor/selection extmarks have higher priority and draw on top
local ns_border = vim.api.nvim_create_namespace("calendric_border")
local accents = {} -- [buf] = { [row] = { hl... } } (apply_hls)
vim.api.nvim_set_decoration_provider(ns_border, {
  on_win = function(_, _, buf)
    return vim.bo[buf].filetype == "calendric"
  end,
  on_line = function(_, _, buf, row)
    local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
    for pos in line:gmatch("()" .. BORDER_PAT) do
      vim.api.nvim_buf_set_extmark(buf, ns_border, row, pos - 1, { end_col = pos + 2, hl_group = "CalendricBorder", ephemeral = true })
    end
    for _, h in ipairs(accents[buf] and accents[buf][row] or {}) do
      vim.api.nvim_buf_set_extmark(buf, ns_border, row, h.col, { end_col = h.end_col, hl_group = h.group, priority = h.priority, ephemeral = true })
    end
  end,
})

-- Apply view highlights. Entries with a priority (event accent cells) are drawn like borders, with ephemeral extmarks on visible lines only (cuts redraw cost)
local function apply_hls(s, hls)
  vim.api.nvim_buf_clear_namespace(s.buf, M.ns, 0, -1)
  local acc = {}
  for _, h in ipairs(hls) do
    if h.priority then
      acc[h.row] = acc[h.row] or {}
      table.insert(acc[h.row], h)
    else
      vim.api.nvim_buf_set_extmark(s.buf, M.ns, h.row, h.col, { end_col = h.end_col, hl_group = h.group })
    end
  end
  accents[s.buf] = acc
end

-- Split text into border characters and the rest as virt_text chunks
local function border_chunks(chunks, text, base)
  local pos = 1
  while pos <= #text do
    local b = text:find(BORDER_PAT, pos)
    if b ~= pos then
      chunks[#chunks + 1] = { text:sub(pos, (b or #text + 1) - 1), base }
      pos = b or #text + 1
    else
      chunks[#chunks + 1] = { text:sub(pos, pos + 2), "CalendricBorder" }
      pos = pos + 3
    end
  end
end

-- Detail panel contents drawn as an overlay (month view right panel, bottom panel of all views): events on the cursor date. Scrolls to the top when the date changes.
-- cur: set of event ids to emphasize
local function overlay_panel(s, cur)
  local day = require("calendric.view.day")
  local j = cursor.jdn(s.cursor)
  if s.panel_day ~= j then
    s.panel_day, s.panel_top = j, 0
  end
  local p, rows
  if s.panel_h then -- bottom: full window width, top/bottom borders
    p = day.panel(s.model, j, text_width(s) - 1, nil)
    p.bottom, rows = true, s.panel_h - 2
  else
    p = day.panel(s.model, j, s.panel_w, nil)
    rows, p.col = view_height(s), s.grid_w
  end
  p.max = math.max(0, #p.lines - rows)
  p.top = math.max(0, math.min(s.panel_top or 0, p.max))
  p.rows, p.cur = rows, cur
  s.panel = p
end

-- Month view detail panel contents. Emphasis: only the event picked with Tab (none if nothing is picked)
local function month_panel(s)
  if not (s.panel_w or s.panel_h) then
    s.panel = nil
    return
  end
  local evs = s.model:events_on(cursor.jdn(s.cursor))
  overlay_panel(s, require("calendric.view.day").emphasis({ evs[s.cursor.event_idx or 0] }))
end

-- Overlay chunks of panel line k (width p.width). Emphasized events: the whole block gets a background box, the title an underline
local function panel_chunks(p, k)
  local text = layout.fit(p.lines[k] or "", p.width)
  local tev, owner = p.titles[k], p.owners[k]
  local block = owner and p.cur[owner.id] and "CalendricPanelBlock" or nil
  if tev then
    local t = text:gsub("%s+$", "")
    return { { t, highlight.for_event(tev, block and "CalendricPanelTitleCursor" or "CalendricPanelTitle") }, { text:sub(#t + 1), block } }
  end
  return { { text, block } }
end

-- Draw the bottom detail panel as an overlay on the bottom panel_h lines of the window (column title on the top border, body, bottom border)
local function paint_bottom_panel(s)
  local p, first = s.panel, bottom_row(s)
  p.row0 = first
  local line, bar = layout.char("─"), layout.char("│")
  local label = line .. " 상세 "
  local head = layout.corner("┌") .. label .. string.rep(line, p.width - vim.fn.strdisplaywidth(label)) .. layout.corner("┐")
  local nlines = vim.api.nvim_buf_line_count(s.buf)
  local function put(row, chunks)
    if row >= nlines then -- right after a buffer replacement, before topline is adjusted (redrawn soon)
      return
    end
    vim.api.nvim_buf_set_extmark(s.buf, M.ns_header, row, 0, { virt_text = chunks, virt_text_pos = "overlay", virt_text_win_col = 0 })
  end
  put(first, { { head, "CalendricBorder" } })
  for i = 1, p.rows do
    local chunks = { { bar, "CalendricBorder" } }
    vim.list_extend(chunks, panel_chunks(p, i + p.top))
    chunks[#chunks + 1] = { bar, "CalendricBorder" }
    put(first + i, chunks)
  end
  put(first + p.rows + 1, { { layout.corner("└") .. string.rep(line, p.width) .. layout.corner("┘"), "CalendricBorder" } })
end

-- Draw the month view detail panel as an overlay to the right of the grid on buffer lines first..last (0-based, visible lines below the header)
local function paint_month_panel(s, first, last)
  local p, nlines = s.panel, vim.api.nvim_buf_line_count(s.buf)
  for row = first, math.min(last, nlines - 1) do
    local chunks
    if row == nlines - 1 then -- grid bottom border: cover from the grid's right corner
      chunks = { { layout.char("┴") .. string.rep(layout.char("─"), p.width) .. layout.corner("┘"), "CalendricBorder" } }
    else
      chunks = panel_chunks(p, row - first + 1 + p.top)
      chunks[#chunks + 1] = { layout.char("│"), "CalendricBorder" }
    end
    vim.api.nvim_buf_set_extmark(s.buf, M.ns_header, row, 0, { virt_text = chunks, virt_text_pos = "overlay", virt_text_win_col = s.grid_w - (row == nlines - 1 and 1 or 0) })
  end
end

function M.update_header(s)
  if not (s.win and vim.api.nvim_win_is_valid(s.win) and vim.api.nvim_buf_is_valid(s.buf)) then
    return
  end
  vim.api.nvim_buf_clear_namespace(s.buf, M.ns_header, 0, -1)
  if s.panel and s.panel.bottom then
    paint_bottom_panel(s)
  end
  if s.view ~= "month" then
    return
  end
  local opts = require("calendric.config").options
  local lines, hls = month.header_lines(s.grid_w or text_width(s), opts.week_start, opts.hide_weekend)
  local p = s.panel and not s.panel.bottom and s.panel
  if p then -- right detail panel columns: top border, column title, separator
    local bar, right = string.rep(layout.char("─"), p.width), layout.char("┤")
    local cut = -#right - 1 -- drop the grid's right corner
    lines[1] = lines[1]:sub(1, cut) .. layout.char("┬") .. bar .. layout.corner("┐")
    lines[2] = lines[2] .. layout.fit(" 상세", p.width) .. layout.char("│")
    lines[3] = lines[3]:sub(1, cut) .. layout.char("┼") .. bar .. right
  end
  local top = vim.fn.getwininfo(s.win)[1].topline - 1
  for i, line in ipairs(lines) do
    local row = top + i - 1
    if row >= vim.api.nvim_buf_line_count(s.buf) then
      break
    end
    local chunks, pos = {}, 0
    if i == 2 then
      for _, h in ipairs(hls) do
        border_chunks(chunks, line:sub(pos + 1, h.col), "CalendricHeader")
        chunks[#chunks + 1] = { line:sub(h.col + 1, h.end_col), h.group or "CalendricHeader" }
        pos = h.end_col
      end
    end
    border_chunks(chunks, line:sub(pos + 1), i == 2 and "CalendricHeader" or "CalendricBorder")
    vim.api.nvim_buf_set_extmark(s.buf, M.ns_header, row, 0, { virt_text = chunks, virt_text_pos = "overlay", virt_text_win_col = 0 })
  end
  if p then
    paint_month_panel(s, top + HEADER_H, vim.fn.getwininfo(s.win)[1].botline - 1)
  end
  -- Show the month as `26 Oct 2026` in the first cell of the first visible date line (the next week if the top has scrolled below its date line)
  local tw = top_week(s)
  if tw and s.widths and s.anchor then
    local idx = (tw.jdn - s.anchor) / 7 + 1 + (tw.off > 0 and 1 or 0)
    local wk = s.weeks[idx]
    local j = wk and month.first_day_jdn(wk.jdn, opts.week_start, opts.hide_weekend)
    if j and j >= date.MIN_JDN and j <= date.MAX_JDN then
      local label, dl = month.fit_first_day_label(wk.jdn, opts.week_start, opts.hide_weekend, s.widths[1] - 1)
      local text = " " .. layout.fit(label, s.widths[1] - 1)
      -- Day numbers use weekday/Sat/Sun/today colors, month/year use CalendricMonth
      local g = j == date.today() and "CalendricToday" or highlight.weekday_group(date.weekday(j)) or "CalendricDay"
      dl = dl > 0 and math.min(dl, #text - 1) + 1 or 0
      -- The overlay hides the cursor/selection highlight of the first cell, so layer CalendricCursor/CalendricSelected when it is in this cell
      local on_cursor = s.cursor and cursor.jdn(s.cursor) == j
      local over = on_cursor and "CalendricCursor" or s.vis and require("calendric.select").cover(s)[j] and "CalendricSelected"
      local function hl(group)
        return over and { group, over } or group
      end
      vim.api.nvim_buf_set_extmark(s.buf, M.ns_header, wk.base, 0, { virt_text = { { text:sub(1, dl), hl(g) }, { text:sub(dl + 1), hl("CalendricMonth") } }, virt_text_pos = "overlay", virt_text_win_col = 1 })
    end
  end
end

-- Month view blank padding above the first week, in window heights. Moving the anchor (virtual scrolling) moves the
-- kept top week to another buffer line; Neovim reports any topline change to the UI as a scroll (win_viewport
-- scroll_delta) even when the text on screen stays the same, and GUIs with smooth scrolling animate it. So the padding
-- absorbs the move and the top week keeps its buffer line. Only when the padding runs out (or grows past twice this)
-- is it reset, with one topline jump.
local PAD_SCREENS = 20

-- Prepend n blank lines to a month.build result, shifting all its rows
local function pad_rows(r, n)
  local lines = {}
  for i = 1, n do
    lines[i] = ""
  end
  r.lines = vim.list_extend(lines, r.lines)
  for _, h in ipairs(r.hls) do
    h.row = h.row + n
  end
  for _, p in pairs(r.pos) do
    p.row = p.row + n
  end
  r.weeks = vim.tbl_map(function(wk) -- copies: r.hit still reads the unshifted weeks
    return { jdn = wk.jdn, row = wk.row + n, base = wk.base + n, height = wk.height }
  end, r.weeks)
  local hit = r.hit
  r.hit = function(row, col)
    return hit(row - n, col)
  end
end

M.NOW_TICK_MS = 10000 -- how often an open week/day view checks whether the current time slot changed

-- Current time slot (date + slot index) of wall-clock epoch now: the week/day views redraw only when it changes
local function now_key(s, now)
  return math.floor(now / 86400) .. ":" .. math.floor(now % 86400 / 60 / s.slot_minutes)
end

local function stop_now_timer(s)
  if s.now_timer and not s.now_timer:is_closing() then
    s.now_timer:stop()
    s.now_timer:close()
  end
  s.now_timer = nil
end

--- Now-timer tick: redraw the week/day view when the current time slot (or date) moved since the last draw
function M.tick_now(s)
  if s.view == "month" or not (vim.api.nvim_win_is_valid(s.win) and vim.api.nvim_win_get_buf(s.win) == s.buf) then
    return
  end
  local tz = require("calendric.tz")
  if now_key(s, (tz.to_local(tz.local_zone(), os.time()))) ~= s.now_key then
    M.draw(s)
  end
end

--- Full redraw (text + highlight extmarks), then update the virtual cursor.
--- Keeps the viewport's top week; on the first draw, or if the top week is not in the new buffer, puts the first week of the cursor's month at the top.
--- Month view: the top week goes on buffer line `at` (logical top), by default its current line (the current top line if it was not in
--- the buffer), so the redraw needs no topline change.
function M.draw(s, at)
  if not (vim.api.nvim_buf_is_valid(s.buf) and vim.api.nvim_win_is_valid(s.win)) then
    return -- the calendar was closed (e.g. while its edit window stayed open)
  end
  layout.sync_ambiwidth()
  if s.view ~= "month" then
    return M.draw_grid(s)
  end
  stop_now_timer(s)
  local opts = require("calendric.config").options
  local ws = opts.week_start
  vim.wo[s.win].winbar = ""
  -- Detail panel: free pw cells on the right (including the border) and narrow the grid, or if too narrow, free panel_h lines at the bottom.
  -- The panel is drawn as an overlay by update_header
  local width = text_width(s)
  s.panel, s.panel_w, s.panel_h = nil, nil, nil
  if s.panel_on then
    local day = require("calendric.view.day")
    s.panel_w, s.panel_h = day.panel_place(width, day.PANEL_RATIO_WIDE, view_height(s), opts.day_detail_min_width)
  end
  width = width - (s.panel_w or 0)
  local height = view_height(s)
  -- Per-week heights are at least the base height, so a week count based on the base height covers three screens with room to spare
  local wps = layout.weeks_per_screen(height, layout.cell_height(height, opts.cell_height))
  local cj = cursor.jdn(s.cursor)
  local cwk = date.week_start(cj, ws)
  local top = s.weeks and (s.top or top_week(s))

  local old_anchor = s.anchor
  local idx = s.anchor and (cwk - s.anchor) / 7
  if not idx or s.wps ~= wps or idx < wps or idx >= 2 * wps then
    s.anchor = cwk - 7 * math.floor(3 * wps / 2)
  end
  s.wps = wps
  local nweeks = 3 * wps
  forget_failed(s, s.anchor, s.anchor + 7 * nweeks)
  ensure_years(s, s.anchor, s.anchor + 7 * nweeks)
  local y, m = date.to_ymd(cj)
  local keep = top and top.jdn >= s.anchor and top.jdn < s.anchor + 7 * nweeks
  local top_jdn = keep and top.jdn or date.week_start(date.ymd(y, m, 1), ws)

  local r = month.build({
    model = s.model,
    store = s.store,
    today = date.today(),
    anchor = s.anchor,
    nweeks = nweeks,
    width = width,
    height = height,
    week_start = ws,
    hide_weekend = opts.hide_weekend,
    cell_height = opts.cell_height,
    hit = M.hit(s),
  })
  local function week_at(weeks, anchor, jdn)
    return weeks[(jdn - anchor) / 7 + 1]
  end
  local w = week_at(r.weeks, s.anchor, top_jdn) or week_at(r.weeks, s.anchor, cwk)
  local off = keep and top.off or 0
  local old = keep and s.weeks and week_at(s.weeks, old_anchor, top.jdn)
  local row = at or (old and old.base + off) or (s.weeks and topline(s))
  local pad = row and row - (w.base + off)
  local pad0 = PAD_SCREENS * vim.api.nvim_win_get_height(s.win)
  if not pad or pad < 0 or pad > 2 * pad0 then
    pad = pad0
  end
  pad_rows(r, pad)
  s.pad = pad
  vim.bo[s.buf].modifiable = true
  vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, r.lines)
  vim.bo[s.buf].modifiable = false
  apply_hls(s, r.hls)
  s.pos, s.weeks, s.hit_at, s.widths, s.grid_w = r.pos, r.weeks, r.hit, r.widths, width
  s.locate = function(j)
    return r.pos[j]
  end
  set_topline(s, w.base + pad + off) -- w is from the unpadded r.weeks
  M.place_cursor(s)
end

--- Search match highlight function (nil after `:nohlsearch`). Compiled at each draw so it follows the current
--- 'ignorecase'/'smartcase' like n/N; s.hl_ic records the case mode drawn
function M.hit(s)
  -- Remember a :nohlsearch seen by the calendar so a later search in another buffer (which turns v:hlsearch back on)
  -- does not bring back the cleared calendar highlight; a new calendar search replaces s.search
  if s.search and vim.v.hlsearch == 0 then
    s.search.cleared = true
  end
  s.hl_on = s.search ~= nil and not s.search.cleared and vim.v.hlsearch == 1
  if s.hl_on then
    local search = require("calendric.search")
    local match
    match, s.hl_ic = search.compile(s.search.pattern)
    return function(ev)
      return search.matches(match, ev)
    end
  end
end

local function grid_key(s)
  local j = cursor.jdn(s.cursor)
  local key = { s.view, s.view == "week" and date.week_start(j, require("calendric.config").options.week_start) or j, s.cursor.event_idx or 0 }
  if s.view == "day" or s.panel_on then -- redraw: the renderer clamps overlap lane numbers to the range, and the detail panel follows the cursor date/cell
    vim.list_extend(key, { j, s.cursor.slot or "", s.cursor.lane or "" })
  end
  return table.concat(key, "|")
end

--- Full redraw of the week/day views
function M.draw_grid(s)
  local opts = require("calendric.config").options
  local tz = require("calendric.tz")
  local cj = cursor.jdn(s.cursor)
  local wk = date.week_start(cj, opts.week_start)
  local first, last = cj, cj
  if s.view == "week" then
    -- With weekends hidden, Friday counts the events of the following Sunday, which is in the next week if weeks start on Sunday
    first, last = wk, wk + (opts.hide_weekend and opts.week_start == 0 and 7 or 6)
  end
  forget_failed(s, first, last)
  ensure_years(s, first, last)
  local zone = tz.local_zone()
  local now = (tz.to_local(zone, os.time()))
  if s.panel_day ~= cj then -- scroll the detail panel to the top when the date changes
    s.panel_day, s.panel_top = cj, 0
  end
  s.panel, s.panel_w, s.panel_h = nil, nil, nil
  if s.panel_on then
    local day = require("calendric.view.day")
    local side_w = text_width(s) - (1 + #opts.extra_timezones) * 6 -- excluding the time scale columns
    s.panel_w, s.panel_h = day.panel_place(side_w, s.view == "day" and day.PANEL_RATIO or day.PANEL_RATIO_WIDE, vim.api.nvim_win_get_height(s.win) - 1, opts.day_detail_min_width)
  end
  local o = {
    model = s.model,
    store = s.store,
    today = date.today(),
    cursor = s.cursor,
    width = text_width(s),
    week_start = opts.week_start,
    hide_weekend = opts.hide_weekend,
    slot_minutes = opts.slot_minutes,
    height = vim.api.nvim_win_get_height(s.win) - 1 - (s.panel_h or 0), -- the column header (winbar) takes one line
    day_start = opts.day_start,
    day_end = opts.day_end,
    day_detail_min_width = opts.day_detail_min_width,
    panel_width = s.panel_w,
    panel_top = s.panel_top,
    local_tz = zone,
    extra_timezones = opts.extra_timezones,
    now = now,
    hit = M.hit(s),
  }
  local r = (s.view == "week" and require("calendric.view.week") or require("calendric.view.day")).build(o)
  local top = vim.fn.getwininfo(s.win)[1].topline -- restore the topline that replacing the whole buffer pulls up
  if s.panel_h then -- blank lines covered by the bottom panel overlay (so the last calendar line can be scrolled into view)
    for _ = 1, math.max(s.panel_h, vim.api.nvim_win_get_height(s.win) - #r.lines) do
      r.lines[#r.lines + 1] = ""
    end
  end
  vim.bo[s.buf].modifiable = true
  vim.api.nvim_buf_set_lines(s.buf, 0, -1, false, r.lines)
  vim.bo[s.buf].modifiable = false
  apply_hls(s, r.hls)
  vim.wo[s.win].winbar = r.header
  M.update_header(s)
  s.locate, s.range, s.hit_at, s.slot_minutes = r.locate, r.range, r.hit, r.slot_minutes
  s.nav, s.events_at, s.panel = r.nav, r.events_at, r.panel
  if s.panel_h then
    overlay_panel(s, r.emphasis)
  end
  local id = s.view .. (s.view == "week" and wk or "")
  if s.grid_id ~= id then
    s.grid_id = id
    set_topline(s, 0)
  else
    set_topline(s, top - 1)
  end
  s.grid_key = grid_key(s)
  s.now_key = now_key(s, now)
  if not s.now_timer then -- keep the current time slot moving while the week/day view stays open (no cursor movement needed)
    s.now_timer = vim.uv.new_timer()
    s.now_timer:start(M.NOW_TICK_MS, M.NOW_TICK_MS, vim.schedule_wrap(function()
      M.tick_now(s)
    end))
  end
  M.place_cursor(s)
end

-- Rendering fits the window width, so horizontal scroll must always be 0. If the window briefly narrows (:vsplit etc.), Neovim moves
-- leftcol to keep the cursor visible and leaves it, pushing the body (except the header overlay) left. Restore only when the current line fits in the window width
-- (restoring right after narrowing, before the redraw, gets moved again by Neovim).
local function reset_leftcol(s)
  vim.api.nvim_win_call(s.win, function()
    if vim.fn.winsaveview().leftcol > 0 and vim.fn.strdisplaywidth(vim.api.nvim_get_current_line()) <= vim.api.nvim_win_get_width(0) - vim.fn.getwininfo(s.win)[1].textoff then
      vim.fn.winrestview({ leftcol = 0 })
    end
  end)
end

-- Cursor lane passed to locate: all-day row/overlap lane in the day view, all-day row only in the week view (time slots use the whole cell)
local function lane_of(s, c)
  if s.view == "day" then
    return c.lane or 1
  end
  return s.view == "week" and c.slot == nil and (c.lane or 1) or nil
end

--- Update only the virtual cursor extmark (no text redraw)
function M.place_cursor(s)
  if not vim.api.nvim_buf_is_valid(s.buf) then
    return -- the calendar was closed
  end
  -- State saved by :mksession (sessionoptions=globals)
  vim.g.Calendric_state = vim.json.encode({ view = s.view, date = s.cursor.date, slot = s.cursor.slot })
  vim.api.nvim_buf_clear_namespace(s.buf, M.ns_cursor, 0, -1)
  vim.api.nvim_buf_clear_namespace(s.buf, M.ns_sel, 0, -1)
  local function mark(q)
    if q then
      vim.api.nvim_buf_set_extmark(s.buf, M.ns_sel, q.row, q.col, { end_col = q.end_col, hl_group = "CalendricSelected", priority = 4200 })
    end
  end
  for j, c in pairs(s.vis and require("calendric.select").cover(s) or {}) do
    if c.allday then
      mark(s.locate(j, nil)) -- month view: date cell, week/day views: all-day area cell
    end
    if s.view ~= "month" and c.t1 and s.locate(j, nil) then
      for m = s.range.first, s.range.last, s.slot_minutes do
        if m < c.t2 and m + s.slot_minutes > c.t1 then
          mark(s.locate(j, m))
        end
      end
    end
  end
  local p = s.locate(cursor.jdn(s.cursor), s.view ~= "month" and s.cursor.slot or nil, lane_of(s, s.cursor))
  if not p then
    return
  end
  local group = s.view == "month" and "CalendricCursor" or "CalendricCursorEvent" -- week/day views: keep event cell text from blending into the cursor background
  vim.api.nvim_buf_set_extmark(s.buf, M.ns_cursor, p.row, p.col, { end_col = p.end_col, hl_group = group, priority = 4300 })
  pcall(vim.api.nvim_win_set_cursor, s.win, { p.row + 1, p.col + 1 })
  reset_leftcol(s)
  if s.view == "month" and p.row < topline(s) then
    set_topline(s, p.row) -- native scrolling left the cursor on a line covered by the header
  end
  local br = bottom_row(s)
  if br and p.row >= br then
    set_topline(s, topline(s) + p.row - br + 1) -- line covered by the bottom detail panel
  end
  if s.view == "month" then
    month_panel(s)
    M.update_header(s) -- update the cursor highlight of the first-cell label overlay and the detail panel
  end
end

--- After cursor movement: update only the cursor if inside the middle screen; move the anchor and redraw when it reaches the buffer area boundary
function M.refresh(s)
  if s.view ~= "month" then
    if s.grid_key == grid_key(s) then
      return M.place_cursor(s)
    end
    return M.draw(s)
  end
  local j = cursor.jdn(s.cursor)
  local idx = (date.week_start(j, require("calendric.config").options.week_start) - s.anchor) / 7
  -- Cursor date line off screen (or inside 'scrolloff' at the bottom): bring its week fully into view by redrawing the
  -- buffer under an unchanged topline instead of letting Neovim scroll, which smooth-scrolling GUIs would animate
  local w = s.pos[j] and s.weeks[idx + 1]
  if w then
    local top, vh = topline(s), view_height(s)
    local so = vim.api.nvim_get_option_value("scrolloff", { win = s.win })
    local row = w.base < top and w.base or w.base > top + vh - 1 - so and math.min(w.base, w.base + w.height - vh) or nil
    if row then
      s.top = top_week(s, row)
      return M.draw(s, top)
    end
  end
  if s.pos[j] and idx >= s.wps and idx < 2 * s.wps then
    M.place_cursor(s)
  else
    M.draw(s)
  end
end

-- Put buffer line row at the logical top, then update the cursor. The month view redraws the buffer under the current
-- topline instead of scrolling, since Neovim reports a scroll to the UI and smooth-scrolling GUIs animate it
local function scroll_to(s, row)
  if s.view == "month" then
    s.top = top_week(s, math.max(row, s.weeks[1].row))
    return M.draw(s, topline(s))
  end
  set_topline(s, row)
  M.place_cursor(s)
end

--- Center the cursor's cell (month: week cell, others: cursor line) vertically in the window
function M.center(s)
  local p = s.locate(cursor.jdn(s.cursor), s.view ~= "month" and s.cursor.slot or nil, lane_of(s, s.cursor))
  if not p then
    return
  end
  local h = view_height(s)
  local size = 1
  if s.view == "month" then
    local w = s.weeks[(date.week_start(cursor.jdn(s.cursor), require("calendric.config").options.week_start) - s.anchor) / 7 + 1]
    p = { row = w and w.base or p.row }
    size = w and w.height or size
  end
  scroll_to(s, p.row + math.floor(size / 2) - math.floor(h / 2))
end

--- zz: month view puts the cursor week second from the top (one week visible above it); week/day views center the cursor
function M.scroll_cursor(s)
  if s.view ~= "month" then
    return M.center(s)
  end
  local i = (date.week_start(cursor.jdn(s.cursor), require("calendric.config").options.week_start) - s.anchor) / 7 + 1
  local w = s.weeks[i - 1] or s.weeks[i]
  if w then
    scroll_to(s, w.base)
  end
end

--- z<CR>/zt: the cursor week (week/day views: the cursor line) at the top
function M.scroll_cursor_top(s)
  local p = s.locate(cursor.jdn(s.cursor), s.view ~= "month" and s.cursor.slot or nil, lane_of(s, s.cursor))
  if s.view == "month" then
    local w = s.weeks[(date.week_start(cursor.jdn(s.cursor), require("calendric.config").options.week_start) - s.anchor) / 7 + 1]
    p = w and { row = w.base }
  end
  if p then
    scroll_to(s, p.row)
  end
end

--- Scroll the detail panel by n lines (positive: down). The calendar and cursor stay put
function M.scroll_panel(s, n)
  local top = math.max(0, math.min(s.panel.top + n, s.panel.max))
  if top ~= s.panel.top then
    s.panel_top = top
    if s.view == "month" or s.panel.bottom then
      s.panel.top = top
      M.update_header(s)
    else
      M.draw_grid(s)
    end
  end
end

--- Scroll the viewport by lines (positive: down). If the cursor is pushed off screen, move it to the nearest visible week.
function M.scroll(s, lines)
  set_topline(s, topline(s) + lines)
  local info = vim.fn.getwininfo(s.win)[1]
  local top, bot = info.topline - 1 + header_h(s), (bottom_row(s) or info.botline) - 1
  local cj = cursor.jdn(s.cursor)
  if s.view ~= "month" then
    -- Week/day views: keep the date, and if the cursor cell was pushed off screen, move it to the nearest visible cell (all-day row/time slot)
    local c = s.cursor
    local p = s.locate(cj, c.slot, lane_of(s, c))
    if p and (p.row < top or p.row > bot) then
      local best
      local function try(slot, lane)
        local q = s.locate(cj, slot, lane)
        if q and q.row >= top and q.row <= bot and (not best or math.abs(q.row - p.row) < math.abs(best.row - p.row)) then
          best = { row = q.row, slot = slot, lane = lane }
        end
      end
      for l = 1, s.nav and s.nav.allday_rows or 1 do
        try(nil, l)
      end
      for m = s.range.first, s.range.last, s.slot_minutes do
        try(m, nil)
      end
      if best then
        c.slot, c.lane, c.event_idx = best.slot, best.lane ~= 1 and best.lane or nil, nil
      end
    end
    return M.refresh(s)
  end
  local cwk = date.week_start(cj, require("calendric.config").options.week_start)
  local best
  for _, w in ipairs(s.weeks) do
    local j = w.jdn + (cj - cwk)
    if j >= date.MIN_JDN and j <= date.MAX_JDN and w.base >= top and w.base + w.height - 1 <= bot
      and (not best or math.abs(w.jdn - cwk) < math.abs(best.jdn - cwk))
    then
      best = w
    end
  end
  if best and best.jdn ~= cwk then
    s.cursor.date = date.format(best.jdn + (cj - cwk)) -- keep the same weekday column
  end
  M.refresh(s)
end

--- Refill the model with a file the store reloaded after an external change (year = year | "recurring" | nil for the whole calendar)
function M.reload(s, cal, year)
  local stale = {}
  local function collect(list, rec)
    for id, ev in pairs(list) do
      if ev.calendar == cal and not ev._occ and (not year or (year == "recurring") == (rec == true) and (rec or tonumber(ev.start:sub(1, 4)) == year)) then
        stale[#stale + 1] = id
      end
    end
  end
  collect(s.model.events, false)
  collect(s.model.masters, true)
  for _, id in ipairs(stale) do
    s.model:remove(id)
  end
  if type(year) == "number" then
    for _, ev in ipairs(s.store:load_year(cal, year) or {}) do
      s.model:add(ev)
    end
  elseif not year then -- the same events the loaded years were drawn from (earlier files, next year's file)
    for y in pairs(s.loaded) do
      for _, ev in ipairs((s.store:events_for_year(y, nil, function(e)
        return s.model:span(e)
      end))) do
        if ev.calendar == cal and s.model.events[ev.id] ~= ev then
          s.model:add(ev)
        end
      end
    end
  end
  if not year or year == "recurring" then
    for _, ev in ipairs(s.store:load_year(cal, "recurring") or {}) do
      s.model:add(ev)
    end
  end
  s.cursor.event_idx = nil
end

--- Re-read the store from scratch (:Calendric reload)
function M.reload_all(s)
  for _, cal in ipairs(s.store:calendars()) do
    s.store:forget(cal)
  end
  s.model:clear()
  s.loaded, s.rec_loaded = {}, nil
  s.cursor.event_idx = nil
  M.draw(s)
end

--- store.on_change handler: batch changes from the same tick and apply/redraw once
function M.on_store_change(s, cal, year)
  s.changed = s.changed or {}
  table.insert(s.changed, { cal, year })
  if #s.changed > 1 then
    return
  end
  vim.schedule(function()
    local list = s.changed
    s.changed = nil
    if not vim.api.nvim_buf_is_valid(s.buf) then
      return
    end
    for _, c in ipairs(list) do
      M.reload(s, c[1], c[2])
    end
    M.draw(s)
  end)
end

--- Redraw 30ms (debounced) after a window resize
function M.attach(s, group)
  s.timer = vim.uv.new_timer()
  vim.api.nvim_create_autocmd("WinScrolled", { -- keep the header at the top on native scrolling (wheel etc.) too
    group = group,
    pattern = tostring(s.win),
    callback = function()
      local e = vim.v.event[tostring(s.win)]
      if not (e and e.height ~= 0) then -- don't remember a topline pulled up by a resize
        remember_top(s)
      end
      if e and e.leftcol ~= 0 then
        reset_leftcol(s)
      end
      local row = vim.api.nvim_win_get_cursor(s.win)[1] - 1
      if s.view == "month" and vim.api.nvim_win_get_buf(s.win) == s.buf then
        local pad = s.pad or 0
        -- Not on a resize: it may also pull topline into the padding, but the redraw that follows restores the remembered top week
        if not (e and e.height ~= 0) and (row < pad or vim.fn.getwininfo(s.win)[1].topline - 1 < pad) then
          set_topline(s, 0) -- a native motion (:1, zb etc.) showed the blank padding: back to the first week
          if row < pad then
            M.place_cursor(s) -- and the native cursor back to the virtual cursor
          end
        elseif row < topline(s) then
          set_topline(s, row) -- native z<CR>/zt left the cursor line under the header: move it right below
        end
      end
      M.update_header(s)
    end,
  })
  vim.api.nvim_create_autocmd({ "WinResized", "VimResized", "OptionSet" }, {
    group = group,
    callback = function(ev)
      if ev.event == "OptionSet" then -- only when 'ambiwidth', or a window option affecting body width in this window, changed
        if ev.match ~= "ambiwidth" and not (vim.api.nvim_get_current_win() == s.win and vim.tbl_contains({ "number", "relativenumber", "signcolumn", "foldcolumn", "numberwidth" }, ev.match)) then
          return
        end
      elseif ev.event == "WinResized" and not vim.tbl_contains(vim.v.event.windows or {}, s.win) then
        return
      end
      s.timer:stop()
      s.timer:start(30, 0, vim.schedule_wrap(function()
        if vim.api.nvim_win_is_valid(s.win) and vim.api.nvim_win_get_buf(s.win) == s.buf then
          M.draw(s)
        end
      end))
    end,
  })
end

function M.detach(s)
  if s.watch then
    s.watch:stop()
  end
  if s.timer and not s.timer:is_closing() then
    s.timer:stop()
    s.timer:close()
  end
  stop_now_timer(s)
end

return M
