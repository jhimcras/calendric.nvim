local eq = MiniTest.expect.equality
local H = require("helpers")
local editor = require("calendric.editor")

local T = MiniTest.new_set()

local function disk(dir)
  return vim.json.decode(H.read(dir .. "/default/2026.json")).events
end

local function titles(list)
  local out = {}
  for _, ev in ipairs(list) do
    out[ev.id] = ev.title
  end
  return out
end

T["merge: the newer updated wins, external additions are kept"] = function()
  local a, dir = H.store()
  assert(a:add(H.event({ id = "X", title = "x", start = "2026-03-01", updated = "2026-01-01T00:00:00Z" })))
  assert(a:add(H.event({ id = "Y", title = "y-mem", start = "2026-03-02", updated = "2026-06-01T00:00:00Z" })))
  local calls = {}
  a.on_change = function(cal, year)
    calls[#calls + 1] = { cal, year }
  end
  -- External tool: X is newer, Y is older content, Z is added
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "X", title = "x-ext", start = "2026-03-01", updated = "2026-02-01T00:00:00Z" },
    { id = "Y", title = "y-ext", start = "2026-03-02", updated = "2026-02-01T00:00:00Z" },
    { id = "Z", title = "z-ext", start = "2026-03-03", updated = "2026-02-01T00:00:00Z" },
  } }))
  assert(a:add(H.event({ id = "W", title = "w", start = "2026-03-04" })))
  eq(titles(a:load_year("default", 2026)), { X = "x-ext", Y = "y-mem", Z = "z-ext", W = "w" })
  eq(titles(disk(dir)), { X = "x-ext", Y = "y-mem", Z = "z-ext", W = "w" })
  eq(calls, { { "default", 2026 } })
end

T["merge: no on_change if nothing changed"] = function()
  local a = H.store()
  local calls = 0
  assert(a:add(H.event({ start = "2026-03-01" })))
  a.on_change = function()
    calls = calls + 1
  end
  assert(a:add(H.event({ start = "2026-03-02" })))
  eq(calls, 0)
end

T["deletes are recorded as tombstones and propagate to other instances"] = function()
  local a, dir = H.store()
  assert(a:add(H.event({ id = "X", title = "x", start = "2026-03-01" })))
  assert(a:add(H.event({ id = "Y", title = "y", start = "2026-03-02" })))
  local b = H.store({ dir = dir })
  eq(#b:load_year("default", 2026), 2)
  assert(a:remove("X"))
  local raw = disk(dir)
  eq(#raw, 2)
  eq(raw[1].id, "X")
  eq(raw[1].deleted, true)
  assert(raw[1].updated)
  -- Tombstones do not show up as events on load
  eq(#H.store({ dir = dir }):load_year("default", 2026), 1)
  -- b has the old X in memory, but on write the tombstone wins and stays in the file
  assert(b:update(H.event({ id = "Y", title = "y2", start = "2026-03-02" })))
  eq(titles(b:load_year("default", 2026)), { Y = "y2" })
  eq(#disk(dir), 2)
  eq(titles(H.store({ dir = dir }):load_year("default", 2026)), { Y = "y2" })
end

T["tombstones written directly by an external tool are excluded too"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "D", title = "d", start = "2026-03-01", deleted = true, updated = "2026-02-01T00:00:00Z" },
    { id = "K", title = "k", start = "2026-03-02" },
  } }))
  eq(titles(store:load_year("default", 2026)), { K = "k" })
  eq(store.loc.D, nil)
end

