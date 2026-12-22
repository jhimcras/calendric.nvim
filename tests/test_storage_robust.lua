-- Storage robustness: invalid entries, empty/truncated files, corrupt recurring.json, unresolved colors
local eq = MiniTest.expect.equality
local H = require("helpers")
local uv = vim.uv or vim.loop

local T = MiniTest.new_set()

-- Run fn while capturing vim.notify. Returns: fn's results packed, notifications { {msg, level}, ... }
local function capture(fn)
  local notified = {}
  local orig = vim.notify
  vim.notify = function(msg, level)
    notified[#notified + 1] = { msg, level }
  end
  local res = { pcall(fn) }
  vim.notify = orig
  assert(res[1], res[2])
  return { unpack(res, 2) }, notified
end

local function ids(list)
  local out = {}
  for _, ev in ipairs(list) do
    out[#out + 1] = ev.id
  end
  table.sort(out)
  return out
end

T["invalid entries are skipped with a warning naming the file and entry; valid ones load"] = function()
  local store, dir = H.store()
  H.write(
    dir .. "/personal/2027.json",
    '{"version":1,"events":[{"id":"z1","title":"NoStart"},{"id":"z2","title":"OKevent","start":"2027-01-12"},'
      .. '{"id":"z3","title":"BadDate","start":"2027-13-45"},null,{"id":"z4","title":"BadEnd","start":"2027-01-03","end":5},'
      .. '{"id":"z5","title":"Back","start":"2027-01-20","end":"2027-01-10"}]}'
  )
  local res, notified = capture(function()
    return { store:events_for_year(2027) }
  end)
  local events, errs = unpack(res[1])
  eq(ids(events), { "z2", "z5" })
  eq(errs, {})
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  for _, part in ipairs({ "personal/2027.json", "NoStart", "z1", "z3", "z4", "#4" }) do
    assert(notified[1][1]:find(part, 1, true), notified[1][1])
  end
  -- Loading the following year (which reads 2027 as the previous year) does not error either
  local _, n2 = capture(function()
    return store:events_for_year(2028)
  end)
  eq(#n2, 0)
end

T["invalid entries are kept in the file when the year is saved"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/2027.json", '{"version":1,"events":[{"id":"z1","title":"NoStart"},{"id":"z2","title":"OK","start":"2027-01-12"}]}')
  capture(function()
    store:events_for_year(2027)
  end)
  assert(store:add(H.event({ id = "N", start = "2027-02-01" })))
  local data = vim.json.decode(H.read(dir .. "/default/2027.json"))
  local got = {}
  for _, ev in ipairs(data.events) do
    got[#got + 1] = ev.id
  end
  table.sort(got)
  eq(got, { "N", "z1", "z2" })
  -- Re-read: still warned about, still skipped
  local res, notified = capture(function()
    return H.store({ dir = dir }):load_year("default", 2027)
  end)
  eq(ids(res[1]), { "N", "z2" })
  eq(#notified, 1)
end

T["malformed tags and exdate do not reach the editor or calendar model"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/2027.json", vim.json.encode({ events = {
    H.event({ id = "tags", start = "2027-01-01", tags = "work" }),
    H.event({ id = "exdate", start = "2027-01-01", exdate = "2027-01-02" }),
    H.event({ id = "valid", start = "2027-01-01", tags = { "work" }, exdate = { "2027-01-02" } }),
  } }))
  local res, notified = capture(function()
    return store:load_year("default", 2027)
  end)
  eq(ids(res[1]), { "tags", "valid" })
  eq(store:get("tags").tags, nil)
  eq(store:get("valid").tags, { "work" })
  eq(store:get("valid").exdate, { "2027-01-02" })
  eq(#notified, 2)
  for i, field in ipairs({ "tags", "exdate" }) do
    eq(notified[i][2], vim.log.levels.WARN)
    assert(notified[i][1]:find("invalid " .. field, 1, true), notified[i][1])
  end
end

T["write failures leave the previous file and remove the temporary file"] = MiniTest.new_set({
  parametrize = { { "write" }, { "short write" }, { "close" } },
}, {
  function(failure)
    local store, dir = H.store()
    local path = store:path("default", 2026)
    assert(store:add(H.event()))
    local original = H.read(path)
    local write, close = uv.fs_write, uv.fs_close
    local temp_fd
    uv.fs_write = function(fd, content, offset)
      if offset == 0 then
        temp_fd = fd
        if failure == "write" then
          return nil, "ENOSPC: no space left on device"
        elseif failure == "short write" then
          return write(fd, content:sub(1, 5), offset)
        end
      end
      return write(fd, content, offset)
    end
    uv.fs_close = function(fd)
      local ok, err = close(fd)
      if fd == temp_fd and failure == "close" then
        return nil, "EIO: close failed"
      end
      return ok, err
    end
    local ran, saved, err = pcall(store.add, store, H.event())
    uv.fs_write, uv.fs_close = write, close
    assert(ran, saved)
    eq(saved, nil)
    assert(err:find(({ write = "ENOSPC", ["short write"] = "short write", close = "EIO" })[failure], 1, true), err)
    eq(H.read(path), original)
    eq(vim.fn.glob(dir .. "/default/*.tmp*"), "")
  end,
})

T["saving a symlink keeps it and updates the target with its original permission bits"] = function()
  if vim.fn.has("win32") == 1 then
    MiniTest.skip("Requires POSIX permissions and symlinks")
  end
  local store = H.store()
  local link = store:path("default", 2026)
  local target = H.tmpdir() .. "/external.json"
  H.write(target, '{"version":1,"events":[]}')
  assert(uv.fs_chmod(target, 384))
  vim.fn.mkdir(vim.fs.dirname(link), "p")
  assert(uv.fs_symlink(target, link))
  local ev = assert(store:add(H.event()))
  eq(uv.fs_readlink(link), target)
  eq(bit.band(uv.fs_stat(target).mode, 511), 384)
  eq(ids(vim.json.decode(H.read(target)).events), { ev.id })
end

T["a 0-byte (or blank) year file is an empty year and can be saved to"] = function()
  local store, dir = H.store()
  H.write(dir .. "/work/2027.json", "")
  H.write(dir .. "/work/2026.json", "  \n")
  local res, notified = capture(function()
    return { store:events_for_year(2027) }
  end)
  eq(res[1], { {}, {} })
  eq(#notified, 0)
  assert(store:add(H.event({ calendar = "work", id = "N27", start = "2027-01-05" })))
  eq(ids(H.store({ dir = dir }):load_year("work", 2027)), { "N27" })
end

T["a truncated year file gives a multi-line error with a hint (hit-enter) and saving is refused"] = function()
  local store, dir = H.store()
  local raw = '{"events":[{"id":"T","title":"Trunc28","start":"2028-03-10"},'
  H.write(dir .. "/work/2028.json", raw)
  local _, errs = store:events_for_year(2028)
  eq(#errs, 1)
  assert(errs[1]:find("2028.json", 1, true))
  assert(errs[1]:find("\n", 1, true), errs[1])
  assert(errs[1]:find("not shown", 1, true), errs[1])
  eq((store:add(H.event({ calendar = "work", start = "2028-03-11" }))), nil)
  eq(H.read(dir .. "/work/2028.json"), raw)
end

T["a recurring event is not saved (rrule dropped) while recurring.json is corrupt"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/recurring.json", "{bad")
  local _, errs = store:recurring_events()
  eq(#errs, 1)
  local ok, err = store:add(H.event({ id = "R", start = "2026-12-14", rrule = "FREQ=DAILY" }))
  eq(ok, nil)
  assert(err:find("recurring.json", 1, true))
  eq(vim.fn.filereadable(dir .. "/default/2026.json"), 0)
  eq(H.read(dir .. "/default/recurring.json"), "{bad")
  -- Turning an existing single event into a recurring one is refused as well
  local single = H.event({ id = "S", start = "2026-12-15" })
  assert(store:add(single))
  local ok2 = store:update(vim.tbl_extend("force", single, { rrule = "FREQ=WEEKLY" }))
  eq(ok2, nil)
  eq(ids(H.store({ dir = dir }):load_year("default", 2026)), { "S" })
  eq(H.read(dir .. "/default/recurring.json"), "{bad")
end

T["a recurring event with an unresolvable tz warns naming recurring.json and still loads"] = function()
  local store, dir = H.store()
  H.write(
    dir .. "/default/recurring.json",
    '{"version":1,"events":[{"id":"RM","title":"Phobos","start":"2026-01-05T09:00:00+09:00","tz":"Mars/Phobos","rrule":"FREQ=WEEKLY"},'
      .. '{"id":"RN","title":"Normal","start":"2026-01-06","rrule":"FREQ=DAILY"}]}'
  )
  local res, notified = capture(function()
    return { store:recurring_events() }
  end)
  local events, errs = unpack(res[1])
  eq(ids(events), { "RM", "RN" })
  eq(errs, {})
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  assert(notified[1][1]:find("default/recurring", 1, true), notified[1][1])
end

T["an unresolved event color falls back to the calendar color"] = function()
  local store = H.store({ calendars = { work = { color = "red" } } })
  eq(store:color({ calendar = "work", color = "reed" }), "red")
  eq(store:color({ calendar = "default", color = "reed" }), nil)
  eq(store:color({ calendar = "work", color = "green" }), "green")
  eq(store:color({ calendar = "work", color = "Search" }), "Search")
end

T["events that is an object instead of a list is refused like invalid JSON"] = function()
  local store, dir = H.store()
  local raw = '{"version":1,"events":{"a":{"id":"A","title":"Old","start":"2026-12-22"}}}'
  H.write(dir .. "/default/2026.json", raw)
  local _, errs = store:events_for_year(2026)
  eq(#errs, 1)
  assert(errs[1]:find("2026.json", 1, true) and errs[1]:find("saving to it is refused", 1, true), errs[1])
  eq((store:add(H.event({ start = "2026-12-23" }))), nil)
  eq(H.read(dir .. "/default/2026.json"), raw)
  -- An empty object has nothing to lose, and null entries at any position still make a list
  H.write(dir .. "/default/2027.json", '{"events":{}}')
  eq(store:load_year("default", 2027), {})
  H.write(dir .. "/default/2028.json", '{"events":[null,{"id":"B","title":"b","start":"2028-01-02"},null]}')
  capture(function()
    eq(ids(store:load_year("default", 2028)), { "B" })
  end)
end

-- { "id title", ... } of the live entries in a file, and its tombstone ids
local function entries(path)
  local live, dead = {}, {}
  for _, ev in ipairs(vim.json.decode(H.read(path)).events) do
    if ev.deleted then
      dead[#dead + 1] = ev.id
    else
      live[#live + 1] = ev.id .. " " .. ev.title
    end
  end
  table.sort(live)
  return live, dead
end

local function dup_store(first, second)
  local store, dir = H.store()
  local path = dir .. "/default/2026.json"
  H.write(path, vim.json.encode({ events = {
    { id = "dup", title = "First", start = "2026-12-22", updated = first or "2026-01-01T00:00:00Z" },
    { id = "dup", title = "Second", start = "2026-12-23", updated = second or "2026-01-01T00:00:00Z" },
  } }))
  return store, dir, path
end

T["duplicate id in a file: one is shown, the other is kept on save, with one warning"] = function()
  local store, dir, path = dup_store()
  local _, notified = capture(function()
    eq(store:load_year("default", 2026)[1].title, "First")
    assert(store:add(H.event({ id = "N", title = "New", start = "2026-12-24" })))
    local ev = vim.deepcopy(store:get("dup"))
    ev.title, ev.updated = "Edited", "2026-02-01T00:00:00Z"
    assert(store:update(ev))
  end)
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  for _, part in ipairs({ "default/2026.json", "duplicate id", "First", "Second", "dup" }) do
    assert(notified[1][1]:find(part, 1, true), notified[1][1])
  end
  eq((entries(path)), { "N New", "dup Edited", "dup Second" })
  -- The newer one is shown whatever the order; a later session shows the same one after a save
  capture(function()
    eq(#H.store({ dir = dir }):load_year("default", 2026), 2)
    eq(dup_store(nil, "2026-03-01T00:00:00Z"):load_year("default", 2026)[1].title, "Second")
    local a, adir = dup_store()
    assert(a:add(H.event({ start = "2026-01-01" })))
    local b = H.store({ dir = adir })
    b:load_year("default", 2026)
    eq(b:get("dup").title, "First")
  end)
end

T["duplicate id: deleting or moving the shown event brings the other one back under a new id"] = function()
  for _, op in ipairs({ "remove", "move" }) do
    local store, dir, path = dup_store()
    local calls = {}
    store.on_change = function(cal, year)
      calls[#calls + 1] = { cal, year }
    end
    capture(function()
      store:load_year("default", 2026)
    end)
    local first = vim.deepcopy(store:get("dup"))
    if op == "remove" then
      assert(store:remove("dup"))
    else
      assert(store:update(vim.tbl_extend("force", first, { calendar = "work" })))
    end
    eq(calls, { { "default", 2026 } })
    local list = store:load_year("default", 2026)
    eq(#list, 1)
    eq({ list[1].title, list[1].calendar, list[1].all_day, list[1].id ~= "dup" }, { "Second", "default", true, true })
    eq(store:get(list[1].id), list[1])
    local live, dead = entries(path)
    eq({ live, dead }, { { list[1].id .. " Second" }, { "dup" } })
    local fresh, notified = capture(function()
      return H.store({ dir = dir }):load_year("default", 2026)
    end)
    eq({ #fresh[1], #notified }, { 1, 0 })
    if op == "remove" then -- undo
      assert(store:add(first))
      eq((entries(path)), { list[1].id .. " Second", "dup First" })
    end
  end
end

T["duplicate id: a live entry and a tombstone are not duplicates"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/2026.json", vim.json.encode({ events = {
    { id = "X", title = "x", start = "2026-01-02", updated = "2026-01-01T00:00:00Z" },
    { id = "X", start = "2026-01-02", deleted = true, updated = "2026-02-01T00:00:00Z" },
  } }))
  local res, notified = capture(function()
    return store:load_year("default", 2026)
  end)
  eq({ res[1], notified }, { {}, {} })
end

T["duplicate id: the kept entry survives a merge when only it is left on disk"] = function()
  local store, _, path = dup_store("2026-03-01T00:00:00Z")
  capture(function()
    store:load_year("default", 2026)
    H.write(path, vim.json.encode({ events = {
      { id = "dup", title = "Second", start = "2026-12-23", updated = "2026-01-01T00:00:00Z" },
    } }))
    assert(store:add(H.event({ id = "N", title = "New", start = "2026-12-24" })))
  end)
  eq((entries(path)), { "N New", "dup First", "dup Second" })
end

T["the same id in two calendars is warned about once, naming both"] = function()
  local store, dir = H.store()
  local ev = { id = "same", title = "t", start = "2026-12-22", updated = "2026-01-01T00:00:00Z" }
  for _, cal in ipairs({ "a", "b" }) do
    H.write(dir .. "/" .. cal .. "/2026.json", vim.json.encode({ events = { ev } }))
  end
  local _, notified = capture(function()
    store:events_for_year(2026)
    vim.wait(1500, function() return false end)
    for _, cal in ipairs({ "a", "b" }) do -- reload
      store:forget(cal)
    end
    store:events_for_year(2026)
    vim.wait(1500, function() return false end)
  end)
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  assert(notified[1][1]:find("a and b", 1, true) and notified[1][1]:find("same", 1, true), notified[1][1])
end

T["the same id in two calendars: no warning while an event is being moved"] = function()
  local store, dir = H.store()
  local ev = H.event({ id = "M", calendar = "a", start = "2026-12-22" })
  assert(store:add(ev))
  local other = H.store({ dir = dir })
  other:events_for_year(2026)
  local _, notified = capture(function()
    -- Another instance moves it; this one sees the destination first and the source a little later
    assert(other:update(vim.tbl_extend("force", vim.deepcopy(ev), { calendar = "b" })))
    store:load_year("b", 2026)
    vim.wait(200, function() return false end)
    store:refresh("a", 2026)
    -- and our own move back
    assert(store:update(vim.tbl_extend("force", vim.deepcopy(ev), { calendar = "a", updated = "2099-01-01T00:00:00Z" })))
    vim.wait(1500, function() return false end)
  end)
  eq(notified, {})
end

T["a non-string updated is warned about and does not break saving"] = function()
  local store, dir = H.store()
  local path = dir .. "/default/2026.json"
  H.write(path, vim.json.encode({ events = {
    { id = "z", start = "2026-12-01", deleted = true, updated = 1700000000 },
    { id = "l", title = "Live", start = "2026-12-02", updated = 1700000000 },
    { id = "t", title = "Table", start = "2026-12-03", updated = { 1 } },
  } }))
  local _, notified = capture(function()
    eq(ids(store:load_year("default", 2026)), { "l", "t" })
    assert(store:add(H.event({ id = "N", title = "New", start = "2026-12-22" })))
  end)
  eq(#notified, 3)
  for _, n in ipairs(notified) do
    eq(n[2], vim.log.levels.WARN)
    assert(n[1]:find("invalid updated", 1, true), n[1])
  end
  local live, dead = entries(path)
  eq({ live, dead }, { { "N New", "l Live", "t Table" }, { "z" } }) -- the unreadable tombstone is not purged
  -- Merging with an external rewrite compares them too
  H.write(path, vim.json.encode({ events = {
    { id = "z", start = "2026-12-01", deleted = true, updated = 1700000001 },
    { id = "l", title = "Live2", start = "2026-12-02", updated = 1700000001 },
  } }))
  capture(function()
    assert(store:add(H.event({ id = "O", title = "Other", start = "2026-12-23" })))
  end)
  eq((entries(path)), { "N New", "O Other", "l Live2", "t Table" })
end

T["a tombstone whose start is not a string does not break saving and is kept"] = function()
  local store, dir = H.store()
  local path = dir .. "/default/2026.json"
  local function tomb(id, start)
    return { id = id, deleted = true, start = start, updated = "2099-01-01T00:00:00Z" }
  end
  H.write(path, vim.json.encode({ events = { tomb("z", 20261201), tomb("y", { 1 }), tomb("x", true), tomb("w", "2026-12-01"), tomb("v") } }))
  assert(store:add(H.event({ id = "N", title = "New", start = "2026-12-22" })))
  local function starts()
    local out = {}
    for i, ev in ipairs(vim.json.decode(H.read(path)).events) do
      out[i] = { ev.id, ev.start }
    end
    return out
  end
  eq(starts(), { { "v" }, { "x", true }, { "y", { 1 } }, { "z", 20261201 }, { "w", "2026-12-01" }, { "N", "2026-12-22" } })
  -- Merging with an external rewrite
  H.write(path, vim.json.encode({ events = { tomb("z", 20261202) } }))
  assert(store:add(H.event({ id = "O", title = "Other", start = "2026-12-23" })))
  eq(starts(), { { "v" }, { "x", true }, { "y", { 1 } }, { "z", 20261202 }, { "w", "2026-12-01" }, { "N", "2026-12-22" }, { "O", "2026-12-23" } })
end

T["the same id in two files of a calendar is warned about once, naming both"] = function()
  local store, dir = H.store()
  local function put(name, events)
    H.write(dir .. "/default/" .. name .. ".json", vim.json.encode({ events = events }))
  end
  put("2025", { { id = "q", title = "Old", start = "2025-12-31" }, { id = "r", title = "Year", start = "2025-12-30" } })
  put("2026", { { id = "q", title = "New", start = "2026-12-31" }, { id = "gone", deleted = true, start = "2026-01-01", updated = "2099-01-01T00:00:00Z" } })
  put("recurring", { { id = "r", title = "Rec", start = "2025-12-30", rrule = "FREQ=YEARLY" }, { id = "gone", title = "Moved", start = "2026-01-01", rrule = "FREQ=YEARLY" } })
  local _, notified = capture(function()
    for _ = 1, 2 do
      store:recurring_events()
      store:events_for_year(2026)
      vim.wait(1200, function() return false end)
      store:forget("default")
    end
  end)
  local msgs = vim.tbl_map(function(n) return n[1] end, notified)
  table.sort(msgs)
  eq(msgs, {
    "calendric: files default/2025.json and default/2026.json have events with the same id, only one of each is shown: q",
    "calendric: files default/2025.json and default/recurring.json have events with the same id, only one of each is shown: r",
  })
end

T["the same id in two files of a calendar: no warning while an event is being moved"] = function()
  local store, dir = H.store()
  local ev = H.event({ id = "M", start = "2026-12-22" })
  assert(store:add(ev))
  store:events_for_year(2027)
  local other = H.store({ dir = dir })
  other:events_for_year(2027)
  local function moved(over)
    return vim.tbl_extend("force", vim.deepcopy(ev), over)
  end
  local _, notified = capture(function()
    -- Another instance moves it; this one sees the destination first and the source a little later
    assert(other:update(moved({ start = "2027-01-02" })))
    store:refresh("default", 2027)
    vim.wait(200, function() return false end)
    store:refresh("default", 2026)
    -- our own moves: back, and to recurring.json
    assert(store:update(moved({ updated = "2099-01-01T00:00:00Z" })))
    assert(store:update(moved({ rrule = "FREQ=DAILY", updated = "2099-01-01T00:00:01Z" })))
    for _, key in ipairs({ 2026, 2027, "recurring" }) do
      store:refresh("default", key)
    end
    vim.wait(1200, function() return false end)
  end)
  eq(notified, {})
end

return T
