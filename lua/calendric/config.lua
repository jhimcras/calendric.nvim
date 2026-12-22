local M = {}

M.defaults = {
  storage = { dir = nil }, -- nil = ~/.calendric (Windows: %LOCALAPPDATA%\.calendric)
  calendars = {},
  default_calendar = "default",
  timezone = nil,
  extra_timezones = {},
  tzdata = "bundled",
  week_start = 1,
  hide_weekend = false,
  default_view = "month",
  cell_height = "auto",
  slot_minutes = "auto", -- time step of the week/day views: "auto" (fit to window height) or 10-60 minutes (in 5-minute steps)
  day_start = 7,
  day_end = 20,
  day_detail_min_width = 30,
  border = "single",
  theme = nil, -- nil = follow vim 'background' | "light" | "dark" (switch with :Calendric theme)
  border_fade = 0.5, -- 0-1: ratio for blending the border color toward the background (0 = FloatBorder as is)
  round_corners = false, -- true: month/week view border corners become ╭ ╮ ╰ ╯
  span_continuation = "repeat",
  confirm_delete = true,
  holidays = {
    country = nil, -- ISO 3166 country code. nil = guess from the locale ($LANG)
    calendar = "holidays", -- name of the (read-only) calendar that stores holidays
    years_before = 1, -- number of past years to fetch, relative to this year
    years_after = 2, -- number of future years to fetch, relative to this year
    refresh_days = nil, -- auto-refresh interval (days). nil/0 = no auto-refresh
  },
  holiday_calendars = { "holidays" }, -- names of holiday calendars skipped by events with skip_weekend = "weekend+holiday"
  keymaps = {
    left = "h",
    down = "j",
    up = "k",
    right = "l",
    top = "gg",
    bottom = "G",
    week_start = { "0", "^" },
    week_end = "$",
    next_month = "]m",
    prev_month = "[m",
    next_year = "]y",
    prev_year = "[y",
    today = "t",
    new = "a",
    edit = { "i", "<CR>" },
    delete = "x",
    toggle_done = "T", -- check/uncheck a TODO event
    -- Operators: followed by a motion key (dl, d$), or pressed twice (dd) for the whole line
    operator_delete = "d",
    operator_delete_overlap = "D",
    operator_change = "c",
    operator_change_overlap = "C",
    operator_yank = "y",
    operator_yank_overlap = "Y",
    paste = "p",
    select_toggle = "v",
    select_row = "V",
    select_col = "<C-v>",
    select_clear = "<Esc>",
    next_event = "<Tab>",
    prev_event = "<S-Tab>",
    goto_next_event = "]e",
    goto_prev_event = "[e",
    view_month = "gm",
    view_week = "gw",
    view_day = "gd",
    search = "/",
    search_back = "?",
    search_next = "n",
    search_prev = "N",
    detail = "K",
    reload = "R",
    toggle_weekend = "zw",
    toggle_panel = "zp",
    calendars = "gC",
    undo = "u",
    redo = "<C-r>",
    scroll_down = "<C-e>",
    scroll_up = "<C-y>",
    page_down = "<C-f>",
    page_up = "<C-b>",
    scroll_cursor = "zz",
    scroll_cursor_top = { "z<CR>", "zt" },
    wheel_down = "<ScrollWheelDown>",
    wheel_up = "<ScrollWheelUp>",
    click = "<LeftMouse>",
    double_click = "<2-LeftMouse>",
    close = "gq",
  },
  -- Keys layered over keymaps only in visual mode (v / V / <C-v>)
  visual_keymaps = {
    visual_swap = "o",
    visual_add = { "A", "I" },
    visual_nop = { "a", "i" },
    visual_change = "c",
    visual_change_overlap = "C",
    visual_change_pick = "s",
    visual_change_pick_overlap = "S",
    visual_yank = "y",
    visual_yank_overlap = "Y",
    visual_delete = "d",
    visual_delete_overlap = "D",
    visual_delete_pick = "x",
    visual_delete_pick_overlap = "X",
  },
  -- Event color palette: name = { bg = pastel background, accent = start/end marker color } (a string sets only bg; accent is a darkened bg)
  colors = {
    coral = { bg = "#FFB3BA", accent = "#E07A84" },
    peach = { bg = "#FFD1A9", accent = "#DF9A62" },
    lemon = { bg = "#FFF0A6", accent = "#D9C25B" },
    lime = { bg = "#D4F0B4", accent = "#95C464" },
    mint = { bg = "#B5EAD7", accent = "#68BA9D" },
    sky = { bg = "#B8E0F6", accent = "#6BAAD0" },
    iris = { bg = "#C2CCF5", accent = "#7C8CD1" },
    lilac = { bg = "#DEC2F5", accent = "#A77CD1" },
    rose = { bg = "#F7C6E0", accent = "#CE82AA" },
    sand = { bg = "#E8DCC8", accent = "#B3A184" },
    -- Compatibility with old default color names
    red = { bg = "#FFB3BA", accent = "#E07A84" },
    green = { bg = "#D4F0B4", accent = "#95C464" },
    blue = { bg = "#B8E0F6", accent = "#6BAAD0" },
    yellow = { bg = "#FFF0A6", accent = "#D9C25B" },
  },
  -- Dark mode palette (Muted Pastel). Names missing here use the colors values
  colors_dark = {
    coral = { bg = "#B86B72", accent = "#E88D96" },
    peach = { bg = "#BD8960", accent = "#E5AB7E" },
    lemon = { bg = "#B5A454", accent = "#DEC96B" },
    lime = { bg = "#82A65B", accent = "#A3CC78" },
    mint = { bg = "#5CA188", accent = "#7EC9AE" },
    sky = { bg = "#5E93B3", accent = "#82B9DB" },
    iris = { bg = "#6F7CB3", accent = "#96A3DE" },
    lilac = { bg = "#8E70AB", accent = "#B896D9" },
    rose = { bg = "#B06F92", accent = "#DB93BA" },
    sand = { bg = "#998C76", accent = "#BFB199" },
    red = { bg = "#B86B72", accent = "#E88D96" },
    green = { bg = "#82A65B", accent = "#A3CC78" },
    blue = { bg = "#5E93B3", accent = "#82B9DB" },
    yellow = { bg = "#B5A454", accent = "#DEC96B" },
  },
}

