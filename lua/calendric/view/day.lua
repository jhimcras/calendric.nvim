-- Day view: single-day timeline (one column of the week view grid) + detail panel
local date = require("calendric.date")
local recur = require("calendric.recur")
local tz = require("calendric.tz")
local highlight = require("calendric.highlight")
local layout = require("calendric.view.layout")
local week = require("calendric.view.week")

local M = {}

local DAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

local function hhmm_of(stamp)
  return stamp:match("T(%d%d:%d%d)")
end

--- Description lines, split at any line break (`\r\n`, `\r`, `\n`)
function M.desc_lines(desc)
  return vim.split(desc:gsub("\r\n?", "\n"), "\n", { plain = true })
end

--- Event detail lines: title, time (display time zone + extra time zones, plus the original tz if different), location, calendar, recurrence, tags, description
function M.detail(s_model, store, ev, opts)
  local info = s_model.info[ev.id]
  local cb = layout.checkbox(ev)
  local lines = { (cb ~= "" and cb .. " " or "") .. layout.oneline(ev.title) .. (ev.rrule and " ↻" or "") }
  local zone = opts.local_tz
  if info.time then
    -- A date-only end (written externally) has no time of its own: it ends at the start time, as in the edit buffer
    local function end_of(start, stop)
      return hhmm_of(stop) and stop or (stop:sub(1, 10) .. start:sub(11))
    end
    local de = end_of(info.ds, info.de)
    local t1, t2 = hhmm_of(info.ds), hhmm_of(de)
    -- d1/d2/multi: date prefixes for a multi-day range (default: display time zone dates)
    local function range(a, b, label, d1, d2, multi)
      d1, d2 = d1 or info.ds:sub(1, 10), d2 or info.de:sub(1, 10)
      if multi == nil then
        multi = info.e > info.s
      end
      return (multi and (d1 .. " ") or "") .. a .. ((b ~= a or d1 ~= d2) and ("-" .. (multi and (d2 .. " ") or "") .. b) or "") .. " " .. label
    end
    local at = week.stamp_utc(info.ds, zone) -- abbreviations follow the event's start time (DST)
    lines[#lines + 1] = range(t1, t2, week.abbr(zone, at))
    for _, z in ipairs(opts.extra_timezones or {}) do
      local a, b = tz.convert(info.ds, zone, z), tz.convert(de, zone, z)
      if a and b then
        local d1, d2 = a:sub(1, 10), b:sub(1, 10)
        local show_dates = d1 ~= d2 or d1 ~= info.ds:sub(1, 10) or d2 ~= info.de:sub(1, 10)
        lines[#lines + 1] = range(hhmm_of(a), hhmm_of(b), week.abbr(z, at), d1, d2, show_dates)
      end
    end
    if ev.tz and ev.tz ~= zone then
      local d1, d2 = ev.start:sub(1, 10), (ev["end"] or ev.start):sub(1, 10)
      lines[#lines + 1] = range(hhmm_of(ev.start), hhmm_of(end_of(ev.start, ev["end"] or ev.start)), week.abbr(ev.tz, at) .. " (" .. ev.tz .. ")", d1, d2, d2 > d1)
    end
  else
    lines[#lines + 1] = info.s == info.e and date.format(info.s) or (date.format(info.s) .. " ~ " .. date.format(info.e))
  end
  if type(ev.location) == "string" and ev.location:find("%S") then
    lines[#lines + 1] = "장소: " .. layout.oneline(ev.location)
  end
  lines[#lines + 1] = "캘린더: " .. store:info(ev.calendar or "").title
  if ev.rrule then
    lines[#lines + 1] = "반복: " .. recur.describe(ev.rrule)
  end
  if ev.tags and #ev.tags > 0 then
    lines[#lines + 1] = "tags: " .. layout.oneline(table.concat(ev.tags, ", "))
  end
  if ev.desc and ev.desc ~= "" then
    lines[#lines + 1] = "──────────"
    vim.list_extend(lines, M.desc_lines(ev.desc))
  end
  return lines
end

--- Lines wider than display width w, wrapped per character. Continuation lines align to the original line's indent (leading spaces, or for list lines
--- the column where the body starts after a marker like `-` or `1.`), and spaces at the start of a wrapped line are dropped. Tabs are expanded relative to the line start
function M.wrap(line, w)
  line = layout.expand_tabs(line)
  if vim.fn.strdisplaywidth(line) <= w then
    return { line }
  end
  local ind = line:match("^%s*[-*+]%s+") or line:match("^%s*%d+[.)]%s+") or line:match("^%s*")
  local pad = #ind < w and string.rep(" ", #ind) or ""
  local out, cur, used = {}, {}, 0
  -- Avoid calling vimscript per character for long descriptions: split ASCII lines by byte, and treat printable ASCII as width 1
  local chars = line:find("[\128-\255]") and vim.fn.split(line, "\\zs") or vim.split(line, "")
  for _, ch in ipairs(chars) do
    local b = #ch == 1 and ch:byte()
    local cw = b and (b >= 32 and b < 127 and 1 or vim.fn.strdisplaywidth(ch)) or vim.api.nvim_strwidth(ch)
    if used + cw > w and used > #pad then
      out[#out + 1] = table.concat(cur)
      cur, used = { pad }, #pad
    end
    if not (ch == " " and used == #pad and #out > 0) then
      cur[#cur + 1] = ch
      used = used + cw
    end
  end
  out[#out + 1] = table.concat(cur)
  return out
end

--- Detail panel contents: collects the detail text (desc) of the day's events (in list order). Each event has a title line (with the time for timed events)
--- followed by its desc, separated by blank lines. Events without a desc are skipped. Lines wider than w are wrapped with M.wrap
--- Returns: lines, titles (line number -> the event of that title line; every line of a wrapped title),
---          owners (line number -> the event whose block (title and desc lines) holds that line; nil for separators)
function M.panel_lines(model, list, w)
  local lines, titles, owners = {}, {}, {}
  local function add(l)
    vim.list_extend(lines, M.wrap(l, w))
  end
  for _, ev in ipairs(list) do
    if ev.desc and ev.desc:match("%S") then
      if #lines > 0 then
        lines[#lines + 1] = ""
      end
      local info, first = model.info[ev.id], #lines + 1
      local cb = layout.checkbox(ev)
      add((info.time and (info.time .. " ") or "") .. (cb ~= "" and cb .. " " or "") .. layout.oneline(ev.title))
      for k = first, #lines do
        titles[k] = ev
      end
      for _, l in ipairs(M.desc_lines(ev.desc)) do
        add(l)
      end
      for k = first, #lines do
        owners[k] = ev
      end
    end
  end
  return lines, titles, owners
end

--- Split the events of date j in day view order: all-day area (multi-day events, then all-day events), timed events (by start time)
local function split(model, j)
  local list = model:events_on(j)
  local spans, singles = {}, {}
  for _, ev in ipairs(list) do
    local info = model.info[ev.id]
    if info.e > info.s then
      spans[#spans + 1] = ev
    elseif not info.time then
      singles[#singles + 1] = ev
    end
  end
  local timed = {}
  for k, ev in ipairs(list) do
    local info = model.info[ev.id]
    if info.time and info.e == info.s then
      timed[#timed + 1] = { ev = ev, time = info.time, k = k }
    end
  end
  table.sort(timed, function(a, b)
    return a.time ~= b.time and a.time < b.time or (a.time == b.time and a.k < b.k)
  end)
  for k, t in ipairs(timed) do
    timed[k] = t.ev
  end
  return vim.list_extend(spans, singles), timed
end

--- Detail panel: fit the details of the events on date j (all-day area order, then timed events by start time) to panel width pw (including the right border).
--- top: scroll offset. Returns: the opts.panel format of week.build
function M.panel(model, j, pw, top)
  local allday, timed = split(model, j)
  local lines, titles, owners = M.panel_lines(model, vim.list_extend(vim.list_extend({}, allday), timed), pw - 1)
  return { width = pw - 1, lines = lines, titles = titles, owners = owners, top = top }
end

--- Set of event ids to emphasize in the detail panel: if an event is picked (evs[idx]) among the cursor cell's events evs, just that one, otherwise all of evs
function M.emphasis(evs, idx)
  local pick = idx and evs[idx] and { evs[idx] } or evs
  local set = {}
  for _, ev in ipairs(pick) do
    set[ev.id] = true
  end
  return set
end

M.PANEL_RATIO = 0.4 -- detail panel width ratio in the day view (month/week views have many columns and use PANEL_RATIO_WIDE)
M.PANEL_RATIO_WIDE = 0.3

M.PANEL_BOTTOM_RATIO = 0.35 -- bottom panel height ratio (when the right side is too narrow)
M.PANEL_MIN_ROWS = 3 -- minimum body rows of the bottom panel
M.CAL_MIN_ROWS = 10 -- minimum height left for the calendar when using the bottom panel

--- Detail panel placement. side_w: body width the right panel width ratio applies to, height: calendar body height.
--- Returns: right panel width pw (including the right border) | nil, bottom panel height bh (including top/bottom borders) | nil. Hidden if both are nil
function M.panel_place(side_w, ratio, height, min_width)
  local pw = math.floor(side_w * ratio)
  if pw >= min_width then
    return pw, nil
  end
  local bh = math.floor(height * M.PANEL_BOTTOM_RATIO)
  if bh - 2 >= M.PANEL_MIN_ROWS and height - bh >= M.CAL_MIN_ROWS then
    return nil, bh
  end
end

--- opts: same as week.build (days/allday/panel/col_header are filled in here),
---       panel_width (right detail panel width | nil), panel_top (detail panel scroll position: offset of the top visible line)
--- Returns: the week.build result
function M.build(opts)
  local model, j = opts.model, require("calendric.cursor").jdn(opts.cursor)
  local allday = split(model, j)
  local items = {}
  for _, ev in ipairs(allday) do
    local info = model.info[ev.id]
    items[#items + 1] = { ev = ev, c1 = 1, c2 = 1, lane = #items + 1, span = info.e > info.s, left = info.s < j, right = info.e > j }
  end
  local pw = opts.panel_width
  local o = vim.tbl_extend("force", opts, {
    days = { j },
    allday = items,
    col_header = { "일정", "상세" },
  })
  if pw then
    o.panel = M.panel(model, j, pw, opts.panel_top)
  else
    o.col_header = { "일정" }
  end
  local r = week.build(o)
  local at = week.stamp_utc(date.format(j) .. "T12:00", opts.local_tz) or os.time()
  local off = tz.offset_at(opts.local_tz, at)
  local g = highlight.weekday_group(date.weekday(j))
  local wd_text = g and ("%#" .. g .. "#" .. DAYS[date.weekday(j)] .. "%#CalendricHeader#") or DAYS[date.weekday(j)]
  -- Highlight the date with CalendricToday if it is today
  local date_text = j == opts.today and ("%#CalendricToday#" .. date.format(j) .. "%#CalendricHeader#") or date.format(j)
  r.header = string.format(
    "%%#CalendricHeader# %s %s%%=%s %s%s ",
    date_text,
    wd_text,
    week.abbr(opts.local_tz, at),
    off >= 0 and "+" or "-",
    os.date("!%H:%M", math.abs(off))
  )
  return r
end

return M