T["re-adding the same id after a delete (undo) beats the tombstone"] = function()
  local a, dir = H.store()
  local ev = H.event({ id = "X", start = "2026-03-01", updated = "2026-01-01T00:00:00Z" })
  assert(a:add(ev))
  assert(a:remove("X"))
  assert(a:add(vim.deepcopy(ev)))
  eq(titles(H.store({ dir = dir }):load_year("default", 2026)), { X = ev.title })
  eq(#disk(dir), 1)
end

T["moving between calendars/years leaves a tombstone in the original file"] = function()
  local a, dir = H.store()
  local ev = H.event({ id = "M", start = "2026-12-30" })
  assert(a:add(ev))
  ev.start = "2027-01-05"
  assert(a:update(ev))
  eq(disk(dir)[1].deleted, true)
  local b = H.store({ dir = dir })
  eq(#b:load_year("default", 2026), 0)
  eq(titles(b:load_year("default", 2027)), { M = ev.title })
  eq(b.loc.M.year, 2027)
end

T["tombstones older than 30 days are pruned on save"] = function()
  local t0 = os.time({ year = 2026, month = 3, day = 1, hour = 12 })
  local a, dir = H.store()
  a.clock = function() return t0 end
  assert(a:add(H.event({ id = "X", start = "2026-03-01" })))
  assert(a:remove("X"))
  eq(#disk(dir), 1)
  a.clock = function() return t0 + 29 * 86400 end
  assert(a:add(H.event({ id = "Y", start = "2026-03-02" })))
  eq(#disk(dir), 2) -- 29 days: kept
  a.clock = function() return t0 + 31 * 86400 end
  assert(a:add(H.event({ id = "Z", start = "2026-03-03" })))
  eq(titles(disk(dir)).X, nil) -- 31 days: pruned
  eq(#disk(dir), 2)
end

T["writing fails and leaves the file untouched if the lock is held"] = function()
  local a, dir = H.store()
  assert(a:add(H.event({ id = "X", start = "2026-03-01" })))
  local before = H.read(dir .. "/default/2026.json")
  assert(require("calendric.storage.lock").acquire(dir .. "/default/2026.json"))
  local orig = require("calendric.storage.lock").defaults.timeout_ms
  require("calendric.storage.lock").defaults.timeout_ms = 100
  local ok, err = a:add(H.event({ id = "Y", start = "2026-03-02" }))
  require("calendric.storage.lock").defaults.timeout_ms = orig
  eq(ok, nil)
  assert(err:find("lock", 1, true))
  eq(H.read(dir .. "/default/2026.json"), before)
end

T["detects external changes while editing: editor.conflict"] = function()
  local base = H.event({ id = "E", updated = "2026-01-01T00:00:00Z" })
  local s = { model = { events = { E = vim.deepcopy(base) } } }
  eq(editor.conflict(s, base), nil)
  s.model.events.E.updated = "2026-02-01T00:00:00Z"
  eq(editor.conflict(s, base), "changed")
  s.model.events.E = nil
  eq(editor.conflict(s, base), "deleted")
end

-- Warning flow when saving the edit buffer (real session)
local child = MiniTest.new_child_neovim()

T["saving the edit buffer: on external change, warn and then overwrite/cancel"] = function()
  local dir = H.tmpdir()
  local function write(title, updated)
    H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
      { id = "E1", title = title, start = "2026-11-24", updated = updated },
    } }))
  end
  write("orig", "2026-01-01T00:00:00Z")
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function() end
    local s = require("calendric").session
    _G.eb = require("calendric.editor").open(s, s.model.events.E1)
    vim.ui.select = function(_, o, cb) _G.prompt = o.prompt; cb(_G.choice) end
  ]], dir))
  write("external", "2026-02-01T00:00:00Z")
  child.lua([[ require("calendric").session.watch:check_all(); vim.wait(100, function() return false end) ]])
  child.lua([[ vim.api.nvim_buf_set_lines(_G.eb, 0, 1, false, { "title: mine" }) ]])
  -- Cancel: file unchanged
  child.lua([[ _G.choice = "Cancel"; vim.api.nvim_buf_call(_G.eb, function() vim.cmd("write") end) ]])
  eq(child.lua_get("_G.prompt"), "Event was changed externally.")
  eq(vim.json.decode(H.read(dir .. "/default/2026.json")).events[1].title, "external")
  -- Overwrite
  child.lua([[ _G.choice = "Overwrite"; vim.api.nvim_buf_call(_G.eb, function() vim.cmd("write") end) ]])
  eq(vim.json.decode(H.read(dir .. "/default/2026.json")).events[1].title, "mine")
  child.stop()
end

