local eq = MiniTest.expect.equality
local config = require("calendric.config")

local T = MiniTest.new_set({ hooks = { post_case = function() config.setup({}) end } })

T["slot_minutes: defaults to auto"] = function()
  eq(config.setup({}).slot_minutes, "auto")
  eq(config.setup({ slot_minutes = 30 }).slot_minutes, 30)
end

T["slot_minutes: values between 10 and 60 in 5-minute steps are kept"] = function()
  for _, v in ipairs({ 10, 15, 20, 45, 60 }) do
    eq(config.setup({ slot_minutes = v }).slot_minutes, v)
  end
end

T["slot_minutes: out-of-range or off-step values fall back to the default"] = function()
  local notify = vim.notify
  vim.notify = function() end
  for _, v in ipairs({ 5, 12, 65, 0, -10, "30" }) do
    eq(config.setup({ slot_minutes = v }).slot_minutes, "auto")
  end
  vim.notify = notify
end

T["cell_height: auto and positive integers are kept"] = function()
  eq(config.setup({}).cell_height, "auto")
  for _, v in ipairs({ 1, 3, 8 }) do
    eq(config.setup({ cell_height = v }).cell_height, v)
  end
end

T["cell_height: invalid values fall back to the default with a warning"] = function()
  local notify = vim.notify
  local warned = 0
  vim.notify = function() warned = warned + 1 end
  for _, v in ipairs({ 0, -3, 2.5, "abc", "4" }) do
    eq(config.setup({ cell_height = v }).cell_height, "auto")
  end
  vim.notify = notify
  eq(warned, 5)
end

T["day_start/day_end: valid ranges are kept"] = function()
  local o = config.setup({ day_start = 0, day_end = 24 })
  eq({ o.day_start, o.day_end }, { 0, 24 })
  o = config.setup({ day_start = 9, day_end = 18 })
  eq({ o.day_start, o.day_end }, { 9, 18 })
end

T["day_start/day_end: invalid ranges fall back to the defaults with a warning"] = function()
  local notify = vim.notify
  local warned = 0
  vim.notify = function() warned = warned + 1 end
  local cases = {
    { day_start = 20, day_end = 7 },
    { day_start = 10, day_end = 10 },
    { day_start = -1, day_end = 20 },
    { day_start = 7, day_end = 25 },
    { day_start = 7.5, day_end = 20 },
    { day_start = "7", day_end = 20 },
  }
  for _, c in ipairs(cases) do
    local o = config.setup(c)
    eq({ o.day_start, o.day_end }, { config.defaults.day_start, config.defaults.day_end })
  end
  vim.notify = notify
  eq(warned, #cases)
end

T["border: valid names and tables are kept"] = function()
  for _, v in ipairs({ "none", "single", "double", "rounded", "solid", "shadow", "bold" }) do
    eq(config.setup({ border = v }).border, v)
  end
  local t = { "+", "-", "+", "|", "+", "-", "+", "|" }
  eq(config.setup({ border = t }).border, t)
end

T["border: invalid values fall back to the default with a warning"] = function()
  local notify = vim.notify
  local warned = 0
  vim.notify = function() warned = warned + 1 end
  for _, v in ipairs({ "bogus", 1, true }) do
    eq(config.setup({ border = v }).border, "single")
  end
  vim.notify = notify
  eq(warned, 3)
end

--- Run fn with vim.notify captured; returns the messages
local function warnings(fn)
  local notify, out = vim.notify, {}
  vim.notify = function(msg) table.insert(out, msg) end
  local ok, err = pcall(fn)
  vim.notify = notify
  if not ok then
    error(err, 0)
  end
  return out
end

T["week_start: 0 and 1 are kept, other values fall back to Monday with a warning"] = function()
  eq(#warnings(function()
    for _, v in ipairs({ 0, 1 }) do
      eq(config.setup({ week_start = v }).week_start, v)
    end
  end), 0)
  eq(#warnings(function()
    for _, v in ipairs({ "monday", "1", 2, -1, 0.5, false }) do
      eq(config.setup({ week_start = v }).week_start, 1)
    end
  end), 6)
end

T["default_view: month/week/day are kept, other values fall back to month with a warning"] = function()
  eq(#warnings(function()
    for _, v in ipairs({ "month", "week", "day" }) do
      eq(config.setup({ default_view = v }).default_view, v)
    end
  end), 0)
  eq(#warnings(function()
    for _, v in ipairs({ "agenda", "Month", 1, false }) do
      eq(config.setup({ default_view = v }).default_view, "month")
    end
  end), 4)
end

