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

return T
