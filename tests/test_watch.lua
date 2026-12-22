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

T["a storage root created after the start is detected, and the parent is no longer watched"] = function()
  local base = H.tmpdir()
  local store = H.store({ dir = base .. "/sync/deep/root" })
  local calls = {}
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  store:events_for_year(2026)
  local w = watch.start(store)
  -- One step at a time
  vim.fn.mkdir(base .. "/sync", "p")
  settle()
  eq(calls, {})
  -- The rest together with a file
  H.write(base .. "/sync/deep/root/ext/2026.json", file({ { id = "E", title = "e", start = "2026-12-22" } }))
  assert(wait(function() return #calls > 0 end))
  settle()
  eq(calls[1], { "ext", nil })
  eq(store:events_for_year(2026)[1].id, "E")
  eq(w.up, nil)
  -- From here on the normal watch
  calls = {}
  H.write(base .. "/sync/deep/root/ext/2026.json", file({ { id = "E", title = "e2", start = "2026-12-22" } }))
  assert(wait(function() return #calls > 0 end))
  eq(calls[1], { "ext", 2026 })
  -- Removed and created again
  vim.fn.delete(base .. "/sync", "rf")
  assert(wait(function() return store.files.ext == nil end))
  settle()
  calls = {}
  H.write(base .. "/sync/deep/root/ext/2026.json", file({ { id = "F", title = "f", start = "2026-12-22" } }))
  assert(wait(function() return #calls > 0 end))
  eq(store:events_for_year(2026)[1].id, "F")
  w:stop()
end

T["a missing storage root: unrelated files next to it are ignored, stop closes the watch"] = function()
  local base = H.tmpdir()
  local w = watch.start((H.store({ dir = base .. "/root" })))
  local up = w.up.handle
  local synced = 0
  w.sync = function()
    synced = synced + 1
    return {}, {}
  end
  H.write(base .. "/noise", "x")
  settle()
  eq(synced, 0)
  w:stop()
  eq(up:is_closing(), true)
end

T["a year file that was never loaded: only one that shown years need is loaded"] = function()
  local store, dir, calls, w = setup()
  store:events_for_year(2026)
  H.write(dir .. "/default/2023.json", file({ { id = "O", title = "old", start = "2023-01-01", ["end"] = "2023-12-31" } }, 2023))
  H.write(dir .. "/default/2030.json", file({ { id = "L", title = "later", start = "2030-01-01" } }, 2030))
  settle()
  eq(calls, {})
  eq({ store.files.default[2023], store.files.default[2030] }, {})
  H.write(dir .. "/default/2024.json", file({ { id = "S", title = "span", start = "2024-01-01", ["end"] = "2026-12-31" } }, 2024))
  assert(wait(function() return #calls > 0 end))
  settle()
  eq(calls, { { "default", 2024 } })
  -- A file skipped before is noticed when it changes
  H.write(dir .. "/default/2023.json", file({ { id = "O", title = "old", start = "2023-01-01", ["end"] = "2026-12-31" } }, 2023))
  assert(wait(function() return #calls > 1 end))
  eq(calls[2], { "default", 2023 })
  w:stop()
end

T["screen: events of a new root and of a new old-year file appear without a key press"] = function()
  local dir = H.tmpdir() .. "/data"
  local child = MiniTest.new_child_neovim()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 12, 22) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
  ]], dir))
  local function shown(title)
    return wait(function()
      return child.lua_get([[(function(title)
        for _, ev in ipairs(require("calendric").session.model:events_on(require("calendric.date").ymd(2026, 12, 22))) do
          if ev.title == title then
            return true
          end
        end
        return false
      end)(...)]], { title })
    end)
  end
  H.write(dir .. "/ext/2026.json", file({ { id = "E", title = "First sync", start = "2026-12-22" } }))
  eq(shown("First sync"), true)
  H.write(dir .. "/ext/2024.json", file({ { id = "S", title = "LongLease", start = "2024-01-01", ["end"] = "2026-12-31" } }, 2024))
  eq(shown("LongLease"), true)
  child.stop()
end

T["a corrupt recurring.json is loaded when it is repaired; while still corrupt it is warned about"] = function()
  local store, dir = H.store()
  local path = dir .. "/default/recurring.json"
  H.write(path, "{bad")
  local calls, msgs, orig = {}, {}, vim.notify
  store.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  eq(#select(2, store:recurring_events()), 1)
  local w = watch.start(store)
  vim.notify = function(m)
    msgs[#msgs + 1] = m
  end
  local ok, err = pcall(function()
    H.write(path, "{still bad")
    assert(wait(function() return #msgs > 0 end))
    settle()
    eq({ #msgs, calls }, { 1, {} })
    assert(msgs[1]:find("recurring.json: invalid JSON", 1, true), msgs[1])
    H.write(path, file({ { id = "R", title = "r", start = "2026-11-02", rrule = "FREQ=DAILY" } }))
    assert(wait(function() return #calls > 0 end))
    settle()
    eq({ #msgs, calls }, { 1, { { "default", "recurring" } } })
    eq(store:recurring_events()[1].title, "r")
  end)
  vim.notify = orig
  w:stop()
  assert(ok, err)
end

T["screen: recurring events appear without a key press once a corrupt recurring.json is repaired"] = function()
  local dir = H.tmpdir()
  local path = dir .. "/default/recurring.json"
  H.write(path, "{bad")
  local child = MiniTest.new_child_neovim()
  child.start({ "-u", "tests/minimal_init.lua" }, { nvim_executable = vim.v.progpath })
  child.o.columns, child.o.lines = 120, 40
  child.lua(string.format('vim.notify = function() end; require("calendric").setup({ timezone = "Asia/Seoul", storage = { dir = %q } })', dir))
  child.cmd("Calendric")
  child.cmd("Calendric goto 2026-12-22")
  local function shown()
    return table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("Standup", 1, true) ~= nil
  end
  eq(shown(), false)
  H.write(path, file({ { id = "R", title = "Standup", start = "2026-12-22", rrule = "FREQ=DAILY" } }))
  local ok = wait(shown)
  child.stop()
  eq(ok, true)
end

return T
