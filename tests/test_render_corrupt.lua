-- A corrupt year file warns again when the view comes back to that year (not on every redraw)
local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

T["corrupt year file"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

local function start(view)
  local dir = H.tmpdir()
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = { { id = "A", title = "Good", start = "2026-11-10", updated = "x" } } }))
  H.write(dir .. "/default/2030.json", '{"version":1,"events":[')
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", default_view = %q })
    vim.cmd("only")
    vim.cmd("Calendric")
    _G.warns = {}
    vim.notify = function(msg, level)
      if level == vim.log.levels.WARN and msg:find("2030.json", 1, true) then
        table.insert(_G.warns, msg)
      end
    end
  ]], dir, view))
  return dir
end

local function warns()
  return child.lua_get("#_G.warns")
end

for _, view in ipairs({ "month", "week", "day" }) do
  T["corrupt year file"]["warns again when revisiting the year, not on redraws (" .. view .. ")"] = function()
    local dir = start(view)
    eq(warns(), 0)
    child.cmd("Calendric goto 2030-06-15")
    local first = warns()
    assert(first > 0, "no warning on first visit")
    child.lua([[require("calendric.render").draw(require("calendric").session)]])
    child.cmd("Calendric goto 2030-06-16") -- moving within the year is not a revisit
    eq(warns(), first)
    child.cmd("Calendric goto 2026-11-24")
    eq(warns(), first)
    child.cmd("Calendric goto 2030-06-15")
    eq(warns(), 2 * first)
    -- After the file is fixed, the next revisit loads its events
    H.write(dir .. "/default/2030.json", vim.json.encode({ version = 1, year = 2030, events = { { id = "F", title = "Fixed", start = "2030-06-15", updated = "x" } } }))
    child.cmd("Calendric goto 2026-11-24")
    child.cmd("Calendric goto 2030-06-15")
    eq(warns(), 2 * first)
    eq(child.lua_get([[require("calendric").session.model.events.F ~= nil]]), true)
    -- Normal years stay cached across revisits
    eq(child.lua_get([[require("calendric").session.model.events.A ~= nil]]), true)
  end
end

return T
