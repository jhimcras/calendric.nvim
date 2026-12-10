local eq = MiniTest.expect.equality
local uv = vim.uv or vim.loop
local H = require("helpers")
local lock = require("calendric.storage.lock")

local T = MiniTest.new_set()

local function stamp(t)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", t)
end

local function write_lock(path, over)
  H.write(path .. ".lock", vim.json.encode(vim.tbl_extend("force", {
    pid = uv.os_getpid(), host = uv.os_gethostname(), owner = "calendric.nvim", time = stamp(os.time()),
  }, over or {})))
end

T["exclusive create succeeds: lock contents convention"] = function()
  local path = H.tmpdir() .. "/2026.json"
  local h = assert(lock.acquire(path))
  eq(h.path, path .. ".lock")
  local info = vim.json.decode(H.read(path .. ".lock"))
  eq(info.pid, uv.os_getpid())
  eq(info.host, uv.os_gethostname())
  eq(info.owner, "calendric.nvim")
  assert(info.time:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
  lock.release({ h })
  eq(uv.fs_stat(path .. ".lock"), nil)
end

T["a held lock fails, retry times out"] = function()
  local path = H.tmpdir() .. "/2026.json"
  local h = assert(lock.acquire(path))
  local t0 = uv.hrtime()
  local h2, err = lock.acquire(path, { timeout_ms = 200 })
  local ms = (uv.hrtime() - t0) / 1e6
  eq(h2, nil)
  assert(err:find("timeout", 1, true))
  assert(ms >= 190 and ms < 1000, ms)
  lock.release({ h })
  assert(lock.acquire(path))
end

T["acquired if the lock is released while retrying"] = function()
  local path = H.tmpdir() .. "/2026.json"
  assert(lock.acquire(path))
  local p = vim.system({ "sh", "-c", "sleep 0.2; rm -f '" .. path .. ".lock'" })
  assert(lock.acquire(path, { timeout_ms = 2000 }))
  p:wait()
end

T["on_wait is called once before waiting on a live lock"] = function()
  local path = H.tmpdir() .. "/2026.json"
  local calls = 0
  local h = assert(lock.acquire(path, { on_wait = function() calls = calls + 1 end }))
  eq(calls, 0)
  local p = vim.system({ "sh", "-c", "sleep 0.2; rm -f '" .. path .. ".lock'" })
  assert(lock.acquire(path, { on_wait = function() calls = calls + 1 end }))
  eq(calls, 1)
  p:wait()
  lock.release({ h })
end

T["stale lock: timed out"] = function()
  local path = H.tmpdir() .. "/2026.json"
  write_lock(path, { time = stamp(os.time() - 11), host = "other-host" })
  assert(lock.acquire(path, { timeout_ms = 100 }))
  -- according to the injected clock
  local path2 = H.tmpdir() .. "/2026.json"
  write_lock(path2, { host = "other-host" })
  eq(lock.acquire(path2, { timeout_ms = 100 }), nil)
  assert(lock.acquire(path2, { timeout_ms = 100, now = function() return os.time() + 11 end }))
end

T["stale lock: dead pid on the same host"] = function()
  local dead = vim.system({ "true" })
  dead:wait()
  local path = H.tmpdir() .. "/2026.json"
  write_lock(path, { pid = dead.pid })
  assert(lock.acquire(path, { timeout_ms = 100 }))
  -- A live pid (ourselves) is not stale; a dead pid on another host cannot be judged, so not stale either
  local p2 = H.tmpdir() .. "/2026.json"
  write_lock(p2)
  eq(lock.acquire(p2, { timeout_ms = 100 }), nil)
  local p3 = H.tmpdir() .. "/2026.json"
  write_lock(p3, { pid = dead.pid, host = "other-host" })
  eq(lock.acquire(p3, { timeout_ms = 100 }), nil)
end

T["an unparsable lock file is judged stale by mtime"] = function()
  local path = H.tmpdir() .. "/2026.json"
  H.write(path .. ".lock", "garbage")
  eq(lock.acquire(path, { timeout_ms = 100 }), nil)
  uv.fs_utime(path .. ".lock", os.time() - 60, os.time() - 60)
  assert(lock.acquire(path, { timeout_ms = 100 }))
end

T["multiple files: acquired in ascending (calendar, year, recurring) order"] = function()
  local dir = H.tmpdir()
  local function e(cal, key)
    return { cal = cal, key = key, path = string.format("%s/%s/%s.json", dir, cal, tostring(key)) }
  end
  vim.fn.mkdir(dir .. "/a", "p")
  vim.fn.mkdir(dir .. "/b", "p")
  local handles = assert(lock.acquire_many({ e("b", 2025), e("a", "recurring"), e("a", 2027), e("a", 2026), e("a", 2026) }))
  local got = {}
  for i, h in ipairs(handles) do
    got[i] = h.path:sub(#dir + 2)
  end
  eq(got, { "a/2026.json.lock", "a/2027.json.lock", "a/recurring.json.lock", "b/2025.json.lock" })
  lock.release(handles)
end

T["multiple files: if any fails, all locks already held are released"] = function()
  local dir = H.tmpdir()
  local p1, p2 = dir .. "/2026.json", dir .. "/2027.json"
  assert(lock.acquire(p2))
  local handles, err = lock.acquire_many({ { cal = "a", key = 2026, path = p1 }, { cal = "a", key = 2027, path = p2 } }, { timeout_ms = 100 })
  eq(handles, nil)
  assert(err)
  eq(uv.fs_stat(p1 .. ".lock"), nil)
  assert(uv.fs_stat(p2 .. ".lock"))
end

T["reads wait briefly until the lock is released"] = function()
  local path = H.tmpdir() .. "/2026.json"
  assert(lock.acquire(path))
  local p = vim.system({ "sh", "-c", "sleep 0.2; rm -f '" .. path .. ".lock'" })
  local t0 = uv.hrtime()
  lock.wait_free(path)
  assert((uv.hrtime() - t0) / 1e6 >= 150)
  eq(uv.fs_stat(path .. ".lock"), nil)
  p:wait()
end

T["reads give up waiting on a held lock after 500ms by default"] = function()
  local path = H.tmpdir() .. "/2026.json"
  local h = assert(lock.acquire(path))
  local t0 = uv.hrtime()
  lock.wait_free(path)
  local ms = (uv.hrtime() - t0) / 1e6
  assert(ms >= 450 and ms < 600, ms)
  assert(uv.fs_stat(path .. ".lock"))
  lock.release({ h })
end

return T
