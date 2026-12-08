-- M6 benchmark (spec §7.3, §10.2): with 1,000 events, month view redraw < 5ms, cursor movement < 1ms
local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()

local child = MiniTest.new_child_neovim()

local N = 1000
local RENDER_MS, CURSOR_MS = 5, 1

-- N events in 2026 (mix of single/timed/span) + some recurring events
local function write_events(dir)
  local date = require("calendric.date")
  local base = date.ymd(2026, 1, 1)
  local events = {}
  for i = 1, N do
    local d = base + (i * 7) % 365
    local ev = { id = string.format("B%04d", i), title = "일정 " .. i .. " benchmark", start = date.format(d), updated = "2026-01-01T00:00:00Z" }
    if i % 3 == 0 then
      ev.start = ev.start .. "T10:00"
      ev.tz = "Asia/Seoul"
      ev.all_day = false
    elseif i % 5 == 0 then
      ev["end"] = date.format(d + 1 + i % 6)
    end
    events[#events + 1] = ev
  end
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = events }))
  H.write(dir .. "/default/recurring.json", vim.json.encode({
    version = 1,
    events = {
      { id = "R1", title = "주간회의", start = "2026-01-05T10:00", tz = "Asia/Seoul", rrule = "FREQ=WEEKLY;BYDAY=MO,WE" },
      { id = "R2", title = "월말", start = "2026-01-31", rrule = "FREQ=MONTHLY;BYMONTHDAY=-1" },
    },
  }))
end

-- Measurement returning the median (ms). Repeats and takes the median so a few outliers (GC etc.) don't skew it.
local MEASURE = [[
  local function median(fn, n)
    local t = {}
    for i = 1, n do
      local t0 = vim.uv.hrtime()
      fn()
      t[i] = (vim.uv.hrtime() - t0) / 1e6
    end
    table.sort(t)
    return t[math.ceil(n / 2)]
  end
  local s = require("calendric").session
  local render = require("calendric.render")
  local actions = require("calendric.actions")
  render.draw(s) -- warm-up (year loading, caches)
  local draw = median(function() render.draw(s) end, 30)
  local cur = median(function() actions.right() end, 30) -- movement within the same screen (no redraw)
  return { draw = draw, cursor = cur }
]]

local function measure(columns, lines)
  child.o.columns, child.o.lines = columns, lines
  return child.lua_get("(function() " .. MEASURE .. " end)()")
end

T["1,000 events: month view redraw < 5ms, cursor movement < 1ms"] = function()
  local dir = H.tmpdir()
  write_events(dir)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 6, 15) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
  for _, size in ipairs({ { 120, 40 }, { 200, 60 } }) do
    local r = measure(size[1], size[2])
    MiniTest.add_note(string.format("bench %dx%d: draw %.2fms, cursor %.3fms", size[1], size[2], r.draw, r.cursor))
    assert(r.draw < RENDER_MS, string.format("month view redraw %.2fms >= %dms (%dx%d)", r.draw, RENDER_MS, size[1], size[2]))
    assert(r.cursor < CURSOR_MS, string.format("cursor movement %.3fms >= %dms (%dx%d)", r.cursor, CURSOR_MS, size[1], size[2]))
  end
  eq(child.lua_get([[vim.tbl_count(require("calendric").session.model.events) >= 1000]]), true)
  child.stop()
end

return T