T["colors: valid entries are kept without a warning"] = function()
  eq(#warnings(function()
    local o = config.setup({
      colors = { teal = "#008080", coral = "#ffffff", navy = { bg = "#000080", accent = "#0000ff" }, mint = { accent = "#123456" } },
      colors_dark = { teal = { bg = "#004040" } },
    })
    eq(o.colors.teal, "#008080")
    eq(o.colors.coral, "#ffffff")
    eq(o.colors.navy, { bg = "#000080", accent = "#0000ff" })
    eq(o.colors.mint, { bg = config.defaults.colors.mint.bg, accent = "#123456" })
    eq(o.colors_dark.teal, { bg = "#004040" })
  end), 0)
end

T["colors: invalid entries are ignored with a warning and highlights still load"] = function()
  local highlight = require("calendric.highlight")
  for _, key in ipairs({ "colors", "colors_dark" }) do
    local default = config.defaults[key]
    for _, v in ipairs({ "teal", "#fff", "#12345g", "#1234567", 5, true, { bg = "teal" }, { "#123456" } }) do
      local msgs = warnings(function()
        local o = config.setup({ theme = key == "colors" and "light" or "dark", [key] = { teal = v, coral = v, ok = "#010203" } })
        eq(o[key].teal, nil)
        eq(o[key].coral, default.coral)
        eq(o[key].ok, "#010203")
        highlight.setup()
      end)
      eq(#msgs, 2)
      eq(msgs[1]:find(key .. ".", 1, true) ~= nil, true)
    end
    -- Only the accent is invalid: the background stays
    local user = { bg = "#112233", accent = "teal" }
    eq(#warnings(function()
      local o = config.setup({ [key] = { teal = user, coral = user } })
      eq(o[key].teal, { bg = "#112233" })
      eq(o[key].coral, { bg = "#112233", accent = default.coral.accent })
      highlight.setup()
    end), 2)
    eq(user.accent, "teal")
    -- The palette itself is not a name -> color table
    for _, v in ipairs({ "teal", 5, { "#123456" } }) do
      eq(#warnings(function()
        eq(config.setup({ [key] = v })[key], default)
        highlight.setup()
      end), 1)
    end
  end
end

-- Set up keymaps with opts. Returns the warnings
local function keymap_warnings(opts)
  local notify, msgs = vim.notify, {}
  vim.notify = function(m) msgs[#msgs + 1] = m end
  config.setup(opts)
  vim.notify = notify
  return msgs
end

T["keymaps: the defaults have no conflict"] = function()
  eq(keymap_warnings({}), {})
  eq(config.options.keymaps.edit, { "i", "<CR>" })
end

T["keymaps: a user key wins over the default key of another action, with a warning"] = function()
  eq(keymap_warnings({ keymaps = { new = "n" } }), { "calendric: keymaps: n is set for both new and search_next; using new" })
  eq({ config.options.keymaps.new, config.options.keymaps.search_next }, { { "n" }, {} })
  -- other keys of the losing action stay; the same key in another notation is a conflict too
  eq(#keymap_warnings({ keymaps = { new = "i", today = "<c-R>" } }), 2)
  eq({ config.options.keymaps.edit, config.options.keymaps.redo }, { { "<CR>" }, {} })
  -- no conflict once the other action is disabled or moved
  eq(keymap_warnings({ keymaps = { new = "n", search_next = false, today = "x", delete = "X" } }), {})
end

T["keymaps: two user keys in conflict resolve in alphabetical order of the action names"] = function()
  eq(keymap_warnings({ keymaps = { today = "Q", new = "Q" } }), { "calendric: keymaps: Q is set for both new and today; using new" })
  eq({ config.options.keymaps.new, config.options.keymaps.today }, { { "Q" }, {} })
end

T["keymaps: unknown actions take no key and visual_nop yields without a warning"] = function()
  eq(keymap_warnings({ keymaps = { no_such_action = "n" }, visual_keymaps = { visual_yank = "a" } }), {})
  eq(config.options.keymaps.search_next, { "n" })
  eq({ config.options.visual_keymaps.visual_yank, config.options.visual_keymaps.visual_nop }, { { "a" }, { "i" } })
  eq(#keymap_warnings({ visual_keymaps = { visual_yank = "d" } }), 1)
end

T["timezone: setup() again applies the new value to the cached local zone"] = function()
  local tz = require("calendric.tz")
  config.setup({ timezone = "Europe/Paris" })
  eq(tz.local_zone(), "Europe/Paris")
  config.setup({ timezone = "Asia/Tokyo" })
  eq(tz.local_zone(), "Asia/Tokyo")
  -- Removing timezone goes back to detection instead of keeping the old value
  local detect = tz.detect
  tz.detect = function() return "America/Chicago" end
  config.setup({})
  eq(tz.local_zone(), "America/Chicago")
  tz.detect = detect
end

T["timezone: setup() clears the :Calendric timezone display override"] = function()
  local tz = require("calendric.tz")
  config.setup({ timezone = "Europe/Paris" })
  tz.set_display_zone("America/New_York")
  eq(tz.local_zone(), "America/New_York")
  config.setup({ timezone = "Asia/Tokyo" })
  eq(tz.local_zone(), "Asia/Tokyo")
end

return T
