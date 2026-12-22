-- Month view rendering: draws nweeks consecutive weeks from the anchor week (virtual scrolling lives in render.lua)
local date = require("calendric.date")
local layout = require("calendric.view.layout")
local highlight = require("calendric.highlight")
local model = require("calendric.model")

local M = {}

local SHORT = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local BULLET = "•" -- marker in front of timed single-day events
local DAYS = { [0] = "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }

-- Visible columns (weekday numbers)
local function weekdays(ws, hide_weekend)
  local out = {}
  for i = 0, 6 do
    local wd = (ws + i) % 7
    if not (hide_weekend and (wd == 0 or wd == 6)) then
      out[#out + 1] = { wd = wd, off = i }
    end
  end
  return out
end

local function rule(l, m, r, widths)
  local segs, line = {}, layout.char("─")
  for i, w in ipairs(widths) do
    segs[i] = string.rep(line, w)
  end
  return layout.corner(l) .. table.concat(segs, layout.char(m)) .. layout.corner(r)
end

--- JDN of the first visible day (first visible column of week wk)
function M.first_day_jdn(wk, ws, hide_weekend)
  return wk + weekdays(ws, hide_weekend)[1].off
end

--- Label `12 Dec 2026` of the first visible day (first visible column of week wk)
function M.first_day_label(wk, ws, hide_weekend)
  local y, m, d = date.to_ymd(wk + weekdays(ws, hide_weekend)[1].off)
  return d .. " " .. SHORT[m] .. " " .. y
end

--- Shorten step by step to the longest label that fits in width: `26 Oct 2026` → `26 Oct '26` → `26 Oct` → `26`.
--- Every form keeps the day number so the first cell's date is never misread (e.g. `10/26` as Oct 26).
--- Returns: label, number of leading day-number characters. If even the shortest form does not fit, returns the last form as is.
function M.fit_first_day_label(wk, ws, hide_weekend, width)
  local y, m, d = date.to_ymd(wk + weekdays(ws, hide_weekend)[1].off)
  local yy = string.format("%02d", y % 100)
  local forms = {
    { d .. " " .. SHORT[m] .. " " .. y, #tostring(d) },
    { d .. " " .. SHORT[m] .. " '" .. yy, #tostring(d) },
    { d .. " " .. SHORT[m], #tostring(d) },
    { tostring(d), #tostring(d) },
  }
  for _, f in ipairs(forms) do
    if #f[1] <= width then
      return f[1], f[2]
    end
  end
  return forms[4][1], forms[4][2]
end

--- 3 header lines (top border, weekdays, separator) + weekday highlights {col, end_col}.
--- The separators line up with the grid's column boundaries. The month is shown in the date cells, not the header.
function M.header_lines(width, ws, hide_weekend)
  local cols = weekdays(ws, hide_weekend)
  local widths = layout.columns(width, #cols)
  local bar = layout.char("│")
  local parts, hls, col = { bar }, {}, #bar
  for i, c in ipairs(cols) do
    local text = " " .. layout.fit(DAYS[c.wd], widths[i] - 1)
    hls[#hls + 1] = { col = col + 1, end_col = col + 1 + #DAYS[c.wd], group = highlight.weekday_group(c.wd) }
    parts[#parts + 1] = text .. bar
    col = col + #text + #bar
  end
  return { rule("┌", "┬", "┐", widths), table.concat(parts), rule("├", "┼", "┤", widths) }, hls
end

-- Text of one event line (fitted to the allotted width): [time] title.
-- Returns: text, whether the first cell is accented (start), whether the last cell is accented (the span ends in this piece).
-- Spans leave one cell free on the right for the end marker.
-- A period (week/day view period display) goes at the right end; if width is short, the title is shortened first.
local function item_text(it, width, time, period)
  local ev = it.ev
  local title = layout.title(ev)
  local trail = it.span and width >= 2
  local avail = width - 1 - (trail and 1 or 0)
  local body
  if it.span then
    body = (it.left and require("calendric.config").options.span_continuation == "arrow") and "" or title
  elseif time then
    body = avail - 6 >= 3 and (time .. " " .. title) or time -- time only if there is no room for the title
  else
    body = title
  end
  local pw = period and vim.fn.strdisplaywidth(period)
  if body ~= "" and body ~= time and not (period and pw + 4 > avail) then
    body = layout.with_location(body, ev.location, period and (avail - pw - 1) or avail) -- only when the whole title also fits
  end
  if period then
    if pw + 4 <= avail then -- room for 3+ title cells: title (shortened) + period
      body = layout.fit(body, avail - pw - 1) .. " " .. period
    else -- period only, right-aligned (fit shortens it if it still overflows)
      body = string.rep(" ", math.max(0, avail - pw)) .. period
    end
  end
  return " " .. layout.fit(body, avail) .. (trail and " " or ""), not it.left, trail and not it.right
end

M.item_text = item_text

--- opts: hit(ev) -> boolean (search match highlight, optional), model, store, today (JDN), anchor (start JDN of the first week), nweeks, width, height, week_start, hide_weekend, cell_height
--- Returns { lines, hls = {{row, col, end_col, group}} (0-based, col in bytes), pos[jdn] = {row, col, end_col},
---        widths, weeks = { {jdn, row (start including the separator row), base (date line), height (cell height including the date line)} },
---        hit(row, col) -> { jdn, ev|nil } | nil (0-based buffer line, display column -> date/event; for the mouse) }
function M.build(opts)
  local cols = weekdays(opts.week_start, opts.hide_weekend)
  local ncol = #cols
  local widths, _, compact = layout.columns(opts.width, ncol)
  -- Per-week cell height: grows from the base height ch by the number of event lanes, up to cap (overflowing events become +N)
  local ch = layout.cell_height(opts.height, opts.cell_height)
  local cap = layout.cell_cap(opts.height, opts.cell_height)
  local bar, dot = layout.char("│"), layout.char(BULLET)
  local lines, hls, pos, weeks = {}, {}, {}, {}
  local shown_at = {} -- [row] = { {c1, c2, ev} }
  local function push(s)
    lines[#lines + 1] = s
    return #lines - 1
  end

  local inner = opts.width - 2
  for i = 0, opts.nweeks - 1 do
    local wk = opts.anchor + 7 * i
    local week = { jdn = wk, row = #lines }
    push(i == 0 and rule("┌", "┬", "┐", widths) or rule("├", "┼", "┤", widths))
    week.base = #lines
    weeks[#weeks + 1] = week

    local w = not compact and opts.model:week(wk, opts.hide_weekend)
    local starts, more = {}, {}
    local h = ch
    if w then
      for _, it in ipairs(w.items) do
        h = math.max(h, 1 + it.lane)
      end
      h = math.min(h, cap)
    end
    week.height = h
    local avail = h - 1
    if w then
      local shown
      shown, more = model.clip(w, avail)
      for _, it in ipairs(shown) do
        starts[it.lane] = starts[it.lane] or {}
        starts[it.lane][it.c1] = it
      end
    end

    for l = 1, h do
      local row = week.base + l - 1
      local parts, col = { bar }, #bar
      local function emit(text, group)
        parts[#parts + 1] = text
        if group then
          hls[#hls + 1] = { row = row, col = col, end_col = col + #text, group = group }
        end
        col = col + #text
      end
      local ci = 1
      while ci <= ncol do
        local last, text, group, accent, lead, trail, bullet = ci, nil, nil, nil, false, false, nil
        local j = wk + cols[ci].off
        if j < date.MIN_JDN or j > date.MAX_JDN then
          emit(string.rep(" ", widths[ci]))
        elseif l == 1 then
          local y, m, d = date.to_ymd(j)
          -- The 1st of each month also shows the month (with the year for January)
          local num = d == 1 and (d .. " " .. SHORT[m] .. (m == 1 and (" " .. y) or "")) or tostring(d)
          local extra = w and w.weekend[ci] and ("+주말" .. w.weekend[ci])
          local shown = layout.fit(extra and (num .. " " .. extra) or num, widths[ci] - 1)
          local g = "CalendricDay"
          if j == opts.today then
            g = "CalendricToday"
          else
            g = highlight.weekday_group(date.weekday(j)) or g
          end
          pos[j] = { row = row, col = col, end_col = col + 1 + #shown }
          emit(" ")
          -- Day numbers use weekday/Sat/Sun/today colors, month names use CalendricMonth
          local dn = d == 1 and #tostring(d) or #num
          emit(shown:sub(1, dn), g)
          emit(shown:sub(dn + 1, #num), d == 1 and "CalendricMonth" or nil)
          emit(shown:sub(#num + 1), extra and "CalendricWeekend" or nil)
        else
          local it = starts[l - 1] and starts[l - 1][ci]
          if it then
            last = it.c2
            local ev = it.ev
            shown_at[row] = shown_at[row] or {}
            local sp = { ci, last, ev }
            table.insert(shown_at[row], sp)
            if it.parts then
              -- Events overlapping in time: split the cell horizontally
              local n, W = #it.parts, widths[ci]
              local count, overflow = n, nil
              if W < 2 * n then
                local reserve = math.min(W, #tostring(n) + 1)
                count = math.floor((W - reserve) / 2)
                overflow = layout.fit("+" .. (n - count), reserve)
                W = W - reserve
              end
              local x = 0
              sp.sub = {}
              for k = 1, count do
                local pev = it.parts[k]
                local w = math.floor(W / count) + (k <= W % count and 1 or 0)
                local info = opts.model.info[pev.id]
                local body = layout.title(pev)
                if w - 1 >= 9 then
                  body = info.time .. " " .. body
                end
                body = layout.with_location(body, pev.location, w - 3)
                local g = highlight.for_event(pev, opts.hit and opts.hit(pev) and "CalendricSearch" or nil)
                -- If a piece is narrower than 3, the " • " prefix is also clipped to width w (otherwise the following columns would be pushed)
                local t = w >= 3 and (" " .. dot .. " " .. layout.fit(body, w - 3)) or layout.fit(" " .. dot, w)
                if w >= 2 then
                  hls[#hls + 1] = highlight.accent(row, col + 1, col + 1 + #dot, highlight.for_event(pev, highlight.bullet_group(opts.store and opts.store:color(pev) or pev.color)))
                end
                emit(t, g)
                sp.sub[#sp.sub + 1] = { x, x + w, pev }
                x = x + w
              end
              if overflow then
                if count == 0 then
                  emit(string.rep(" ", W))
                end
                emit(overflow)
                sp.sub[#sp.sub + 1] = { x, widths[ci], nil }
              end
              goto continue
            end
            local color = opts.store and opts.store:color(ev) or ev.color
            local time = opts.model.info[ev.id].time
            local sw = layout.span_width(widths, ci, last)
            if time and not it.span then
              -- Timed single-day event: colored bullet with no background
              text = " " .. dot .. item_text(it, sw - 2, time)
              group = highlight.for_event(ev, opts.hit and opts.hit(ev) and "CalendricSearch" or nil)
              bullet = highlight.for_event(ev, highlight.bullet_group(color))
            else
              text, lead, trail = item_text(it, sw, time)
              group = highlight.for_event(ev, opts.hit and opts.hit(ev) and "CalendricSearch" or highlight.event_group(color))
              accent = highlight.for_event(ev, highlight.accent_group(color))
            end
          elseif more[ci] and l - 1 == avail then
            text = " " .. layout.fit("+" .. more[ci], widths[ci] - 1)
          end
          local width = layout.span_width(widths, ci, last)
          local c0 = col
          emit(text or string.rep(" ", width), group)
          if bullet then
            hls[#hls + 1] = highlight.accent(row, c0 + 1, c0 + 1 + #dot, bullet)
          end
          if lead then
            hls[#hls + 1] = highlight.accent(row, c0, c0 + 1, accent)
          end
          if trail then
            hls[#hls + 1] = highlight.accent(row, col - 1, col, accent)
          end
        end
        ::continue::
        emit(bar)
        ci = last + 1
      end
      push(table.concat(parts))
    end
  end
  push(rule("└", "┴", "┘", widths))
  local function hit(row, col)
    if col >= opts.width then -- right of the grid (detail panel overlay)
      return nil
    end
    for _, wk in ipairs(weeks) do
      if row >= wk.base and row < wk.base + wk.height then
        local x = 1
        for ci = 1, ncol do
          if col < x + widths[ci] + 1 or ci == ncol then
            local ev
            for _, sp in ipairs(shown_at[row] or {}) do
              if ci >= sp[1] and ci <= sp[2] then
                ev = sp[3]
                for _, sb in ipairs(sp.sub or {}) do
                  if col - x >= sb[1] and col - x < sb[2] then
                    ev = sb[3]
                  end
                end
              end
            end
            local j = wk.jdn + cols[ci].off
            if j >= date.MIN_JDN and j <= date.MAX_JDN then
              return { jdn = j, ev = ev }
            end
            return nil
          end
          x = x + widths[ci] + 1
        end
      end
    end
  end
  return { lines = lines, hls = hls, pos = pos, widths = widths, weeks = weeks, hit = hit }
end

return M
