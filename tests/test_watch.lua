local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop
local H = require("helpers")
local watch = require("calendric.storage.watch")

local T = MiniTest.new_set()

local function file(events, year)
  return vim.json.encode({ version = 1, year = year or 2026, events = events })
end

-- Store + start watching. calls: record of on_change calls
local function setup()
  local store, dir = H.store()
  assert(store:add(H.event({ id = "A", title = "a", start = "2026-11-02" })))
  assert(store:add(H.event({ id = "P", title = "p", start = "2025-05-02" })))
  local calls = {}
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  store:load_year("default", 2027)
  local w = watch.start(store)
  return store, dir, calls, w
end

local function wait(cond)
  return vim.wait(2000, cond, 10)
end

local function settle(ms)
  vim.wait(ms or 300, function() return false end, 10)
end

T["detects external edits: reloads only that year"] = function()
  local store, dir, calls, w = setup()
  local p25 = uv.fs_stat(dir .. "/default/2025.json").mtime.sec
  H.write(dir .. "/default/2026.json", file({ { id = "A", title = "외부", start = "2026-11-02", updated = "2099-01-01T00:00:00Z" } }))
  assert(wait(function() return #calls > 0 end))
  settle()
  eq(calls, { { "default", 2026 } })
  eq(store:load_year("default", 2026)[1].title, "외부")
  eq(store:load_year("default", 2025)[1].title, "p")
  eq(uv.fs_stat(dir .. "/default/2025.json").mtime.sec, p25)
  w:stop()
end

T["ignores our own writes"] = function()
  local store, _, calls, w = setup()
  assert(store:add(H.event({ id = "B", title = "b", start = "2026-11-03" })))
  assert(store:update(H.event({ id = "B", title = "b2", start = "2026-11-03" })))
  settle(400)
  eq(calls, {})
  w:stop()
end

T["debounce: consecutive changes are applied once"] = function()
  local _, dir, calls, w = setup()
  for i = 1, 4 do
    H.write(dir .. "/default/2026.json", file({ { id = "A", title = "v" .. i, start = "2026-11-02", updated = "2099-01-0" .. i .. "T00:00:00Z" } }))
    settle(20)
  end
  assert(wait(function() return #calls > 0 end))
  settle(300)
  eq(#calls, 1)
  w:stop()
end

T["detects year file creation/deletion"] = function()
  local store, dir, calls, w = setup()
  eq(#store:load_year("default", 2027), 0)
  H.write(dir .. "/default/2027.json", file({ { id = "N", title = "new", start = "2027-01-05" } }, 2027))
  assert(wait(function() return #calls > 0 end))
  eq(calls[1], { "default", 2027 })
  eq(store:load_year("default", 2027)[1].id, "N")
  calls[1] = nil
  vim.fn.delete(dir .. "/default/2027.json")
  assert(wait(function() return #calls > 0 end))
  eq(#store:load_year("default", 2027), 0)
  w:stop()
end

T["detects calendar directory addition/removal"] = function()
  local store, dir, calls, w = setup()
  vim.fn.mkdir(dir .. "/work", "p")
  assert(wait(function() return #calls > 0 end))
  eq(calls[1], { "work", nil })
  settle()
  calls = {}
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  H.write(dir .. "/work/2026.json", file({}))
  store:load_year("work", 2026)
  H.write(dir .. "/work/2026.json", file({ { id = "W", title = "w", start = "2026-01-02", updated = "2099-01-01T00:00:00Z" } }))
  assert(wait(function() return #calls > 0 end))
  eq(calls[1], { "work", 2026 }) -- the new calendar directory is watched too
  vim.fn.delete(dir .. "/work", "rf")
  assert(wait(function() return store.files.work == nil end))
  w:stop()
end

T["hidden directories are not watched as calendars"] = function()
  local store, dir, calls, w = setup()
  vim.fn.mkdir(dir .. "/.git", "p")
  vim.fn.mkdir(dir .. "/work", "p")
  assert(wait(function() return #calls > 0 end))
  settle()
  eq(w.handles[".git"], nil)
  eq(w.handles.work ~= nil, true)
  for _, c in ipairs(calls) do
    eq(c[1] ~= ".git", true)
  end
  w:stop()
end

T["a calendar directory restored after removal is reloaded from disk"] = function()
  local store, dir, calls, w = setup()
  local backup = dir .. "/../backup-" .. vim.fn.fnamemodify(dir, ":t")
  vim.fn.mkdir(backup, "p")
  uv.fs_copyfile(dir .. "/default/2026.json", backup .. "/2026.json")
  vim.fn.delete(dir .. "/default", "rf")
  assert(wait(function() return store.files.default == nil end))
  settle()
  -- the view reloads the removed calendar on on_change: the missing file is cached as empty
  eq(#store:load_year("default", 2026), 0)
  calls = {}
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  vim.fn.mkdir(dir .. "/default", "p")
  uv.fs_copyfile(backup .. "/2026.json", dir .. "/default/2026.json")
  assert(wait(function() return #calls > 0 end))
  eq(calls[1], { "default", nil })
  eq(store:load_year("default", 2026)[1].id, "A")
  vim.fn.delete(backup, "rf")
  w:stop()
end

T["a calendar directory removed and recreated within the debounce is watched again"] = function()
  local store, dir, calls, w = setup()
  vim.fn.delete(dir .. "/default", "rf")
  vim.fn.mkdir(dir .. "/default", "p")
  H.write(dir .. "/default/2026.json", file({ { id = "A", title = "a", start = "2026-11-02" } }))
  settle(400)
  eq(store:load_year("default", 2026)[1].title, "a")
  calls = {}
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  H.write(dir .. "/default/2026.json", file({ { id = "A", title = "외부", start = "2026-11-02", updated = "2099-01-01T00:00:00Z" } }))
  assert(wait(function() return #calls > 0 end))
  eq(store:load_year("default", 2026)[1].title, "외부")
  w:stop()
end

T["fallback: check_all applies external changes without watching"] = function()
  local store, dir, calls, w = setup()
  H.write(dir .. "/default/2026.json", file({ { id = "A", title = "외부", start = "2026-11-02", updated = "2099-01-01T00:00:00Z" } }))
  w:check_all() -- before the fs_event debounce
  eq(calls, { { "default", 2026 } })
  eq(store:load_year("default", 2026)[1].title, "외부")
  settle(300) -- a late fs_event is ignored as no change
  eq(#calls, 1)
  w:stop()
end

return T
