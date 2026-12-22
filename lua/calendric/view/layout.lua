-- Cell size calculation, string truncation
local M = {}

M.MIN_CW = 4 -- cells narrower than this are compact (date number only)

--- Window width W, column count C -> per-column cell widths (leftover width goes 1 each to the leading columns), cw (base cell width), compact
function M.columns(W, C)
  local cw = math.floor((W - 1) / C) - 1
  local rem = (W - 1) - C * (cw + 1)
  local widths = {}
  for i = 1, C do
    widths[i] = cw + (i <= rem and 1 or 0)
  end
  return widths, cw, cw < M.MIN_CW
end

M.MIN_CELL_HEIGHT = 3 -- minimum auto cell height: date line + 2 lanes

--- Base cell height (including the date line): the setting, or if auto, the height that fits 5 weeks plus week separators in view height H
function M.cell_height(H, setting)
  return tonumber(setting) or math.max(M.MIN_CELL_HEIGHT, math.floor(H / 5) - 1)
end

--- Maximum cell height a busy week can grow to: the setting, or if auto, the height that keeps at least 3 weeks on screen
function M.cell_cap(H, setting)
  return tonumber(setting) or math.max(M.cell_height(H, setting), math.floor(H / 3) - 1)
end

--- Number of weeks that fit on one screen (including 1 separator line between weeks)
function M.weeks_per_screen(H, ch)
  return math.max(1, math.ceil(H / (ch + 1)))
end

local dw = vim.fn.strdisplaywidth

local ASCII = { ["─"] = "-", ["│"] = "|", ["•"] = "*" } -- any other grid character: +

--- Grid character ch, or its ASCII fallback if it is displayed two cells wide ('ambiwidth' = double)
function M.char(ch)
  return dw(ch) == 1 and ch or ASCII[ch] or "+"
end

local ROUND = { ["┌"] = "╭", ["┐"] = "╮", ["└"] = "╰", ["┘"] = "╯" }

--- Corner characters. Replaced with rounded characters when the round_corners option is on
function M.corner(ch)
  ch = M.char(ch)
  if require("calendric.config").options.round_corners then
    return ROUND[ch] or ch
  end
  return ch
end

--- Width of the area spanning columns c1..c2 (the `│` separator positions in between become spaces)
function M.span_width(widths, c1, c2)
  local w = c2 - c1
  for c = c1, c2 do
    w = w + widths[c]
  end
  return w
end

--- Checkbox mark of a TODO event (ev.done: nil = not a TODO, false = open, true = done), with a trailing space:
--- many fonts draw the box glyph two cells wide over its one-cell width, which would cover the next character
function M.checkbox(ev)
  return ev.done == nil and "" or ev.done and "☒ " or "☐ "
end

--- Title as one line: an externally written title may contain line breaks, which a buffer line cannot hold
function M.oneline(title)
  return (title:gsub("[\r\n]+", " "))
end

--- Event title shown in calendar cells: checkbox, recurrence mark, title
function M.title(ev)
  return M.checkbox(ev) .. (ev.rrule and "↻" or "") .. M.oneline(ev.title)
end

--- text followed by ` · location` when the location (iCalendar LOCATION) is set and the whole fits in display width w; otherwise text unchanged
function M.with_location(text, loc, w)
  if type(loc) ~= "string" or not loc:find("%S") then
    return text
  end
  local s = text .. " · " .. M.oneline(loc)
  return dw(M.expand_tabs(s)) <= w and s or text
end

--- Expand tabs to tabstop spaces relative to the string start (a tab's width depends on its screen column, which would misalign line widths)
function M.expand_tabs(s)
  if not s:find("\t", 1, true) then
    return s
  end
  local ts, out, col = vim.o.tabstop, {}, 0
  for _, ch in ipairs(vim.fn.split(s, "\\zs")) do
    if ch == "\t" then
      ch = string.rep(" ", ts - col % ts)
    end
    out[#out + 1] = ch
    col = col + dw(ch)
  end
  return table.concat(out)
end

local cache, cache_n, cache_aw = {}, 0, nil

--- Drop the strings fitted under another 'ambiwidth' (called before each draw)
function M.sync_ambiwidth()
  if cache_aw ~= vim.o.ambiwidth then
    cache, cache_n, cache_aw = {}, 0, vim.o.ambiwidth
  end
end

--- String fitted exactly to display width w. Overflow is shortened with a trailing `..`; shortfall (including at wide-character boundaries) is padded with spaces.
--- Results are cached per (string, width).
function M.fit(s, w)
  if w <= 0 then
    return ""
  end
  local key = w .. ":" .. s
  local hit = cache[key]
  if hit then
    return hit
  end
  local res
  if not s:find("[^ -~]") then -- printable ASCII only: width = byte length (skips per-character width calls on cold renders)
    local keep = w > 2 and w - 2 or w
    res = #s <= w and (s .. string.rep(" ", w - #s)) or (s:sub(1, keep) .. (w > 2 and ".." or ""))
  else
    s = M.expand_tabs(s)
    local width = dw(s)
    if width <= w then
      res = s .. string.rep(" ", w - width)
    else
      local keep = w > 2 and w - 2 or w
      local out, used = {}, 0
      for _, ch in ipairs(vim.fn.split(s, "\\zs")) do
        local cwid = dw(ch)
        if used + cwid > keep then
          break
        end
        out[#out + 1] = ch
        used = used + cwid
      end
      local suffix = w > 2 and ".." or ""
      res = table.concat(out) .. suffix .. string.rep(" ", w - used - #suffix)
    end
  end
  if cache_n >= 5000 then
    cache, cache_n = {}, 0
  end
  cache[key], cache_n = res, cache_n + 1
  return res
end

return M
