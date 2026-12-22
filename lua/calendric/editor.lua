-- Event edit buffer: parsing/serialization, quick-add syntax, edit float
local date = require("calendric.date")

local M = {}

local KEYS = { title = true, start = true, ["end"] = true, time = true, location = true, color = true, tags = true, calendar = true, rrule = true, skip_weekend = true, exdate = true, todo = true }

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A decoded newline belongs to the tag, even at the edge.
local function trim_tag(s)
  return (s:gsub("^[ \t\r\f\v]+", ""):gsub("[ \t\r\f\v]+$", ""))
end

-- "HH:MM" -> "HH:MM" (normalized) | nil
local function norm_time(s)
  local h, m = s:match("^(%d%d?):(%d%d)$")
  if h and tonumber(h) < 24 and tonumber(m) < 60 then
    return string.format("%02d:%02d", h, m)
  end
end

-- "13:00" | "13:00-14:00" -> t1, t2 | nil, err
local function parse_time(s)
  local a, b = s:match("^([%d:]+)%s*%-%s*([%d:]+)$")
  local t1 = norm_time(a or s)
  local t2 = b and norm_time(b)
  if not t1 or (b and not t2) then
    return nil, "invalid time: " .. s
  end
  return t1, t2
end

local function strict_date(s)
  if s:match("^%d%d%d%d%-%d%d%-%d%d$") and date.parse_iso(s) then
    return s
  end
end

-- Build start/end/all_day from date/time pieces. Returns f | nil, err
local function build(f, sd, ed, t1, t2)
  ed = ed or sd
  if ed < sd then
    return nil, "end is before start"
  end
  if t1 then
    f.all_day = false
    f.start = sd .. "T" .. t1
    f["end"] = ed .. "T" .. (t2 or t1)
  else
    f.all_day = true
    f.start, f["end"] = sd, ed
  end
  if f["end"] < f.start then
    return nil, "end is before start"
  end
  if f["end"] == f.start then
    f["end"] = nil
  end
  return f
end

