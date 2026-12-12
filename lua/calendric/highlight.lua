local M = {}

local TEXT = { light = 0x1E293B, dark = 0x0B0F19 } -- event text color (darker for the dark palette, whose backgrounds are mid-brightness)
local TEXT_ON_DARK = 0xF8FAFC -- for dark backgrounds where light text has higher contrast
local ACCENT_DARKEN = 0.35 -- colors without an accent: ratio for blending the background toward black
local DONE_FADE = 0.45 -- checked TODO events: ratio for blending text/background toward the Normal background
local derived = {} -- groups created by accent_group/bullet_group/done_group
local applied = {} -- name -> value last defined by setup (nvim_get_hl result)

local LINKS = {
  CalendricHeader = "Title",
  CalendricMonth = "Title",
  CalendricWeekend = "Comment",
  CalendricCursor = "Visual",
  CalendricSelected = "DiffChange",
  CalendricNow = "CursorLineNr",
  CalendricSearch = "Search",
  CalendricPanelTitle = "Title",
  CalendricPanelBlock = "CalendricCursor",
}

--- Weekday number (0=Sun, 6=Sat) -> weekend highlight group (nil for weekdays)
function M.weekday_group(wd)
  return wd == 6 and "CalendricSaturday" or wd == 0 and "CalendricSunday" or nil
end

local function cap(s)
  return s:sub(1, 1):upper() .. s:sub(2)
end

local function blend(fg, bg, ratio)
  local function ch(c, shift)
    return math.floor(c / 2 ^ shift) % 256
  end
  local out = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local v = ch(fg, shift) * (1 - ratio) + ch(bg, shift) * ratio
    out = out * 256 + math.floor(v + 0.5)
  end
  return out
end

--- Current color mode: config.theme ("light"|"dark"); if nil, follows vim 'background'
function M.mode()
  local theme = require("calendric.config").options.theme
  if theme == "light" or theme == "dark" then
    return theme
  end
  return vim.o.background == "dark" and "dark" or "light"
end

--- Event palette for the current mode: dark mode prefers colors_dark, missing names use colors
local function palette()
  local o = require("calendric.config").options
  if M.mode() ~= "dark" then
    return o.colors
  end
  return vim.tbl_extend("force", o.colors, o.colors_dark or {})
end

-- The default flag disappears when 'background' changes, so exclude it from the comparison
local function get(name)
  local hl = vim.api.nvim_get_hl(0, { name = name })
  hl.default = nil
  return hl
end

--- Define with default = true, but if the value is unchanged from what the previous setup defined (not overridden by the user), clear it and set the new value
local function set(name, spec)
  spec.default = true
  if applied[name] and vim.deep_equal(get(name), applied[name]) then
    vim.api.nvim_set_hl(0, name, {})
  end
  vim.api.nvim_set_hl(0, name, spec)
  applied[name] = get(name)
end

-- WCAG relative luminance and contrast ratio
local function luminance(c)
  local sum = 0
  for i, shift in ipairs({ 16, 8, 0 }) do
    local v = (math.floor(c / 2 ^ shift) % 256) / 255
    v = v <= 0.04045 and v / 12.92 or ((v + 0.055) / 1.055) ^ 2.4
    sum = sum + ({ 0.2126, 0.7152, 0.0722 })[i] * v
  end
  return sum
end

local function contrast(a, b)
  local la, lb = luminance(a), luminance(b)
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05)
end

--- Event text color with the higher contrast against the background
local function text_for(bg, dark)
  local text = TEXT[dark and "dark" or "light"]
  return contrast(TEXT_ON_DARK, bg) > contrast(text, bg) and TEXT_ON_DARK or text
end

