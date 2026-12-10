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
