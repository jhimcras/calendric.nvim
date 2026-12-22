local eq = MiniTest.expect.equality
local config = require("calendric.config")
local viewstate = require("calendric.viewstate")

local root
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      root = vim.fn.tempname()
      vim.fn.mkdir(root, "p")
    end,
    post_case = function()
      vim.fn.setfperm(root, "rwxr-xr-x")
      vim.fn.delete(root, "rf")
      config.setup({})
    end,
  },
})

T["save then load round-trips the settings"] = function()
  config.setup({ storage = { dir = root .. "/data" }, hide_weekend = true })
  viewstate.save({ view = "week", panel_on = true, hide_weekend_override = true })
  eq(viewstate.load(), { view = "week", panel = true, hide_weekend = true })
end

T["view changes leave weekend visibility to configuration"] = function()
  config.setup({ storage = { dir = root } })
  vim.fn.writefile({ '{"view":"month","hide_weekend":false}' }, root .. "/view.json")
  eq(viewstate.load(), { view = "month" })
  viewstate.save({ view = "week", panel_on = true })
  eq(viewstate.load(), { view = "week", panel = true })
end

T["save ignores a storage directory that cannot be created"] = function()
  local ro = root .. "/ro"
  vim.fn.mkdir(ro, "p")
  vim.fn.setfperm(ro, "r-xr-xr-x")
  config.setup({ storage = { dir = ro .. "/data" } })
  local ok, err = pcall(viewstate.save, { view = "week", panel_on = false })
  eq({ ok, err }, { true, nil })
  eq(viewstate.load(), {})
end

return T
