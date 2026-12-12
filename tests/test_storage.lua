local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop
local H = require("helpers")

local T = MiniTest.new_set()

local function ids(list)
  local out = {}
  for _, ev in ipairs(list) do
    out[#out + 1] = ev.id
  end
  table.sort(out)
  return out
end

T["year file save/load round trip"] = function()
  local store, dir = H.store()
  local ev = H.event({ title = "한글 \"따옴표\" 제목", start = "2026-11-06T13:00", tz = "Asia/Seoul", all_day = false, tags = { "work", "jira" }, desc = "줄1\n줄2" })
  assert(store:add(ev))
  eq(vim.fn.filereadable(dir .. "/default/2026.json"), 1)
  local store2 = H.store({ dir = dir })
  local events = store2:events_for_year(2026)
  eq(#events, 1)
  local got = events[1]
  eq(got.title, ev.title)
  eq(got.tags, ev.tags)
  eq(got.desc, ev.desc)
  eq(got.start, "2026-11-06T13:00")
  eq(got.calendar, "default")
  -- calendar is not stored in the file (determined by location)
  local data = vim.json.decode(H.read(dir .. "/default/2026.json"))
  eq(data.version, 1)
  eq(data.year, 2026)
  eq(data.events[1].calendar, nil)
end

T["location field save/load round trip, stored after tags"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ start = "2026-11-06", tags = { "work" }, location = "3층 \"회의실\", 301호", desc = "d" })))
  eq(H.store({ dir = dir }):events_for_year(2026)[1].location, "3층 \"회의실\", 301호")
  local raw = H.read(dir .. "/default/2026.json")
  assert(raw:find('"tags"', 1, true) < raw:find('"location"', 1, true) and raw:find('"location"', 1, true) < raw:find('"desc"', 1, true))
end

T["skip_weekend field save/load round trip"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ start = "2026-11-06", skip_weekend = true })))
  eq(H.store({ dir = dir }):events_for_year(2026)[1].skip_weekend, true)
end

T["empty directory / nonexistent root"] = function()
  local store = H.store()
  eq(store:calendars(), {})
  eq(store:events_for_year(2026), {})
  local missing = H.store({ dir = H.tmpdir() .. "/nope" })
  eq(missing:calendars(), {})
  eq({ missing:events_for_year(2026) }, { {}, {} })
end

T["corrupt JSON is reported as an error and other files still load"] = function()
  local store, dir = H.store()
  H.write(dir .. "/default/2026.json", "{ not json")
  H.write(dir .. "/work/2026.json", '{"version":1,"year":2026,"events":[{"id":"W1","title":"ok","start":"2026-01-02"}]}')
  local events, errs = store:events_for_year(2026)
  eq(ids(events), { "W1" })
  eq(#errs, 1)
  assert(errs[1]:find("2026.json", 1, true))
  local list, err = store:load_year("default", 2026)
  eq(list, nil)
  assert(err:find("invalid JSON", 1, true))
  -- A missing events field is also treated as corrupt
  H.write(dir .. "/default/2024.json", '{"version":1}')
  eq((store:load_year("default", 2024)), nil)
  -- Writing over a corrupt file is refused (prevents data loss)
  local ok = store:add(H.event({ start = "2026-05-01" }))
  eq(ok, nil)
  eq(H.read(dir .. "/default/2026.json"), "{ not json")
end

T["sorted saving keeps diffs stable"] = function()
  local store, dir = H.store()
  local b = H.event({ id = "B", title = "b", start = "2026-03-01" })
  local a2 = H.event({ id = "A2", title = "a2", start = "2026-01-05" })
  local a1 = H.event({ id = "A1", title = "a1", start = "2026-01-05" })
  assert(store:add(b))
  assert(store:add(a2))
  assert(store:add(a1))
  local text = H.read(dir .. "/default/2026.json")
  local pos = function(id)
    return text:find('"id": "' .. id .. '"', 1, true)
  end
  assert(pos("A1") < pos("A2") and pos("A2") < pos("B"))
  assert(text:find("\r", 1, true) == nil)
  eq(text:sub(-2), "}\n")
  -- Re-reading and saving without changes is byte-for-byte identical
  local store2 = H.store({ dir = dir })
  store2:events_for_year(2026)
  assert(store2:update(store2.files.default[2026][1]))
  eq(H.read(dir .. "/default/2026.json"), text)
end

T["only changed year files are written"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ start = "2025-06-01" })))
  local ev = H.event({ start = "2026-06-01" })
  assert(store:add(ev))
  local old = 1000000
  uv.fs_utime(dir .. "/default/2025.json", old, old)
  uv.fs_utime(dir .. "/default/2026.json", old, old)
  ev.title = "changed"
  assert(store:update(ev))
  eq(uv.fs_stat(dir .. "/default/2025.json").mtime.sec, old)
  assert(uv.fs_stat(dir .. "/default/2026.json").mtime.sec > old)
  eq(vim.fn.glob(dir .. "/default/*.tmp"), "")