M.options = vim.deepcopy(M.defaults)

local function is_hex(c)
  return type(c) == "string" and c:match("^#%x%x%x%x%x%x$") ~= nil
end

--- Replace invalid values of the palette option key ("colors"|"colors_dark") by the defaults, or drop them if there is none
local function check_palette(key)
  local default = vim.deepcopy(M.defaults[key])
  local colors = M.options[key]
  if type(colors) ~= "table" or colors[1] ~= nil then
    vim.notify(("calendric: %s must be a table of name = color; using the default palette"):format(key), vim.log.levels.WARN)
    M.options[key] = default
    return
  end
  for name, c in pairs(colors) do
    local t = type(c) == "table" and c or { bg = c }
    if type(name) ~= "string" or not is_hex(t.bg) then
      vim.notify(
        ('calendric: %s.%s must be "#RRGGBB" or { bg = "#RRGGBB", accent = "#RRGGBB" }; ignoring it'):format(key, name),
        vim.log.levels.WARN
      )
      colors[name] = default[name]
    elseif t.accent ~= nil and not is_hex(t.accent) then
      vim.notify(('calendric: %s.%s.accent must be "#RRGGBB"; ignoring it'):format(key, name), vim.log.levels.WARN)
      colors[name] = { bg = t.bg, accent = default[name] and default[name].accent }
    end
  end
end

--- Leave each key of the option key ("keymaps"|"visual_keymaps") to one action, with a warning: a key set by the user (opts)
--- wins over a default one, then the first action name in alphabetical order. visual_nop yields to any other action silently
local function check_keymaps(key, opts)
  local keymaps, user = M.options[key], opts and opts[key] or {}
  local function rank(name)
    return name == "visual_nop" and 3 or user[name] == nil and 2 or 1
  end
  local names = vim.tbl_filter(function(name) -- unknown names are never mapped
    return M.defaults[key][name] ~= nil or require("calendric.actions")[name] ~= nil
  end, vim.tbl_keys(keymaps))
  table.sort(names, function(a, b)
    local ra, rb = rank(a), rank(b)
    return ra ~= rb and ra < rb or ra == rb and a < b
  end)
  local owner = {} -- [key code] = action name
  for _, name in ipairs(names) do
    local keys = keymaps[name]
    keymaps[name] = keys and vim.tbl_filter(function(lhs)
      local code = vim.keycode(lhs)
      local by = owner[code] or name
      owner[code] = by
      if by ~= name and name ~= "visual_nop" then
        vim.notify(("calendric: %s: %s is set for both %s and %s; using %s"):format(key, lhs, by, name, by), vim.log.levels.WARN)
      end
      return by == name
    end, type(keys) == "table" and keys or { keys })
  end