--- Edit buffer lines -> fields { title, start, end, all_day, location, color, tags, desc, calendar, rrule, skip_weekend, exdate, done } | nil, err
function M.parse(lines)
  local kv, desc = {}, nil
  for i, line in ipairs(lines) do
    if line:match("^%-%-%-%s*$") then
      desc = table.concat(lines, "\n", i + 1)
      break
    end
    if line:match("%S") then
      local k, v = line:match("^([%w_]+)%s*:%s*(.-)%s*$")
      if not k or not KEYS[k] then
        return nil, "invalid line: " .. line
      end
      -- title, location and calendar are taken verbatim (a calendar directory may be named `Team # Ops`)
      if k ~= "title" and k ~= "location" and k ~= "calendar" then
        -- A comment is `#` at the start or after whitespace, followed by whitespace or the end (`#tag`, `c#` stay values)
        local p = (" " .. v .. " "):find("%s#%s")
        v = p and trim(v:sub(1, p - 1)) or v
      end
      kv[k] = v
    end
  end
  if not kv.title or kv.title == "" then
    return nil, "title is required"
  end
  if not kv.start or kv.start == "" then
    return nil, "start is required"
  end
  local sd = strict_date(kv.start)
  if not sd then
    return nil, "invalid start date: " .. kv.start
  end
  local ed
  if kv["end"] and kv["end"] ~= "" then
    ed = strict_date(kv["end"])
    if not ed then
      return nil, "invalid end date: " .. kv["end"]
    end
  end
  local t1, t2
  if kv.time and kv.time ~= "" then
    t1, t2 = parse_time(kv.time)
    if not t1 then
      return nil, t2
    end
  end
  local f = { title = kv.title, location = kv.location ~= "" and kv.location or nil, color = kv.color ~= "" and kv.color or nil, calendar = kv.calendar ~= "" and kv.calendar or nil }
  if kv.rrule and kv.rrule ~= "" then
    local rr, rerr = require("calendric.recur").normalize(kv.rrule)
    if not rr then
      return nil, rerr
    end
    f.rrule = rr
    -- UNTIL before the start leaves no occurrence. A UTC UNTIL may fall on the previous date for zones ahead of UTC
    local u = require("calendric.recur").parse(rr).until_
    if u and u.jdn < date.parse_iso(sd) - (u.utc and 1 or 0) then
      return nil, "rrule UNTIL is before start"
    end
  end
  if kv.skip_weekend and kv.skip_weekend ~= "" then
    local v = kv.skip_weekend:lower()
    if v == "weekend" or v == "yes" or v == "true" then
      f.skip_weekend = true -- weekends only (compatible with the old value)
    elseif v == "weekend+holiday" then
      f.skip_weekend = "weekend+holiday"
    elseif v ~= "no" and v ~= "false" and v ~= "no skip" then
      return nil, "invalid skip_weekend: " .. kv.skip_weekend
    end
  end
  if kv.todo and kv.todo ~= "" then
    local v = kv.todo:lower()
    if v == "open" or v == "[ ]" then
      f.done = false
    elseif v == "done" or v == "[x]" then
      f.done = true
    elseif v ~= "no" then
      return nil, "invalid todo: " .. kv.todo .. " (open | done | empty = not a TODO)"
    end
  end
  if kv.exdate and kv.exdate ~= "" then
    local seen, list = {}, {}
    for d in kv.exdate:gmatch("[^,%s]+") do
      if not strict_date(d) then
        return nil, "invalid exdate: " .. d
      end
      if not seen[d] then
        seen[d] = true
        list[#list + 1] = d
      end
    end
    table.sort(list)
    if f.rrule and #list > 0 then
      return nil, "exdate is for non-recurring events; use rrule"
    end
    f.exdate = #list > 0 and list or nil
  end
  if f.calendar and not require("calendric.storage.json").valid_calendar(f.calendar) then
    return nil, "invalid calendar: " .. f.calendar
  end
  if kv.tags then
    -- Commas separate tags; escape commas, backslashes and newlines as in iCalendar TEXT
    local tags, cur = {}, {}
    local function flush()
      local t = trim_tag(table.concat(cur))
      if t ~= "" then
        tags[#tags + 1] = t
      end
      cur = {}
    end
    local i, s = 1, kv.tags
    while i <= #s do
      local c, n = s:sub(i, i), s:sub(i + 1, i + 1)
      if c == "\\" and (n == "," or n == "#" or n == "\\" or n == "n") then
        cur[#cur + 1] = n == "n" and "\n" or n
        i = i + 2
      else
        if c == "," then
          flush()
        else
          cur[#cur + 1] = c
        end
        i = i + 1
      end
    end
    flush()
    f.tags = #tags > 0 and tags or nil
  end
  f.desc = desc ~= "" and desc or nil -- may be blank: M.apply drops it unless the event already had it
  return build(f, sd, ed, t1, t2)
end

-- Start and end (to the minute) as the edit buffer shows them. The start decides whether the event is timed: an end
-- written externally without a time ends at the start time, and the time of an end after a date-only start is not shown
local function shown_interval(ev)
  local s, e = ev.start:sub(1, 16), (ev["end"] or ev.start):sub(1, 16)
  if not s:find("T", 1, true) then
    e = e:sub(1, 10)
  elseif not e:find("T", 1, true) then
    e = e .. s:sub(11)
  end
  return s, e
end

-- Comment for the time line of an event whose tz differs from the display zone: the times are in ev.tz; also show them in the display zone
local function tz_note(ev, zone)
  if not (zone and ev.tz and ev.tz ~= zone and ev.start:find("T", 1, true)) then
    return ""
  end
  local tz, week = require("calendric.tz"), require("calendric.view.week")
  local at = week.stamp_utc(ev.start, ev.tz) -- abbreviations follow the event's start time (DST)
  local function abbr(z)
    return week.abbr(z, at)
  end
  local note = "  # " .. abbr(ev.tz) .. " (" .. ev.tz .. ")"
  local _, stop = shown_interval(ev)
  local a, b = tz.convert(ev.start, ev.tz, zone), tz.convert(stop, ev.tz, zone)
  if a and b then
    note = note .. " = " .. a:sub(1, 10) .. " " .. a:sub(12, 16)
    if b ~= a then
      note = note .. "-" .. (b:sub(1, 10) ~= a:sub(1, 10) and (b:sub(1, 10) .. " ") or "") .. b:sub(12, 16)
    end
    note = note .. " " .. abbr(zone)
  end
  return note
end

--- Event -> edit buffer lines. zone: display time zone; if the event's tz differs, the time line notes its tz and the display-zone time
function M.serialize(ev, zone)
  local sd = ev.start:sub(1, 10)
  local ed = (ev["end"] or ev.start):sub(1, 10)
  local lines = {
    "title: " .. require("calendric.view.layout").oneline(ev.title or ""),
    "start: " .. sd,
    "end:   " .. ed,
  }
  local s, e = shown_interval(ev)
  local t1, t2 = s:match("T(%d%d:%d%d)"), e:match("T(%d%d:%d%d)")
  if not ev.all_day and t1 then
    lines[#lines + 1] = "time:  " .. t1 .. (t2 ~= t1 and ("-" .. t2) or "") .. tz_note(ev, zone)
  end
  vim.list_extend(lines, {
    "location: " .. require("calendric.view.layout").oneline(type(ev.location) == "string" and ev.location or ""),
    "color: " .. (ev.color or ""),
    "tags:  " .. table.concat(vim.tbl_map(function(t) return (t:gsub("[\\,#]", "\\%0"):gsub("\n", "\\n")) end, ev.tags or {}), ", "),
    "calendar: " .. (ev.calendar or ""),
    "rrule: " .. (ev.rrule or ""),
    "skip_weekend: " .. (ev.skip_weekend == "weekend+holiday" and "weekend+holiday" or ev.skip_weekend and "weekend" or ""),
    "todo:  " .. (ev.done == nil and "" or ev.done and "done" or "open"),
    not ev.rrule and ("exdate: " .. table.concat(vim.tbl_map(function(x) return x:sub(1, 10) end, ev.exdate or {}), ", ")) or nil,
    "---",
  })
  if ev.desc then
    vim.list_extend(lines, require("calendric.view.day").desc_lines(ev.desc))
  end
  return lines
end

-- Give ev, whose times were typed in zone `display`, the tz `zone`: convert them, so it is still shown at the typed times.
-- Keep the display zone as its tz if the times cannot be written in `zone` (DST transitions), or if the start date would
-- change under an rrule or exception dates, which refer to it
local function localize(ev, zone, display)
  ev.tz = zone
  if not display or display == zone then
    return
  end
  local tz = require("calendric.tz")
  local new = {}
  for _, k in ipairs({ "start", "end" }) do
    new[k] = ev[k] and tz.convert(ev[k], display, zone)
    if ev[k] and not (new[k] and tz.convert(new[k], zone, display) == ev[k]) then
      ev.tz = display
      return
    end
  end
  if (ev.rrule or ev.exdate) and new.start:sub(1, 10) ~= ev.start:sub(1, 10) then
    ev.tz = display
    return
  end
  ev.start, ev["end"] = new.start, new["end"]
end

--- New event with the parse result applied to the base event (base is not modified). local_tz: default tz for new timed events
--- and for events changed from all-day to timed, whose times are given in display_tz (default local_tz).
--- Existing timed events keep their tz (floating if none)
function M.apply(base, f, local_tz, display_tz)
  local ev = vim.deepcopy(base)
  ev.title, ev.start, ev["end"], ev.all_day = f.title, f.start, f["end"], f.all_day
  -- Keep what the buffer does not show (sub-minute precision, a missing or ignored end time) when the displayed interval was left unchanged
  if base.start then
    local s, e = shown_interval(base)
    if s == f.start and e == (f["end"] or f.start) then
      ev.start, ev["end"] = base.start, base["end"] ~= base.start and base["end"] or f["end"]
    end
  end
  ev.location, ev.color, ev.tags, ev.desc = f.location, f.color, f.tags, f.desc
  -- Keep the original title when its normalized edit-buffer representation was left unchanged
  if type(base.title) == "string"
    and f.title == trim(require("calendric.view.layout").oneline(base.title)) then
    ev.title = base.title
  end
  -- The edit buffer splits a description at any line break; keep the original ones when it was left unchanged, even if it is blank
  if type(base.desc) == "string" and (f.desc or "") == table.concat(require("calendric.view.day").desc_lines(base.desc), "\n") then
    ev.desc = base.desc
  elseif f.desc and not f.desc:match("%S") then
    ev.desc = nil
  end
  -- The edit buffer folds line breaks in a location and trims its ends; keep the original when the line was left unchanged
  if type(base.location) == "string" and (f.location or "") == trim(require("calendric.view.layout").oneline(base.location)) then
    ev.location = base.location
  end
  -- Parsing trims tags; a tag left unchanged keeps its original surrounding whitespace
  local originals = {}
  for _, t in ipairs(base.tags or {}) do
    local key = trim_tag(t)
    originals[key] = originals[key] or {}
    table.insert(originals[key], t)
  end
  ev.tags = f.tags and vim.tbl_map(function(t)
    return originals[t] and table.remove(originals[t], 1) or t
  end, f.tags)
  ev.rrule = f.rrule
  ev.skip_weekend = f.skip_weekend
  ev.done = f.done
  if not f.rrule then
    ev.exdate = f.exdate
  end
  ev.calendar = f.calendar or ev.calendar
  if f.all_day then
    ev.tz = nil
  elseif not ev.tz and (not base.id or base.all_day or not base.start:find("T", 1, true)) then
    localize(ev, local_tz, display_tz)
  end
  return ev
end

--- Quick add: `2026-11-02..05 13:00 Title`. The date is a date.parse expression; the range end is `DD`, `MM-DD`
--- (next year if its month is before the start's), or a full date.
function M.parse_quick(spec)
  local first, rest = tostring(spec):match("^%s*(%S+)%s*(.-)%s*$")
  if not first then
    return nil, "usage: add {date}[..{end}] [HH:MM[-HH:MM]] {title}"
  end
  -- `next friday` spans two words
  if first:lower() == "next" then
    local w, r = rest:match("^(%S+)%s*(.*)$")
    if w then
      first, rest = first .. " " .. w, r
    end
  end
  local a, b = first:match("^(.-)%.%.(.+)$")
  local sj, err = date.parse(a or first)
  if not sj then
    return nil, err
  end
  local ej = sj
  if b then
    if b:match("^%d%d?$") then
      local y, m = date.to_ymd(sj)
      ej = tonumber(b) <= date.days_in_month(y, m) and date.ymd(y, m, tonumber(b)) or nil
    else
      local y, m = date.to_ymd(sj)
      local bm = b:match("^(%d%d?)%-%d%d?$")
      ej = date.parse(b, bm and tonumber(bm) < m and date.ymd(y + 1, 1, 1) or sj)
    end
    if not ej then
      return nil, "invalid end date: " .. b
    end
  end
  local t1, t2
  -- A leading word starting with digits and `:` is a time; malformed ones (`9:5`) are errors, not part of the title
  -- A range may have spaces around its `-`; without a second time the `-` belongs to the title (`13:00 - Lunch`)
  local tok, rest2 = rest:match("^(%d+:[%d:]*%s*%-%s*%d+:%S*)%s*(.*)$")
  if not tok then
    tok, rest2 = rest:match("^(%d+:%S*)%s*(.*)$")
  end
  if tok then
    t1, t2 = parse_time(tok)
    if not t1 then
      return nil, t2
    end
    rest = rest2
  end
  if rest == "" then
    return nil, "title is required"
  end
  if not b and t2 == "00:00" and t1 > t2 then
    if date.format(sj) == "9999-12-31" then
      return nil, "end date is out of range"
    end
    ej = sj + 1
  end
  return build({ title = rest }, date.format(sj), date.format(ej), t1, t2)
end

--- Whether base, as of when editing started, has since been changed externally: "changed" | "deleted" | nil
function M.conflict(s, base)
  local cur = s.model.events[base.id] or (s.model.masters and s.model.masters[base.id])
  if not cur then
    return "deleted"
  end
  if cur.updated ~= base.updated then
    return "changed"
  end
end

--- List picker float: centered in the calendar window, move with j/k or up/down and pick with <CR>. on_pick(item|nil)
function M.pick_item(items, labels, title, on_pick, host)
  local config = require("calendric.config")
  local lines, width = {}, #title + 2
  for i, l in ipairs(labels) do
    lines[i] = " " .. l .. " "
    width = math.max(width, vim.fn.strdisplaywidth(lines[i]))
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  host = host and vim.api.nvim_win_is_valid(host) and host or vim.api.nvim_get_current_win()
  local hw, hh = vim.api.nvim_win_get_width(host), vim.api.nvim_win_get_height(host)
  local height = math.max(1, math.min(#lines, hh - 2))
  width = math.max(1, math.min(width, hw - 2))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = host,
    width = width,
    height = height,
    row = math.floor((hh - height - 2) / 2),
    col = math.floor((hw - width - 2) / 2),
    border = config.options.border,
    title = " " .. title .. " ",
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map("<CR>", function()
    local item = items[vim.api.nvim_win_get_cursor(win)[1]]
    close()
    on_pick(item)
  end)
  map("q", close)
  map("<Esc>", close)
  return buf, win
end

--- Multi-select float: mark with <Space> and confirm with <CR> (current line if nothing is marked). on_pick(items)
function M.pick_items(items, labels, title, on_pick, host)
  local marked = {}
  local function text(i)
    return (marked[i] and "[x] " or "[ ] ") .. labels[i]
  end
  local lines = {}
  for i = 1, #items do
    lines[i] = text(i)
  end
  local buf, win
  buf, win = M.pick_item(items, lines, title, function(item)
    local picked = {}
    for i, it in ipairs(items) do
      if marked[i] then
        picked[#picked + 1] = it
      end
    end
    on_pick(#picked > 0 and picked or { item })
  end, host)
  vim.keymap.set("n", "<Space>", function()
    local i = vim.api.nvim_win_get_cursor(win)[1]
    marked[i] = not marked[i]
    vim.api.nvim_buf_set_lines(buf, i - 1, i, false, { " " .. text(i) .. " " })
  end, { buffer = buf, nowait = true, silent = true })
  return buf, win
end

--- Color picker float: previews each palette color on its own background, pick with <CR>. on_pick(name|nil)
function M.pick_color(current, on_pick, host)
  local hl = require("calendric.highlight")
  local config = require("calendric.config")
  local names = hl.color_names()
  local lines, cur = {}, 1
  for i, n in ipairs(names) do
    lines[i] = " " .. n .. " "
    if n == current then
      cur = i
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ns = vim.api.nvim_create_namespace("calendric_color_pick")
  local width = 4
  for i, n in ipairs(names) do
    width = math.max(width, vim.fn.strdisplaywidth(lines[i]))
    vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #lines[i], hl_group = hl.event_group(n) })
  end
  host = host and vim.api.nvim_win_is_valid(host) and host or vim.api.nvim_get_current_win()
  local hw, hh = vim.api.nvim_win_get_width(host), vim.api.nvim_win_get_height(host)
  local height = math.max(1, math.min(#lines, hh - 2))
  width = math.max(1, math.min(width, hw - 2))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = host,
    width = width,
    height = height,
    row = math.floor((hh - height - 2) / 2),
    col = math.floor((hw - width - 2) / 2),
    border = config.options.border,
    title = " Color ",
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  vim.api.nvim_win_set_cursor(win, { cur, 0 })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.keymap.set("n", "<CR>", function()
    local name = names[vim.api.nvim_win_get_cursor(win)[1]]
    close()
    on_pick(name)
  end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true, silent = true })
  return buf, win
end

--- skip_weekend picker float. on_pick(value string): "weekend" | "weekend+holiday" | "no skip"
function M.pick_skip(current, on_pick, host)
  local config = require("calendric.config")
  local names = { "weekend", "weekend+holiday", "no skip" }
  local lines, cur = {}, 3
  for i, n in ipairs(names) do
    lines[i] = " " .. n .. " "
    if n == current or (current == "yes" and n == "weekend") then
      cur = i
    end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local width = 4
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  host = host and vim.api.nvim_win_is_valid(host) and host or vim.api.nvim_get_current_win()
  local hw, hh = vim.api.nvim_win_get_width(host), vim.api.nvim_win_get_height(host)
  local height = math.max(1, math.min(#lines, hh - 2))
  width = math.max(1, math.min(width, hw - 2))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = host,
    width = width,
    height = height,
    row = math.floor((hh - height - 2) / 2),
    col = math.floor((hw - width - 2) / 2),
    border = config.options.border,
    title = " Skip ",
    style = "minimal",
  })
  vim.wo[win].cursorline = true
  vim.api.nvim_win_set_cursor(win, { cur, 0 })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  vim.keymap.set("n", "<CR>", function()
    local name = names[vim.api.nvim_win_get_cursor(win)[1]]
    close()
    on_pick(name)
  end, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true, silent = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true, silent = true })
  return buf, win
end

--- y/n confirmation dialog float: y gives on_answer(true), n gives on_answer(false), <Esc>/q gives on_answer(nil)
function M.confirm(title, msg, on_answer, host)
  local config = require("calendric.config")
  local lines = { " " .. msg .. " ", "", " [y]es  [n]o " }
  local width = #title + 2
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  host = host and vim.api.nvim_win_is_valid(host) and host or vim.api.nvim_get_current_win()
  local hw, hh = vim.api.nvim_win_get_width(host), vim.api.nvim_win_get_height(host)
  local height = math.max(1, math.min(#lines, hh - 2))
  width = math.max(1, math.min(width, hw - 2))
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = host,
    width = width,
    height = height,
    row = math.floor((hh - height - 2) / 2),
    col = math.floor((hw - width - 2) / 2),
    border = config.options.border,
    title = " " .. title .. " ",
    style = "minimal",
  })
  local function answer(v)
    return function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_win_close(win, true)
      end
      on_answer(v)
    end
  end
  local function map(lhs, fn)
    vim.keymap.set("n", lhs, fn, { buffer = buf, nowait = true, silent = true })
  end
  map("y", answer(true))
  map("n", answer(false))
  map("<Esc>", answer(nil))
  map("q", answer(nil))
  return buf, win
end

-- Open the edit buf as a float centered in the calendar window (split). Returns win
local function open_float(s, buf, height, title)
  local width = math.min(70, vim.o.columns - 4)
  height = math.min(height, vim.o.lines - 4)
  local host = vim.api.nvim_win_is_valid(s.win) and s.win or vim.api.nvim_get_current_win()
  local hw, hh = vim.api.nvim_win_get_width(host), vim.api.nvim_win_get_height(host)
  width = math.max(1, math.min(width, hw - 2))
  height = math.max(1, math.min(height, hh - 2))
  return vim.api.nvim_open_win(buf, true, {
    relative = "win",
    win = host,
    width = width,
    height = height,
    row = math.floor((hh - height - 2) / 2),
    col = math.floor((hw - width - 2) / 2),
    border = require("calendric.config").options.border,
    title = title,
  })
end

-- First occurrence of ev (the event itself if it does not recur) shown on some date (§3.1, §5.1) | nil. Hidden weekends
-- and calendars don't count, they are only view settings. An endless rule is searched for WINDOW days from its first occurrence
local WINDOW = 3660
local function first_shown(s, ev)
  local list = { ev }
  if ev.rrule then
    local recur = require("calendric.recur")
    local first = recur.first(ev)
    list = recur.expand(ev, first, math.min(first + WINDOW, date.ymd(9999, 12, 31)))
  end
  for _, o in ipairs(list) do
    -- the exception dates of a recurring event are already left out of its expansion
    local occ = { start = o.start, ["end"] = o["end"], tz = ev.tz, skip_weekend = ev.skip_weekend, calendar = ev.calendar, exdate = not ev.rrule and ev.exdate or nil }
    if ev.skip_weekend == "weekend+holiday" then
      local from, to = s.model:span(occ)
      require("calendric.render").ensure_years(s, from, math.min(to, from + 366)) -- load the holidays
    end
    local d = s.model:first_day(occ) -- the start date if it is never shown
    if d and not s.model:_skips(occ, d) and not vim.tbl_contains(occ.exdate or {}, date.format(d)) then
      return occ
    end
  end
end

-- What the user may not expect from saving ev: a calendar that would be created, an event shown on no date, or a start
-- date off its rrule (only if this edit changed either). Returns the prompt text | nil
local function save_warning(s, base, ev, is_new, ctx)
  local msgs = {}
  local cal = ev.calendar
  if cal and cal ~= s.store.default_calendar and not vim.tbl_contains(s.store:calendars(), cal) then
    local hint = ""
    for _, name in ipairs(s.store:calendars()) do
      if s.store:info(name).title == cal then
        hint = string.format(" (it is the display name of '%s')", name)
        break
      end
    end
    msgs[1] = string.format("Calendar '%s' does not exist%s and will be created.", cal, hint)
  end
  ev = vim.deepcopy(ev)
  if ctx and ctx.scope == "this" then
    ev.rrule = nil -- saved as a single event
  end
  local start = ev.start:sub(1, 10)
  if ev.rrule and base.rrule and ev.exdate then -- saving moves the exception dates along with the start
    local n = date.parse_iso(ev.start) - date.parse_iso(base.start)
    ev.exdate = n == 0 and ev.exdate or vim.tbl_map(function(x)
      return date.format(date.parse_iso(x) + n)
    end, ev.exdate)
  end
  local occ = first_shown(s, ev)
  if not occ then
    msgs[#msgs + 1] = ev.rrule and "The event would not be shown on any date in the 10 years from its first occurrence."
      or "The event would not be shown on any date."
  elseif ev.rrule and (is_new or start ~= base.start:sub(1, 10) or ev.rrule ~= base.rrule)
    and date.format(require("calendric.recur").first(ev)) ~= start then
    msgs[#msgs + 1] = string.format("The start date %s does not match the rrule; the first occurrence is %s.", start, occ.start:sub(1, 10))
  end
  return #msgs > 0 and table.concat(msgs, " ") or nil
end

-- Save the edited ev. Asks first if save_warning has something to say. If base, as of when editing started, was changed externally, ask whether to overwrite or cancel (§6.6). Calls done() once saved
local function save_edit(s, base, ev, is_new, ctx, buf, done)
  if ev.rrule and not require("calendric.recur").first(ev) then
    vim.notify("calendric: rrule produces no occurrences", vim.log.levels.ERROR)
    return
  end
  local function save(as_new)
    local ok, serr = require("calendric.actions").save(s, ev, as_new, ctx)
    if not ok then
      vim.notify("calendric: " .. tostring(serr), vim.log.levels.ERROR)
      return
    end
    vim.bo[buf].modified = false
    done()
  end
  local function check_conflict()
    local conflict = not is_new and M.conflict(s, base)
    if not conflict then
      return save(is_new)
    end
    local msg = conflict == "deleted" and "Event was deleted externally." or "Event was changed externally."
    vim.ui.select({ "Overwrite", "Cancel" }, { prompt = msg }, function(choice)
      if choice == "Overwrite" then
        save(conflict == "deleted") -- re-add if it was deleted
      end
    end)
  end
  local warning = save_warning(s, base, ev, is_new, ctx)
  if not warning then
    return check_conflict()
  end
  vim.ui.select({ "Save", "Cancel" }, { prompt = warning }, function(choice)
    if choice == "Save" then
      check_conflict()
    end
  end)
end

-- Scratch buf for editing (save with :w). Named prefix .. buf number
local function edit_buf(prefix, lines)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_name(buf, prefix .. buf)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  return buf
end

--- Open the edit float. ev == nil means a new event (starting on the cursor date, or at the slot time on a week/day view time slot).
--- ctx = { scope = "this"|"following", occ = occurrence }: edit some occurrences of a recurring event (passed to actions.save)
--- ctx = { init = { start, end, all_day }, replace, reg }: initial values of a new event, plus the events to delete and the register on save (actions.save)
function M.open(s, ev, ctx)
  local is_new = ev == nil
  local base = ev and vim.deepcopy(ev) or { start = s.cursor.date, all_day = true, calendar = s.store.default_calendar }
  local init = ctx and ctx.init
  if init then
    base = vim.tbl_extend("force", base, init)
  end
  local slot = s.cursor.slot
  if is_new and not init and slot and (s.view == "week" or s.view == "day") then
    base.start = string.format("%sT%02d:%02d", s.cursor.date, math.floor(slot / 60), slot % 60)
    base.all_day = false
  end
  local tz = require("calendric.tz")
  local zone = tz.local_zone() -- the typed times mean this zone even if the display zone changes while editing
  local lines = M.serialize(base, zone)
  local buf = edit_buf("calendric://edit/" .. (base.id or "new") .. "/", lines)
  vim.bo[buf].filetype = "calendric-edit"
  local win = open_float(s, buf, math.max(#lines + 3, 10), is_new and " New event " or " Edit event ")
  -- The edit window's cursorline follows the window entered from (the calendar), and is restored on leave
  local prev_win = s.win
  local prev_cl = vim.api.nvim_win_is_valid(prev_win) and vim.wo[prev_win].cursorline or false
  vim.wo[win].cursorline = prev_cl
  vim.api.nvim_create_autocmd({ "InsertLeave", "WinEnter" }, {
    buffer = buf,
    callback = function()
      vim.wo.cursorline = prev_cl
    end,
  })
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    if vim.api.nvim_win_is_valid(prev_win) then
      vim.wo[prev_win].cursorline = prev_cl
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true, silent = true })
  -- <CR>: color picker (with preview) on the color line, mode picker on the skip_weekend/todo lines, otherwise continue editing the value
  vim.keymap.set("n", "<CR>", function()
    local lnum = vim.api.nvim_win_get_cursor(0)[1]
    local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
    if line:match("^%-%-%-") then
      return
    end
    if line:match("^color%s*:") then
      local cur = trim(line:match("^color%s*:%s*(.-)%s*$") or "")
      M.pick_color(cur, function(name)
        if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_set_current_win(win)
          vim.api.nvim_buf_set_lines(buf, lnum - 1, lnum, false, { "color: " .. name })
        end
      end, win)
    elseif line:match("^skip_weekend%s*:") then
      local cur = trim(line:match("^skip_weekend%s*:%s*(.-)%s*$") or ""):lower()
      M.pick_skip(cur, function(name)
        if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_set_current_win(win)
          vim.api.nvim_buf_set_lines(buf, lnum - 1, lnum, false, { "skip_weekend: " .. (name == "no skip" and "" or name) })
        end
      end, win)
    elseif line:match("^todo%s*:") then
      local names = { "open", "done", "" }
      local cur = trim(line:match("^todo%s*:%s*(.-)%s*$") or ""):lower()
      local _, pwin = M.pick_item(names, { "open", "done", "(not a TODO)" }, "Todo", function(name)
        if name and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_win_is_valid(win) then
          vim.api.nvim_set_current_win(win)
          vim.api.nvim_buf_set_lines(buf, lnum - 1, lnum, false, { "todo:  " .. name })
        end
      end, win)
      vim.api.nvim_win_set_cursor(pwin, { cur == "done" and 2 or cur == "open" and 1 or 3, 0 })
    else
      vim.cmd("startinsert!")
    end
  end, { buffer = buf, silent = true })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      local f, err = M.parse(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      if not f then
        -- Outside the autocmd, so no "Error in BufWriteCmd" header and hit-enter prompt
        vim.schedule(function()
          vim.notify("calendric: " .. err, vim.log.levels.ERROR)
        end)
        return
      end
      -- Close after the write command finishes: ZZ/:wq/:x then quit the float itself, not the calendar window
      save_edit(s, base, M.apply(base, f, tz.home_zone(), zone), is_new, ctx, buf, vim.schedule_wrap(close))
    end,
  })
  return buf, win
end

return M
