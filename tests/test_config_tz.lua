-- timezone / extra_timezones validation in setup() and open() cleanup on draw failure
local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

-- Open with a zone missing from the bundled data (tzdata = "bundled" default); returns the WARN messages
local function open_with(view, opts)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format(
    [[
    _G.warns = {}
    vim.notify = function(msg, level)
      if level == vim.log.levels.WARN then table.insert(_G.warns, msg) end
    end
    local opts = vim.json.decode(%q)
    opts.storage = { dir = %q }
    opts.default_view = %q
    require("calendric").setup(opts)
    require("calendric").open()
  ]],
    vim.json.encode(opts),
    H.tmpdir(),
    view
  ))
  return child.lua_get("_G.warns")
end

for _, view in ipairs({ "week", "day" }) do
  T["unknown timezone falls back to detection and the " .. view .. " view opens"] = function()
    local warns = open_with(view, { timezone = "Asia/Ho_Chi_Minh", extra_timezones = { "Asia/Tokyo", "US/Pacific" } })
    eq(child.lua_get("require('calendric.config').options.timezone"), vim.NIL)
    eq(child.lua_get("require('calendric.config').options.extra_timezones"), { "Asia/Tokyo" })
    eq(child.lua_get("require('calendric').session.view"), view)
    eq(#warns, 2)
    assert(warns[1]:find("Asia/Ho_Chi_Minh", 1, true), warns[1])
    assert(warns[2]:find("US/Pacific", 1, true), warns[2])
    child.stop()
  end
end

T["known timezones are kept without warnings"] = function()
  local warns = open_with("week", { timezone = "Asia/Seoul", extra_timezones = { "Asia/Tokyo" } })
  eq(child.lua_get("require('calendric.config').options.timezone"), "Asia/Seoul")
  eq(child.lua_get("require('calendric.config').options.extra_timezones"), { "Asia/Tokyo" })
  eq(warns, {})
  child.stop()
end

T["open() drops the session when the first draw fails"] = function()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[require("calendric").setup({ storage = { dir = %q } })]], H.tmpdir()))
  local ok = child.lua([[
    local render = require("calendric.render")
    local draw = render.draw
    render.draw = function() error("boom") end
    local ok = pcall(require("calendric").open)
    render.draw = draw
    return ok
  ]])
  eq(ok, false)
  eq(child.lua_get("require('calendric').session == nil"), true)
  child.lua([[require("calendric").open()]])
  eq(child.lua_get("require('calendric').session ~= nil"), true)
  child.stop()
end

return T
