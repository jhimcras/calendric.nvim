-- External change detection (§6.5): watch the root and each calendar directory with fs_event (directories, not files: handles replace-by-rename).
local uv = vim.uv or vim.loop

local Watch = {}
Watch.__index = Watch

local M = {}

--- opts.debounce_ms (default 100). Returns: watch object (:stop(), :check_all(), :sync())
function M.start(store, opts)
  opts = opts or {}
  local w = setmetatable({
    store = store,
    debounce = opts.debounce_ms or 100,
    handles = {}, -- "" = root, otherwise a calendar name
    inodes = {}, -- same keys -> inode of the watched directory
    up = nil, -- { handle, dir, ino }: nearest existing ancestor, watched while the root is missing
    pending = {}, -- "cal\0filename" -> { cal, filename }
    timer = uv.new_timer(),
  }, Watch)
  w:sync()
  return w
end

-- Watch dir and process events under key. only: optional set of filenames to react to
function Watch:_start(key, dir, only)
  local h = uv.new_fs_event()
  local ok = h:start(dir, {}, function(err, filename)
    if err or (only and filename and not only[filename]) then
      return
    end
    self.pending[key .. "\0" .. (filename or "")] = { key, filename or "" }
    self.timer:stop()
    self.timer:start(self.debounce, 0, vim.schedule_wrap(function()
      self:_process()
    end))
  end)
  if ok == 0 then
    return h
  end
  h:close()
end

function Watch:_watch(key, dir, ino)
  self.handles[key] = self:_start(key, dir)
  self.inodes[key] = self.handles[key] and ino
  return self.handles[key] ~= nil
end

function Watch:_unwatch(key)
  self.handles[key]:close()
  self.handles[key], self.inodes[key] = nil, nil
end

-- Inode of a directory, nil if it is missing or not a directory
local function dir_ino(path)
  local st = uv.fs_stat(path)
  return st and st.type == "directory" and st.ino or nil
end

function Watch:_close_up()
  if self.up then
    self.up.handle:close()
    self.up = nil
  end
end

-- Watch the root. While it is missing, watch its nearest existing ancestor for the next directory on the way to it
function Watch:_sync_root()
  local root = self.store.dir
  if self.handles[""] and self.inodes[""] ~= dir_ino(root) then
    self:_unwatch("") -- removed (and possibly recreated)
  end
  while not self.handles[""] do
    local ino = dir_ino(root)
    if ino then
      self:_watch("", root, ino)
      break
    end
    local name, dir = vim.fs.basename(root), vim.fs.dirname(root)
    ino = dir_ino(dir)
    while not ino and vim.fs.dirname(dir) ~= dir do
      name, dir = vim.fs.basename(dir), vim.fs.dirname(dir)
      ino = dir_ino(dir)
    end
    if self.up and self.up.dir == dir and self.up.ino == ino then
      return -- already watched before this check, so nothing created since is missed
    end
    self:_close_up()
    -- the ancestor's own name is reported when it is removed
    local h = ino and self:_start("", dir, { [name] = true, [vim.fs.basename(dir)] = true })
    if not h then
      return
    end
    self.up = { handle = h, dir = dir, ino = ino }
  end
  self:_close_up()
end

--- Sync the watch targets: root + existing calendar directories. Returns: newly added calendars, removed calendars
function Watch:sync()
  local dir = self.store.dir
  self:_sync_root()
  local added, removed = {}, {}
  local present = {}
  for _, cal in ipairs(self.store:calendars()) do
    local cdir = vim.fs.joinpath(dir, cal)
    local ino = dir_ino(cdir)
    if ino then
      -- removed and recreated within the debounce: the old handle watches the deleted directory
      if self.handles[cal] and self.inodes[cal] ~= ino then
        self:_unwatch(cal)
      end
      present[cal] = true
      if not self.handles[cal] and self:_watch(cal, cdir, ino) then
        added[#added + 1] = cal
      end
    end
  end
  for key in pairs(self.handles) do
    if key ~= "" and not present[key] then
      self:_unwatch(key)
      removed[#removed + 1] = key
    end
  end
  return added, removed
end

function Watch:_notify_calendars(added, removed)
  -- added too: a directory restored after removal must not serve files cached as missing while it was gone
  for _, list in ipairs({ added, removed }) do
    for _, cal in ipairs(list) do
      self.store:forget(cal)
    end
  end
  for _, list in ipairs({ added, removed }) do
    for _, cal in ipairs(list) do
      if self.store.on_change then
        self.store.on_change(cal, nil)
      end
    end
  end
end

local function warn(err)
  if err then
    vim.notify("calendric: " .. err, vim.log.levels.WARN)
  end
end

function Watch:_refresh_all(cal)
  for year in pairs(self.store.files[cal] or {}) do
    warn(select(2, self.store:refresh(cal, year)))
  end
end

-- After debounce: reload only the affected year file (store:refresh ignores our own writes by comparing contents)
function Watch:_process()
  if self.timer:is_closing() then
    return -- stopped after the timer fired: don't start watching again
  end
  local pending = self.pending
  self.pending = {}
  local store = self.store
  for _, p in pairs(pending) do
    local key, name = p[1], p[2]
    if key == "" then
      self:_notify_calendars(self:sync())
    else
      local year = name:match("^(%d%d%d%d)%.json$")
      if year then
        warn(select(2, store:refresh(key, tonumber(year))))
      elseif name == "recurring.json" then
        if store.refresh_recurring then -- defined for recurring events (M5)
          warn(select(2, store:refresh_recurring(key)))
        end
      elseif name == "" then
        self:_refresh_all(key)
      end
    end
  end
end

--- Fallback for environments without fs_event (FocusGained/BufEnter): sync directories + recheck all loaded files
function Watch:check_all()
  self:_notify_calendars(self:sync())
  for cal in pairs(self.store.files) do
    self:_refresh_all(cal)
  end
end

function Watch:stop()
  for key, h in pairs(self.handles) do
    h:close()
    self.handles[key] = nil
  end
  self:_close_up()
  if not self.timer:is_closing() then
    self.timer:stop()
    self.timer:close()
  end
end

return M