function M.setup()
  for name, link in pairs(LINKS) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
  -- Border: blend the FloatBorder foreground toward the background by border_fade (fg only)
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  local float = vim.api.nvim_get_hl(0, { name = "FloatBorder", link = false })
  local base = float.fg or normal.fg
  local ratio = math.min(1, math.max(0, tonumber(require("calendric.config").options.border_fade) or 0))
  local bg = normal.bg or (vim.o.background == "dark" and 0x000000 or 0xffffff)
  set("CalendricBorder", { fg = base and blend(base, bg, ratio) or nil })
  -- Linking Normal would make its bg cover the cursor/selection background, so follow fg only
  set("CalendricDay", { fg = vim.api.nvim_get_hl(0, { name = "Normal", link = false }).fg })
  -- Today: Special foreground + bold/underline. Distinguishable by glyph style even under the cursor (background color)
  local special = vim.api.nvim_get_hl(0, { name = "Special", link = false })
  set("CalendricToday", { fg = special.fg, ctermfg = special.ctermfg, bold = true, underline = true })
  -- Saturday blue, Sunday red. Pick colors with enough contrast for the background brightness (default: user can override)
  local dark = M.mode() == "dark"
  set("CalendricSaturday", { fg = dark and "#61afef" or "#0550ae" })
  set("CalendricSunday", { fg = dark and "#e06c75" or "#cf222e" })
  set("CalendricNowSlot", { bg = dark and "#4a4531" or "#fff1b8" })
  -- Current time slot over event cells: underline only (in the CalendricNow color), so the event colors and text stay readable
  set("CalendricNowEvent", { underline = true, sp = vim.api.nvim_get_hl(0, { name = "CalendricNow", link = false }).fg })
  set("CalendricHiddenCursor", { blend = 100, nocombine = true })
  -- Week/day view cursor: the cursor background covers the event background, so add a text color contrasting with it when none is set
  local cur = vim.api.nvim_get_hl(0, { name = "CalendricCursor", link = false })
  set("CalendricCursorEvent", vim.tbl_extend("force", cur, { fg = cur.fg or cur.bg and text_for(cur.bg, dark) or nil }))
  -- Emphasized detail panel title: Title glyphs + underline on the block box background
  local title = vim.api.nvim_get_hl(0, { name = "CalendricPanelTitle", link = false })
  local block = vim.api.nvim_get_hl(0, { name = "CalendricPanelBlock", link = false })
  set("CalendricPanelTitleCursor", vim.tbl_extend("force", title, { bg = block.bg, ctermbg = block.ctermbg, underline = true }))
  -- Events: pastel background + shared text color, start/end cells use the accent background
  local colors = palette()
  local event_bg = dark and 0x5E93B3 or 0xB8E0F6
  set("CalendricEvent", { bg = event_bg, fg = text_for(event_bg, dark) })
  set("CalendricEventAccent", { bg = dark and "#82B9DB" or "#6BAAD0" })
  for name, c in pairs(colors) do
    local bg = tonumber((type(c) == "table" and c.bg or c):sub(2), 16)
    local accent = type(c) == "table" and c.accent and tonumber(c.accent:sub(2), 16) or blend(bg, 0, ACCENT_DARKEN)
    set("CalendricEvent" .. cap(name), { bg = bg, fg = text_for(bg, dark) })
    set("CalendricEvent" .. cap(name) .. "Accent", { bg = accent })
  end
  derived = {}
end

--- Palette color names of the current mode (sorted)
function M.color_names()
  local names = vim.tbl_keys(palette())
  table.sort(names)
  return names
end

--- Event color value -> highlight group. Highlight group name > palette name > CalendricEvent
function M.event_group(color)
  if not color then
    return "CalendricEvent"
  end
  if palette()[color] then
    return "CalendricEvent" .. cap(color)
  end
  if vim.fn.hlexists(color) == 1 then
    return color
  end
  return "CalendricEvent"
end

--- Event color value -> accent (start/end cell) highlight group. For a highlight group name, creates a group with its background darkened
function M.accent_group(color)
  local g = M.event_group(color)
  if g == "CalendricEvent" or palette()[color] then
    return g .. "Accent"
  end
  local name = "CalendricAccent_" .. g
  if not derived[name] then
    local bg = vim.api.nvim_get_hl(0, { name = g, link = false }).bg
    vim.api.nvim_set_hl(0, name, { bg = bg and blend(bg, 0, ACCENT_DARKEN) or nil })
    derived[name] = true
  end
  return name
end

--- Event color value -> bullet highlight group (uses the accent background color as foreground)
function M.bullet_group(color)
  local ag = M.accent_group(color)
  local name = "CalendricBullet_" .. ag
  if not derived[name] then
    vim.api.nvim_set_hl(0, name, { fg = vim.api.nvim_get_hl(0, { name = ag, link = false }).bg })
    derived[name] = true
  end
  return name
end

--- Dimmed version of group g for checked (done) TODO events: fg/bg blended toward the Normal background by DONE_FADE.
--- g nil = plain text (Normal foreground)
function M.done_group(g)
  local name = "CalendricDone_" .. (g or "Normal")
  if not derived[name] then
    local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
    local base = normal.bg or (vim.o.background == "dark" and 0x000000 or 0xffffff)
    local hl = g and vim.api.nvim_get_hl(0, { name = g, link = false }) or {}
    local fg = hl.fg or normal.fg
    vim.api.nvim_set_hl(0, name, { fg = fg and blend(fg, base, DONE_FADE) or nil, bg = hl.bg and blend(hl.bg, base, DONE_FADE) or nil })
    derived[name] = true
  end
  return name
end

--- Group of event ev: dimmed if it is a checked TODO (the search match highlight is kept as is)
function M.for_event(ev, g)
  if ev.done and g ~= "CalendricSearch" then
    return M.done_group(g)
  end
  return g
end

--- Accent cell highlight entry (drawn above the event background, below selection/cursor)
function M.accent(row, col, end_col, group)
  return { row = row, col = col, end_col = end_col, group = group, priority = 4150 }
end

local saved_guicursor
function M.hide_cursor()
  if not saved_guicursor then
    saved_guicursor = vim.o.guicursor
    vim.o.guicursor = "a:CalendricHiddenCursor"
  end
end

function M.restore_cursor()
  if saved_guicursor then
    vim.o.guicursor = saved_guicursor
    saved_guicursor = nil
  end
end

return M
