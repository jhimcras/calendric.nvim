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
    inodes = {}, -- calendar name -> inode of the watched directory
    pending = {}, -- "cal\0filename" -> { cal, filename }
    timer = uv.new_timer(),
  }, Watch)
  w:sync()
  return w
end

function Watch:_watch(key, dir)
  local h = uv.new_fs_event()
  local ok = h:start(dir, {}, function(err, filename)
    if err then
      return
    end
    self.pending[key .. "\0" .. (filename or "")] = { key, filename or "" }
    self.timer:stop()
    self.timer:start(self.debounce, 0, vim.schedule_wrap(function()
      self:_process()
    end))
  end)
  if ok == 0 then
    self.handles[key] = h
    return true
  end
  h:close()
end

local function isdir(path)
  local st = uv.fs_stat(path)
  return st and st.type == "directory"
end

--- Sync the watch targets: root + existing calendar directories. Returns: newly added calendars, removed calendars
function Watch:sync()
  local dir = self.store.dir
  if not self.handles[""] and isdir(dir) then
    self:_watch("", dir)
  end
  local added, removed = {}, {}
  if not self.handles[""] then
    return added, removed
  end
  local present = {}
  for _, cal in ipairs(self.store:calendars()) do
    local cdir = vim.fs.joinpath(dir, cal)
    local st = uv.fs_stat(cdir)
    if st and st.type == "directory" then
      -- removed and recreated within the debounce: the old handle watches the deleted directory
      if self.handles[cal] and self.inodes[cal] ~= st.ino then
        self.handles[cal]:close()
        self.handles[cal] = nil
      end
      present[cal] = true
      if not self.handles[cal] and self:_watch(cal, cdir) then
        self.inodes[cal] = st.ino
        added[#added + 1] = cal
      end
    end
  end
  for key, h in pairs(self.handles) do
    if key ~= "" and not present[key] then
      h:close()
      self.handles[key] = nil
      self.inodes[key] = nil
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
          store:refresh_recurring(key)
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
  if not self.timer:is_closing() then
    self.timer:stop()
    self.timer:close()
  end
end

return M
