local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

-- Open with a restored session state while view.json says weekends are hidden
local function open_restored(d)
  local dir = H.tmpdir()
  H.write(dir .. "/view.json", vim.json.encode({ view = "month", panel = false, hide_weekend_override = true }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    require("calendric").open({ state = { view = "month", date = %q } })
  ]], dir, d))
end

local function cur() return child.lua_get("require('calendric').session.cursor.date") end

T["session restore onto a hidden weekend date snaps the cursor to a visible weekday"] = function()
  open_restored("2026-12-12") -- Saturday
  eq(child.lua_get("require('calendric.config').options.hide_weekend"), true)
  eq(cur(), "2026-12-14")
  local screen = tostring(child.get_screenshot())
  assert(screen:find("Mon") and not screen:find("Sat"), screen)
  assert(screen:find("│ 14 "), screen)
  child.type_keys("j")
  eq(cur(), "2026-12-21")
  child.type_keys("l")
  eq(cur(), "2026-12-22")
  child.stop()
end

T["session restore onto a weekday is unchanged"] = function()
  open_restored("2026-12-14")
  eq(cur(), "2026-12-14")
  child.stop()
end

T["opening on a weekend today with hidden weekends snaps the cursor to Monday"] = function()
  local dir = H.tmpdir()
  H.write(dir .. "/view.json", vim.json.encode({ view = "month", panel = false, hide_weekend_override = true }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 12, 12) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("Calendric")
  ]], dir))
  eq(cur(), "2026-12-14")
  child.stop()
end

T["session restore with an invalid saved date is ignored without error"] = function()
  for _, d in ipairs({ "garbage", "2026-02-30", "" }) do
    local dir = H.tmpdir()
    child.restart({ "-u", "tests/minimal_init.lua" })
    child.lua(string.format([[
      local date = require("calendric.date")
      date.today = function() return date.ymd(2026, 12, 14) end
      require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
      vim.cmd("only")
      vim.cmd("file calendric://month")
      vim.g.Calendric_state = vim.json.encode({ view = "month", date = %q })
      require("calendric").restore_session()
    ]], dir, d))
    eq(cur(), "2026-12-14")
    child.stop()
  end
end

T["subcommands after the calendar buffer is wiped reopen the calendar"] = function()
  local dir = H.tmpdir()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("Calendric")
    vim.cmd("enew")
  ]], dir))
  eq(child.lua_get("require('calendric').session == nil"), true)
  child.lua([[vim.cmd("Calendric goto 2026-12-25")]])
  eq(cur(), "2026-12-25")
  eq(child.lua_get("vim.api.nvim_buf_is_valid(require('calendric').session.buf)"), true)
  child.lua([[vim.cmd("enew")]])
  child.lua([[vim.cmd("Calendric view week")]])
  eq(child.lua_get("require('calendric').session.view"), "week")
  child.stop()
end

return T
