-- Bulk delete benchmark (spec §7.3): deleting N events of one day with dd, then u / <C-r>, stays well under 1s at
-- 1,000 events and grows roughly linearly (each year file is locked and written once per operation, not once per event)
local H = require("helpers")

local T = MiniTest.new_set()

local child = MiniTest.new_child_neovim()

local LIMIT_MS = 1000

-- N timed events on 2026-12-10
local function write_events(dir, n)
  local events = {}
  for i = 0, n - 1 do
    local h = 8 + i % 12
    events[#events + 1] = {
      id = string.format("x%05d", i), title = string.format("Ev%04d", i), all_day = false, updated = "2026-12-09T00:00:00Z",
      start = string.format("2026-12-10T%02d:00:00", h), ["end"] = string.format("2026-12-10T%02d:30:00", h),
    }
  end
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = events }))
end

local MEASURE = [[
  local s = require("calendric").session
  local path = s.store:path("default", 2026)
  local rename = vim.uv.fs_rename
  local writes = 0
  vim.uv.fs_rename = function(from, to)
    if to == path then
      writes = writes + 1
    end
    return rename(from, to)
  end
  local function time(keys)
    writes = 0
    local t0 = vim.uv.hrtime()
    vim.api.nvim_feedkeys(vim.keycode(keys), "xt", false)
    local elapsed = (vim.uv.hrtime() - t0) / 1e6
    assert(writes == 1, string.format("%s replaced the year file %d times", keys, writes))
    return elapsed
  end
  local r = {}
  r.delete = time("dd")
  r.left = vim.tbl_count(s.model.events)
  r.undo = time("u")
  r.back = vim.tbl_count(s.model.events)
  r.redo = time("<C-r>")
  r.left2 = vim.tbl_count(s.model.events)
  vim.uv.fs_rename = rename
  return r
]]

local function measure(n)
  local dir = H.tmpdir()
  write_events(dir, n)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", hide_weekend = false })
    vim.notify = function() end
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.cmd("Calendric goto 2026-12-10")
  ]], dir))
  local r = child.lua_get("(function() " .. MEASURE .. " end)()")
  child.stop()
  assert(r.left == 0 and r.back == n and r.left2 == 0, vim.inspect(r))
  MiniTest.add_note(string.format("bench bulk delete %d: delete %.0fms, undo %.0fms, redo %.0fms", n, r.delete, r.undo, r.redo))
  return r
end

T["deleting 1,000 events of a day (and u / <C-r>) takes < 1s and grows roughly linearly from 200"] = function()
  local ratios = {}
  for i = 1, 3 do
    local small, big = measure(200), measure(1000)
    for _, k in ipairs({ "delete", "undo", "redo" }) do
      assert(big[k] < LIMIT_MS, string.format("%s of 1000 events took %.0fms >= %dms", k, big[k], LIMIT_MS))
    end
    ratios[i] = big.delete / math.max(small.delete, 1)
  end
  -- A single slow sample should not mask the scaling of the other pairs.
  table.sort(ratios)
  assert(ratios[2] < 12, string.format("median 1000/200 delete time ratio %.1f (expected < 12)", ratios[2]))
end

return T
