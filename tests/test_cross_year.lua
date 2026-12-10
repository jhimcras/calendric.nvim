-- Events stored in another year's file but shown in year Y (display time zone shift, multi-year spans)
local eq = MiniTest.expect.equality
local H = require("helpers")
local model = require("calendric.model")

local T = MiniTest.new_set()

local function ids(list)
  local out = {}
  for _, ev in ipairs(list) do
    out[#out + 1] = ev.id
  end
  table.sort(out)
  return out
end

local function write_year(dir, year, events)
  H.write(string.format("%s/default/%d.json", dir, year), vim.json.encode({ version = 1, year = year, events = events }))
end

local function span_in(tzname)
  local m = model.new({ display_tz = tzname })
  return function(ev)
    return m:span(ev)
  end
end

T["previous-year event shown on Jan 1 in the display time zone"] = function()
  local dir = H.tmpdir()
  -- LA 2025-12-31 23:00 = Seoul 2026-01-01 16:00
  write_year(dir, 2025, { { id = "la", title = "la", start = "2025-12-31T23:00", ["end"] = "2025-12-31T23:30", tz = "America/Los_Angeles" } })
  eq(ids(H.store({ dir = dir }):events_for_year(2026, nil, span_in("Asia/Seoul"))), { "la" })
  -- In its own time zone it stays in 2025
  eq(ids(H.store({ dir = dir }):events_for_year(2026, nil, span_in("America/Los_Angeles"))), {})
end

T["next-year event shown on Dec 31 in the display time zone"] = function()
  local dir = H.tmpdir()
  -- Seoul 2027-01-01 05:00 = LA 2026-12-31 12:00
  write_year(dir, 2027, {
    { id = "seoul", title = "seoul", start = "2027-01-01T05:00", ["end"] = "2027-01-01T06:00", tz = "Asia/Seoul" },
    { id = "later", title = "later", start = "2027-01-01T20:00", ["end"] = "2027-01-01T21:00", tz = "Asia/Seoul" },
  })
  eq(ids(H.store({ dir = dir }):events_for_year(2026, nil, span_in("America/Los_Angeles"))), { "seoul" })
end

T["multi-year span starting two or more years earlier"] = function()
  local dir = H.tmpdir()
  write_year(dir, 2023, { { id = "long", title = "long", start = "2023-06-01", ["end"] = "2026-03-01", all_day = true } })
  write_year(dir, 2024, { { id = "ended", title = "ended", start = "2024-06-01", ["end"] = "2025-03-01", all_day = true } })
  eq(ids(H.store({ dir = dir }):events_for_year(2026)), { "long" })
  eq(ids(H.store({ dir = dir }):events_for_year(2026, nil, span_in("Asia/Seoul"))), { "long" })
end

local child = MiniTest.new_child_neovim()

local function open_day(dir, tzname, day)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = %q, default_view = "day" })
    vim.cmd("Calendric goto %s")
  ]], dir, tzname, day))
  return child.lua_get(string.format([[(function()
    local s = require("calendric").session
    local out = {}
    for _, ev in ipairs(s.model:events_on(require("calendric.date").parse_iso(%q))) do
      out[#out + 1] = ev.id
    end
    table.sort(out)
    return out
  end)()]], day))
end

T["goto Jan 1 shows the shifted and the multi-year events"] = function()
  local dir = H.tmpdir()
  write_year(dir, 2023, { { id = "long", title = "long", start = "2023-06-01", ["end"] = "2026-03-01", all_day = true } })
  write_year(dir, 2025, { { id = "la", title = "la", start = "2025-12-31T23:00", ["end"] = "2025-12-31T23:30", tz = "America/Los_Angeles" } })
  eq(open_day(dir, "Asia/Seoul", "2026-01-01"), { "la", "long" })
  -- A whole-calendar reload (watch, holiday sync) keeps them
  eq(child.lua_get([[(function()
    local s = require("calendric").session
    require("calendric.render").reload(s, "default", nil)
    local out = {}
    for _, ev in ipairs(s.model:events_on(require("calendric.date").parse_iso("2026-01-01"))) do
      out[#out + 1] = ev.id
    end
    table.sort(out)
    return out
  end)()]]), { "la", "long" })
  child.stop()
end

T["goto Dec 31 shows the next-year event shifted back"] = function()
  local dir = H.tmpdir()
  write_year(dir, 2027, { { id = "seoul", title = "seoul", start = "2027-01-01T05:00", ["end"] = "2027-01-01T06:00", tz = "Asia/Seoul" } })
  eq(open_day(dir, "America/Los_Angeles", "2026-12-31"), { "seoul" })
  child.stop()
end

return T