end

function M.setup(opts)
  -- List values (keymaps etc.) are replaced, not merged (vim.tbl_deep_extend behavior).
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  local ws = M.options.week_start
  if ws ~= 0 and ws ~= 1 then
    vim.notify("calendric: week_start must be 1 (Monday) or 0 (Sunday); using 1", vim.log.levels.WARN)
    M.options.week_start = M.defaults.week_start
  end
  local dv = M.options.default_view
  if dv ~= "month" and dv ~= "week" and dv ~= "day" then
    vim.notify('calendric: default_view must be "month", "week" or "day"; using "month"', vim.log.levels.WARN)
    M.options.default_view = M.defaults.default_view
  end
  local sm = M.options.slot_minutes
  if sm ~= "auto" and (type(sm) ~= "number" or sm % 5 ~= 0 or sm < 10 or sm > 60) then
    vim.notify('calendric: slot_minutes must be "auto" or 10..60 in steps of 5; using "auto"', vim.log.levels.WARN)
    M.options.slot_minutes = M.defaults.slot_minutes
  end
  local ch = M.options.cell_height
  if ch ~= "auto" and (type(ch) ~= "number" or ch % 1 ~= 0 or ch < 1) then
    vim.notify('calendric: cell_height must be "auto" or a positive integer; using "auto"', vim.log.levels.WARN)
    M.options.cell_height = M.defaults.cell_height
  end
  local ds, de = M.options.day_start, M.options.day_end
  if type(ds) ~= "number" or type(de) ~= "number" or ds % 1 ~= 0 or de % 1 ~= 0 or ds < 0 or de > 24 or ds >= de then
    vim.notify(
      ("calendric: day_start/day_end must be integers with 0 <= day_start < day_end <= 24; using %d/%d"):format(
        M.defaults.day_start,
        M.defaults.day_end
      ),
      vim.log.levels.WARN
    )
    M.options.day_start, M.options.day_end = M.defaults.day_start, M.defaults.day_end
  end
  local borders = { none = true, single = true, double = true, rounded = true, solid = true, shadow = true, bold = true }
  local b = M.options.border
  if type(b) ~= "table" and not borders[b] then
    vim.notify(
      'calendric: border must be "none", "single", "double", "rounded", "solid", "shadow", "bold" or a list of border characters; using "single"',
      vim.log.levels.WARN
    )
    M.options.border = M.defaults.border
  end
  check_keymaps("keymaps", opts)
  check_keymaps("visual_keymaps", opts)
  check_palette("colors")
  check_palette("colors_dark")
  local tz = require("calendric.tz")
  tz.source = M.options.tzdata
  tz.reset()
  -- Validate after tz.source is set: an unknown zone would make week/day views and date.today() throw
  local zone = M.options.timezone
  if zone ~= nil and not (type(zone) == "string" and tz.exists(zone)) then
    vim.notify(("calendric: unknown timezone %s; detecting the local time zone"):format(vim.inspect(zone)), vim.log.levels.WARN)
    M.options.timezone = nil
  end
  local extra = {}
  for _, z in ipairs(type(M.options.extra_timezones) == "table" and M.options.extra_timezones or {}) do
    if type(z) == "string" and tz.exists(z) then
      table.insert(extra, z)
    else
      vim.notify(("calendric: unknown timezone %s in extra_timezones; ignoring it"):format(vim.inspect(z)), vim.log.levels.WARN)
    end
  end
  M.options.extra_timezones = extra
  return M.options
end

--- Storage root directory
function M.storage_dir()
  local dir = M.options.storage.dir
  if dir then
    return vim.fn.expand(dir)
  end
  if vim.fn.has("win32") == 1 then
    return vim.fs.joinpath(vim.env.LOCALAPPDATA or vim.fn.expand("~"), ".calendric")
  end
  return vim.fs.joinpath(vim.fn.expand("~"), ".calendric")
end

return M