end

T["calendar directories are detected automatically"] = function()
  local store, dir = H.store({ calendars = { configured = { name = "설정만" } } })
  vim.fn.mkdir(dir .. "/work", "p")
  vim.fn.mkdir(dir .. "/google-family", "p")
  H.write(dir .. "/stray.txt", "x")
  eq(store:calendars(), { "configured", "google-family", "work" })
  eq(store:info("work"), { name = "work", title = "work", color = nil, readonly = false, hidden = false })
  eq(store:info("configured").title, "설정만")
end

T["hidden directories are not detected as calendars; configured names are kept"] = function()
  local store, dir = H.store({ calendars = { configured = { name = "설정만" } } })
  vim.fn.mkdir(dir .. "/.git", "p")
  vim.fn.mkdir(dir .. "/.stfolder", "p")
  vim.fn.mkdir(dir .. "/개인", "p")
  vim.fn.mkdir(dir .. "/work.old", "p")
  eq(store:calendars(), { "configured", "work.old", "개인" })
end

T["moving between calendars"] = function()
  local store, dir = H.store()
  local ev = H.event({ start = "2026-11-02" })
  assert(store:add(ev))
  ev.calendar = "work"
  assert(store:update(ev))
  local store2 = H.store({ dir = dir })
  eq(#store2:load_year("default", 2026), 0)
  eq(ids(store2:load_year("work", 2026)), { ev.id })
end

T["writes to a readonly calendar are refused"] = function()
  local store, dir = H.store({ calendars = { ["google-family"] = { readonly = true } } })
  H.write(dir .. "/google-family/2026.json", '{"version":1,"year":2026,"events":[{"id":"G1","title":"g","start":"2026-02-02"}]}')
  local before = H.read(dir .. "/google-family/2026.json")
  eq((store:add(H.event({ calendar = "google-family" }))), nil)
  local events = store:events_for_year(2026)
  local g = events[1]
  g.title = "changed"
  local ok, err = store:update(g)
  eq(ok, nil)
  assert(err:find("readonly", 1, true))
  eq((store:remove("G1")), nil)
  -- Moving from a writable calendar to a readonly one is refused too
  local mine = H.event({ start = "2026-03-03" })
  assert(store:add(mine))
  mine.calendar = "google-family"
  eq((store:update(mine)), nil)
  eq(H.read(dir .. "/google-family/2026.json"), before)
end

T["hidden calendars are excluded from rendering/search (visible)"] = function()
  local store, dir = H.store({ calendars = { work = { hidden = true } } })
  local a = H.event({ start = "2026-11-02", calendar = "work" })
  local b = H.event({ start = "2026-11-02", calendar = "default" })
  assert(store:add(a))
  assert(store:add(b))
  eq(store:is_visible("work"), false)
  eq(store:is_visible("default"), true)
  -- The files are still loaded
  eq(#store:events_for_year(2026), 2)
  local model = require("calendric.model").new({
    visible = function(ev)
      return store:is_visible(ev.calendar)
    end,
  })
  for _, ev in ipairs(store:events_for_year(2026)) do
    model:add(ev)
  end
  local j = require("calendric.date").ymd(2026, 11, 2)
  eq(ids(model:events_on(j)), { b.id })
  store:set_hidden("work", false)
  eq(ids(model:events_on(j)), ids({ a, b }))
end

T["color precedence: event > calendar > default"] = function()
  local store = H.store({ calendars = { work = { color = "red" } } })
  eq(store:color({ calendar = "work", color = "blue" }), "blue")
  eq(store:color({ calendar = "work" }), "red")
  eq(store:color({ calendar = "default" }), nil)
end

T["saved to the start year file; a span exists only in its start year"] = function()
  local store, dir = H.store()
  assert(store:add(H.event({ start = "2026-12-30", ["end"] = "2027-01-02" })))
  eq(vim.fn.filereadable(dir .. "/default/2026.json"), 1)
  eq(vim.fn.filereadable(dir .. "/default/2027.json"), 0)
end

T["a span crossing the year is included when showing the next year"] = function()
  local store, dir = H.store()
  local span = H.event({ start = "2026-12-30", ["end"] = "2027-01-02" })
  local inside = H.event({ start = "2026-12-01", ["end"] = "2026-12-03" })
  assert(store:add(span))
  assert(store:add(inside))
  local store2 = H.store({ dir = dir })
  eq(ids(store2:events_for_year(2027)), { span.id })
  eq(ids(store2:events_for_year(2026)), ids({ span, inside }))
end

T["changing the start year moves it between files"] = function()
  local store, dir = H.store()
  local ev = H.event({ start = "2026-12-30", ["end"] = "2026-12-31" })
  assert(store:add(ev))
  ev.start, ev["end"] = "2027-01-05", "2027-01-06"
  assert(store:update(ev))
  local store2 = H.store({ dir = dir })
  eq(#store2:load_year("default", 2026), 0)
  eq(ids(store2:load_year("default", 2027)), { ev.id })
end

T["delete"] = function()
  local store, dir = H.store()
  local ev = H.event({ start = "2026-11-02" })
  assert(store:add(ev))
  assert(store:remove(ev.id))
  eq(#H.store({ dir = dir }):load_year("default", 2026), 0)
  eq((store:remove(ev.id)), nil)
end

T["batch: merges external changes first, holds the locks, and writes each changed file once at the end"] = function()
  local store, dir = H.store()
  local a, b, c = H.event({ start = "2026-11-02" }), H.event({ start = "2026-11-03" }), H.event({ start = "2027-01-05" })
  for _, ev in ipairs({ a, b, c }) do
    assert(store:add(ev))
  end
  -- An external tool adds an event to 2026 after we loaded it
  local p26, p27 = dir .. "/default/2026.json", dir .. "/default/2027.json"
  local data = vim.json.decode(H.read(p26))
  table.insert(data.events, { id = "ext", title = "external", start = "2026-12-01", updated = "2026-12-01T00:00:00Z" })
  H.write(p26, vim.json.encode(data))
  local before26 = H.read(p26)
  local renames, orig = 0, uv.fs_rename
  uv.fs_rename = function(...)
    renames = renames + 1
    return orig(...)
  end
  local ok, err = store:batch({ { "default", 2026 }, { "default", 2027 } }, function()
    assert(uv.fs_stat(p26 .. ".lock") and uv.fs_stat(p27 .. ".lock"))
    assert(store:get("ext")) -- merged before fn runs
    assert(store:remove(a.id))
    assert(store:remove(b.id))
    local moved = vim.deepcopy(c)
    moved.start = "2026-12-24"
    assert(store:update(moved))
    eq(H.read(p26), before26) -- nothing written yet
    return true
  end)
  uv.fs_rename = orig
  eq({ ok, err }, { true, nil })
  eq(renames, 2)
  eq(uv.fs_stat(p26 .. ".lock"), nil)
  eq(uv.fs_stat(p27 .. ".lock"), nil)
  local fresh = H.store({ dir = dir })
  eq(ids(fresh:load_year("default", 2026)), ids({ c, { id = "ext" } }))
  eq(#fresh:load_year("default", 2027), 0)
  eq(#fresh.tombs.default[2026], 2)
end

T["batch: failures release the locks (fn error, write failure, lock timeout)"] = function()
  local store, dir = H.store()
  local a = H.event({ start = "2026-11-02" })
  assert(store:add(a))
  local p = dir .. "/default/2026.json"
  local files = { { "default", 2026 } }
  local ok, msg = pcall(store.batch, store, files, function()
    assert(store:remove(a.id))
    error("boom")
  end)
  eq(ok, false)
  assert(tostring(msg):find("boom", 1, true))
  eq(uv.fs_stat(p .. ".lock"), nil)
  eq(store._batch, nil)
  assert(store:add(a)) -- the store is usable again (not stuck in the batch)

  local orig = uv.fs_rename
  uv.fs_rename = function()
    return nil, "EIO: io error"
  end
  local res, err = store:batch(files, function()
    return store:remove(a.id)
  end)
  uv.fs_rename = orig
  eq(res, nil)
  assert(err:find("io error", 1, true), err)
  eq(uv.fs_stat(p .. ".lock"), nil)

  local lock = require("calendric.storage.lock")
  local timeout = lock.defaults.timeout_ms
  lock.defaults.timeout_ms = 100
  H.write(p .. ".lock", vim.json.encode({ pid = 1, host = "other", time = os.date("!%Y-%m-%dT%H:%M:%SZ") }))
  local called = false
  res, err = store:batch(files, function()
    called = true
    return true
  end)
  lock.defaults.timeout_ms = timeout
  os.remove(p .. ".lock")
  eq({ res, called }, { nil, false })
  assert(err:find("lock timeout", 1, true), err)
end

T["id locations: a cold load of every year file, then an external rewrite drops only that file's ids"] = function()
  local dir = H.tmpdir()
  local function file(year, events)
    H.write(dir .. "/default/" .. year .. ".json", vim.json.encode({ version = 1, year = year, events = events }))
  end
  file(2025, { { id = "A", title = "a", start = "2025-03-01" } })
  file(2026, { { id = "B", title = "b", start = "2026-03-01" }, { id = "C", title = "c", start = "2026-03-02" } })
  local store = H.store({ dir = dir })
  eq(ids((store:all_events())), { "A", "B", "C" })
  eq({ store:get("A").title, store:get("B").title, store:get("C").title }, { "a", "b", "c" })
  file(2026, { { id = "B", title = "b2", start = "2026-03-01" } })
  eq(store:refresh("default", 2026), true)
  eq(store:get("C"), nil)
  eq(store.loc.C, nil)
  eq({ store:get("A").title, store:get("B").title }, { "a", "b2" })
  -- Moving B to another year changes only B's location
  local b = store:get("B")
  b.start = "2025-05-01"
  assert(store:update(b))
  eq({ store.loc.A.year, store.loc.B.year }, { 2025, 2025 })
  eq(ids(store:load_year("default", 2025)), { "A", "B" })
  eq(#store:load_year("default", 2026), 0)
end

T["reading offset notation: interpreted as UTC without tz"] = function()
  local store, dir = H.store()
  H.write(
    dir .. "/default/2026.json",
    vim.json.encode({
      version = 1,
      year = 2026,
      events = {
        { id = "Z", title = "z", start = "2026-11-02T04:00Z" },
        { id = "O", title = "o", start = "2026-11-02T13:00+09:00", ["end"] = "2026-11-02T14:00+09:00" },
        { id = "K", title = "k", start = "2026-11-02T04:00Z", tz = "Asia/Seoul" },
      },
    })
  )
  local by_id = {}
  for _, ev in ipairs(store:events_for_year(2026)) do
    by_id[ev.id] = ev
  end
  eq({ by_id.Z.start, by_id.Z.tz, by_id.Z.all_day }, { "2026-11-02T04:00", "UTC", false })
  eq({ by_id.O.start, by_id.O["end"], by_id.O.tz }, { "2026-11-02T04:00", "2026-11-02T05:00", "UTC" })
  eq({ by_id.K.start, by_id.K.tz }, { "2026-11-02T13:00", "Asia/Seoul" })
end

T["offset notation + tz not in the bundle: loads without error and notifies once"] = function()
  local store, dir = H.store()
  H.write(
    dir .. "/default/2027.json",
    vim.json.encode({
      version = 1,
      year = 2027,
      events = {
        { id = "kiri", title = "OffsetZoneProbe", start = "2027-01-01T00:00+14:00", ["end"] = "2027-01-01T00:30+14:00", tz = "Pacific/Kiritimati" },
        { id = "ok", title = "ok", start = "2027-01-01T04:00Z", tz = "Asia/Seoul" },
      },
    })
  )
  local notified = {}
  local orig = vim.notify
  vim.notify = function(msg, level)
    notified[#notified + 1] = { msg, level }
  end
  local ok, res = pcall(function()
    local list = store:load_year("default", 2027)
    store:forget("default")
    store:load_year("default", 2027)
    return list
  end)
  vim.notify = orig
  eq(ok, true)
  local by_id = {}
  for _, ev in ipairs(res) do
    by_id[ev.id] = ev
  end
  eq({ by_id.kiri.start, by_id.kiri["end"], by_id.kiri.tz, by_id.kiri.all_day }, { "2027-01-01T00:00", "2027-01-01T00:30", "Pacific/Kiritimati", false })
  eq(by_id.ok.start, "2027-01-01T13:00")
  eq(#notified, 1)
  eq(notified[1][2], vim.log.levels.WARN)
  for _, part in ipairs({ "Pacific/Kiritimati", "OffsetZoneProbe", "kiri" }) do
    assert(notified[1][1]:find(part, 1, true), notified[1][1])
  end
end

T["id generation"] = function()
  local a, b = require("calendric.storage.json").new_id(), require("calendric.storage.json").new_id()
  eq(#a, 26)
  assert(a ~= b)
end

return T
