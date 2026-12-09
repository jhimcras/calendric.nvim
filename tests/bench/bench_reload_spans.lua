-- Reloading 1,000 all-day events that each span a year boundary must not stall the next motion.
-- Spans from the previous year's file used to be re-added when the following year loaded (seconds per reload).
local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()

local child = MiniTest.new_child_neovim()

local N, RELOAD_MS = 1000, 150

T["reloading 1,000 year-long spans takes < 150ms"] = function()
  local dir = H.tmpdir()
  local events = {}
  for i = 0, N - 1 do
    events[#events + 1] = { id = "event-" .. i, title = string.format("Project %04d", i), start = "2026-12-01", ["end"] = "2027-11-30" }
  end
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = events }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.columns, child.o.lines = 120, 40
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric goto 2026-12-09")
  ]], dir))
  local r = child.lua_get([[(function()
    local s = require("calendric").session
    local render = require("calendric.render")
    local t = {}
    for i = 1, 5 do
      local t0 = vim.uv.hrtime()
      render.reload_all(s)
      t[i] = (vim.uv.hrtime() - t0) / 1e6
    end
    table.sort(t)
    return { ms = t[3], n = vim.tbl_count(s.model.events) }
  end)()]])
  MiniTest.add_note(string.format("bench reload 1,000 year-long spans: %.1fms", r.ms))
  eq(r.n, N)
  assert(r.ms < RELOAD_MS, string.format("reload %.1fms >= %dms", r.ms, RELOAD_MS))
  child.stop()
end

return T
