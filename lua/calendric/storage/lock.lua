-- Lock file convention (§6.4): create {file}.lock with O_EXCL ("wx"). Shared with external tools.
local uv = vim.uv or vim.loop
local date = require("calendric.date")

local M = {}

M.defaults = { retry_ms = 50, timeout_ms = 2000, stale_s = 10 }

local function stamp(t)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", t)
end

-- "YYYY-MM-DDTHH:MM:SSZ" -> epoch seconds | nil
local function epoch(s)
  local h, m, sec = tostring(s):match("T(%d%d):(%d%d):(%d%d)")
  local j = type(s) == "string" and date.parse_iso(s:sub(1, 10))
  if not (j and h) then
    return nil
  end
  return (j - date.EPOCH_JDN) * 86400 + h * 3600 + m * 60 + sec
end

local function pid_alive(pid)
  local ok, _, name = uv.kill(pid, 0)
  return ok == 0 or name == "EPERM"
end

local function read(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

--- Whether a lock file is stale (timed out, or a dead pid on the same host). opts.now: function returning epoch seconds
function M.is_stale(lockpath, opts)
  local now = (opts.now or os.time)()
  local ok, info = pcall(vim.json.decode, read(lockpath) or "")
  local t = ok and type(info) == "table" and epoch(info.time)
  if not t then
    local st = uv.fs_stat(lockpath) -- if the contents cannot be parsed, decide by mtime
    return st ~= nil and now - st.mtime.sec >= opts.stale_s
  end
  if now - t >= opts.stale_s then
    return true
  end
  return info.host == uv.os_gethostname() and type(info.pid) == "number" and not pid_alive(info.pid)
end

--- Acquire the lock for path (a data file). opts.on_wait: called once right before first waiting on a live lock.
--- Returns: handle | nil, err
function M.acquire(path, opts)
  opts = vim.tbl_extend("keep", opts or {}, M.defaults)
  local lockpath = path .. ".lock"
  local deadline = uv.hrtime() + opts.timeout_ms * 1e6
  while true do
    local fd, err, name = uv.fs_open(lockpath, "wx", 438)
    if fd then
      local body = vim.json.encode({ pid = uv.os_getpid(), host = uv.os_gethostname(), owner = "calendric.nvim", time = stamp((opts.now or os.time)()) })
      uv.fs_write(fd, body)
      uv.fs_close(fd)
      return { path = lockpath }
    end
    if name ~= "EEXIST" then
      return nil, tostring(err)
    end
    if M.is_stale(lockpath, opts) then
      uv.fs_unlink(lockpath)
    elseif uv.hrtime() >= deadline then
      return nil, "lock timeout: " .. lockpath
    else
      if opts.on_wait then
        opts.on_wait(lockpath)
        opts.on_wait = nil
      end
      uv.sleep(opts.retry_ms)
    end
  end
end

function M.release(handles)
  for _, h in ipairs(handles) do
    uv.fs_unlink(h.path)
  end
end

--- Wait briefly until the lock is released (for reads, up to timeout_ms). Proceed anyway if it is not released in time
function M.wait_free(path, opts)
  opts = vim.tbl_extend("keep", opts or {}, { timeout_ms = 500 }, M.defaults)
  local lockpath = path .. ".lock"
  local deadline = uv.hrtime() + opts.timeout_ms * 1e6
  while uv.fs_stat(lockpath) and uv.hrtime() < deadline do
    if M.is_stale(lockpath, opts) then
      return
    end
    uv.sleep(opts.retry_ms)
  end
end

-- Acquisition order: ascending by (calendar name, year, recurring). key is a year (number) | "recurring"
local function rank(key)
  return type(key) == "number" and key or math.huge
end

--- Acquire entries: { {cal=, key=, path=}, ... } in order. If any fails, release them all.
--- Returns: handles | nil, err
function M.acquire_many(entries, opts)
  local list, seen = {}, {}
  for _, e in ipairs(entries) do
    if not seen[e.path] then
      seen[e.path] = true
      list[#list + 1] = e
    end
  end
  table.sort(list, function(a, b)
    if a.cal ~= b.cal then
      return a.cal < b.cal
    end
    return rank(a.key) < rank(b.key)
  end)
  local handles = {}
  for _, e in ipairs(list) do
    local h, err = M.acquire(e.path, opts)
    if not h then
      M.release(handles)
      return nil, err
    end
    handles[#handles + 1] = h
  end
  return handles
end

return M
