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

return T