T["saving the edit buffer: Overwrite after an external delete saves regular events and occurrences of deleted recurring events"] = function()
  for _, scope in ipairs({ "none", "this", "following" }) do
    local dir = H.tmpdir()
    H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
      { id = "E1", title = "orig", start = "2026-12-09", updated = "2026-01-01T00:00:00Z" },
    } }))
    H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = {
      { id = "R", title = "Planning", start = "2026-12-02", rrule = "FREQ=WEEKLY;COUNT=3", updated = "2026-01-01T00:00:00Z" },
    } }))
    child.restart({ "-u", "tests/minimal_init.lua" })
    child.lua(string.format([[
      local date = require("calendric.date")
      date.today = function() return date.ymd(2026, 12, 9) end
      require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
      vim.cmd("only")
      vim.cmd("Calendric")
      vim.notify = function() end
      local s, scope = require("calendric").session, %q
      local editor = require("calendric.editor")
      if scope == "none" then
        _G.eb = editor.open(s, s.model.events.E1)
      else -- same as actions.edit() after picking the scope
        local occ = s.model.events["R@2026-12-09"]
        local base = vim.deepcopy(occ)
        base._occ, base._orig = nil, nil
        base.rrule = scope == "following" and require("calendric.recur").remaining(s.model.masters.R, date.parse_iso("2026-12-09")) or nil
        _G.eb = editor.open(s, base, { scope = scope, occ = occ })
      end
      vim.ui.select = function(_, o, cb) _G.prompt = o.prompt; cb("Overwrite") end
    ]], dir, scope))
    child.lua([[ vim.api.nvim_buf_set_lines(_G.eb, 0, 1, false, { "title: mine" }) ]])
    -- External tool deletes the event / recurring master (tombstone with a newer updated)
    if scope == "none" then
      H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
        { id = "E1", title = "orig", start = "2026-12-09", deleted = true, updated = "2026-02-01T00:00:00Z" },
      } }))
    else
      H.write(dir .. "/default/recurring.json", vim.json.encode({ version = 1, events = {
        { id = "R", title = "Planning", start = "2026-12-02", rrule = "FREQ=WEEKLY;COUNT=3", deleted = true, updated = "2026-02-01T00:00:00Z" },
      } }))
    end
    child.lua([[ require("calendric").session.watch:check_all(); vim.wait(100, function() return false end) ]])
    child.lua([[ vim.api.nvim_buf_call(_G.eb, function() vim.cmd("write") end) ]])
    eq(child.lua_get("_G.prompt"), "Event was deleted externally.")
    eq(child.lua_get("not vim.api.nvim_buf_is_valid(_G.eb) or not vim.bo[_G.eb].modified"), true) -- saved
    local on = child.lua_get([[vim.tbl_map(function(e) return e.title end,
      require("calendric").session.model:events_on(require("calendric.date").parse_iso("2026-12-09")))]])
    assert(vim.tbl_contains(on, "mine"), scope .. ": " .. vim.inspect(on))
    child.stop()
  end
end

T["undo / redo: an event changed externally since is not overwritten without asking"] = function()
  local dir = H.tmpdir()
  local function disk1()
    return vim.json.decode(H.read(dir .. "/default/2026.json")).events[1]
  end
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "T1", title = "Original Task", start = "2026-11-24", all_day = true, done = false, updated = "2026-01-01T00:00:00Z" },
  } }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 11, 24) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    vim.notify = function() end
    _G.prompts = 0
    vim.ui.select = function(_, o, cb) _G.prompt = o.prompt; _G.prompts = _G.prompts + 1; cb(_G.choice) end
  ]], dir))
  -- Without an external change, T then u restores only the check, without asking
  child.type_keys("T")
  eq(disk1().done, true)
  child.type_keys("u")
  eq({ disk1().done, disk1().title, child.lua_get("_G.prompts") }, { false, "Original Task", 0 })
  child.type_keys("<C-r>")
  eq(disk1().done, true)
  -- An external tool renames it (newer updated)
  local ext = disk1()
  ext.title, ext.updated = "Synced Task", "2099-01-01T00:00:00Z"
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = { ext } }))
  child.lua([[ require("calendric").session.watch:check_all(); vim.wait(100, function() return false end) ]])
  -- Cancel: the external title stays, and the step stays undoable
  child.lua([[ _G.choice = "Cancel" ]])
  child.type_keys("u")
  eq(child.lua_get("_G.prompt"), "Event was changed externally.")
  eq({ disk1().done, disk1().title }, { true, "Synced Task" })
  eq(child.lua_get("#require('calendric').session.undo"), 1)
  -- Overwrite: undo as before
  child.lua([[ _G.choice = "Overwrite" ]])
  child.type_keys("u")
  eq({ disk1().done, disk1().title }, { false, "Original Task" })
  eq(child.lua_get("_G.prompts"), 2)
  -- External delete before redo is detected too
  H.write(dir .. "/default/2026.json", vim.json.encode({ version = 1, year = 2026, events = {
    { id = "T1", start = "2026-11-24", deleted = true, updated = "2099-02-01T00:00:00Z" },
  } }))
  child.lua([[ require("calendric").session.watch:check_all(); vim.wait(100, function() return false end) ]])
  child.lua([[ _G.choice = "Cancel" ]])
  child.type_keys("<C-r>")
  eq(child.lua_get("_G.prompts"), 3)
  eq(disk1().deleted, true)
  child.stop()
end

return T
