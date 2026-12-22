-- JSON storage: {root}/{calendar}/{year}.json
local uv = vim.uv or vim.loop
local tz = require("calendric.tz")
local date = require("calendric.date")
local lock = require("calendric.storage.lock")

local TOMBSTONE_DAYS = 30
local SHARED_CHECK_MS = 1000 -- how long an id may be in two files (an event being moved) before it is warned about

local Store = {}
Store.__index = Store

local M = {}

local FIELD_ORDER = { "id", "title", "start", "end", "tz", "all_day", "color", "tags", "location", "desc", "source", "rrule", "exdate", "skip_weekend", "done", "recurrence_id", "parent", "updated", "deleted" }

local function encode_event(ev)
  local keys, seen = {}, {}
  for _, k in ipairs(FIELD_ORDER) do
    if ev[k] ~= nil then
      keys[#keys + 1], seen[k] = k, true
    end
  end
  local rest = {}
  for k in pairs(ev) do
    if not seen[k] and k ~= "calendar" and type(k) == "string" and k:sub(1, 1) ~= "_" then
      rest[#rest + 1] = k
    end
  end
  table.sort(rest)
  vim.list_extend(keys, rest)
  local lines = {}
  for i, k in ipairs(keys) do
    lines[i] = string.format("      %s: %s", vim.json.encode(k), vim.json.encode(ev[k]))
  end
  return "    {\n" .. table.concat(lines, ",\n") .. "\n    }"
end

local function sorted(events)
  local list = vim.list_slice(events)
  local function key(ev) -- the start of a tombstone is not validated
    return type(ev.start) == "string" and ev.start or ""
  end
  table.sort(list, function(a, b)
    if key(a) ~= key(b) then
      return key(a) < key(b)
    end
    return a.id < b.id
  end)
  return list
end

-- key: year (number) | "recurring" (no year field). bad: invalid entries kept as read (written after the events)
local function serialize(key, events, bad)
  local parts = {}
  for i, ev in ipairs(sorted(events)) do
    parts[i] = encode_event(ev)
  end
  for _, x in ipairs(bad or {}) do
    parts[#parts + 1] = type(x) == "table" and encode_event(x) or ("    " .. vim.json.encode(x))
  end
  local body = #parts > 0 and ("[\n" .. table.concat(parts, ",\n") .. "\n  ]") or "[]"
  local year = type(key) == "number" and string.format('  "year": %d,\n', key) or ""
  return string.format('{\n  "version": 1,\n%s  "events": %s\n}\n', year, body)
end

-- Read the whole file. If locked=false, wait briefly until the lock is released (§6.4). nil if missing
local function read_file(path, locked)
  if not locked then
    lock.wait_free(path)
  end
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local s = f:read("*a")
  f:close()
  return s
end

local function valid_date(x)
  return type(x) == "string" and date.parse_iso(x) ~= nil
end

local function string_list(value)
  if not vim.islist(value) then
    return false
  end
  for _, item in ipairs(value) do
    if type(item) ~= "string" then
      return false
    end
  end
  return true
end

-- Why entry ev can't be loaded, nil if it is usable
local function invalid_reason(ev)
  if type(ev) ~= "table" then
    return "not an object"
  elseif type(ev.id) ~= "string" then
    return "missing id"
  elseif ev.deleted then
    return nil -- tombstone: only the id matters
  elseif type(ev.title) ~= "string" then
    return "missing title"
  elseif not valid_date(ev.start) then
    return "invalid start " .. vim.json.encode(ev.start)
  elseif ev["end"] ~= nil and not valid_date(ev["end"]) then
    return "invalid end " .. vim.json.encode(ev["end"])
  elseif ev.exdate ~= nil and not string_list(ev.exdate) then
    return "invalid exdate: expected a list of strings"
  end
end

-- updated of an entry for comparing; an invalid one (not a string) counts as the oldest
local function stamp_of(ev)
  return type(ev.updated) == "string" and ev.updated or ""
end

-- File contents -> all usable entries (including tombstones), entries not loaded | nil, err
-- An empty (0-byte or blank) file is an empty year. Invalid entries are skipped with a warning, and so are all but one
-- of the live entries sharing an id (the newest, the first one on a tie: it is also written first on save).
local function decode(raw, path)
  if not raw:find("%S") then
    return {}, {}
  end
  local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
  local why = not ok and ": " .. tostring(data) or ""
  if ok and type(data) == "table" and type(data.events) == "table" and type(next(data.events)) == "string" then
    ok, why = false, ": events is not a list"
  end
  if not ok or type(data) ~= "table" or type(data.events) ~= "table" then
    return nil, path .. ": invalid JSON" .. why
      .. "\n  events in this file are not shown and saving to it is refused until it is fixed (an empty file is read as an empty year)"
  end
  local list, bad, msgs = {}, {}, {}
  local shown, dups, num, deleted = {}, {}, {}, {} -- id -> index in list; duplicates; entry -> number; id -> tombstone's updated
  for i = 1, table.maxn(data.events) do -- null entries leave holes
    local ev = data.events[i]
    local reason = invalid_reason(ev)
    if reason then
      if ev ~= nil then
        bad[#bad + 1] = ev -- kept in the file on save
      end
      local name = type(ev) == "table" and string.format(" %q (%s)", tostring(ev.title), tostring(ev.id)) or ""
      msgs[#msgs + 1] = string.format("  event #%d%s: %s", i, name, ev == nil and "null" or reason)
    else
      if not ev.deleted and ev.tags ~= nil and not string_list(ev.tags) then
        vim.notify(string.format("calendric: %s: event #%d %q (%s): ignored invalid tags (expected a list of strings)", path, i, ev.title, ev.id), vim.log.levels.WARN)
        ev.tags = nil
      end
      if ev.updated ~= nil and type(ev.updated) ~= "string" then
        vim.notify(string.format("calendric: %s: event #%d (%s): ignored invalid updated (expected a string)", path, i, ev.id), vim.log.levels.WARN)
        if not ev.deleted then -- a tombstone keeps it: without a date it would be purged on the next save
          ev.updated = nil
        end
      end
      num[ev] = i
      local at = not ev.deleted and shown[ev.id]
      if at then
        if stamp_of(ev) > stamp_of(list[at]) then
          list[at], ev = ev, list[at]
        end
        dups[#dups + 1] = ev
      else
        list[#list + 1] = ev
        if ev.deleted then
          deleted[ev.id] = stamp_of(ev)
        else
          shown[ev.id] = #list
        end
      end
    end
  end
  for _, ev in ipairs(dups) do
    if (deleted[ev.id] or "") <= stamp_of(ev) then -- otherwise it is just a deleted event
      bad[#bad + 1] = ev
      msgs[#msgs + 1] = string.format("  event #%d %q (%s): duplicate id, only %q is shown", num[ev], ev.title, ev.id, list[shown[ev.id]].title)
    end
  end
  if #msgs > 0 then
    vim.notify(string.format("calendric: %s: skipped %d invalid event(s)\n%s", path, #msgs, table.concat(msgs, "\n")), vim.log.levels.WARN)
  end
  return list, bad
end

local function write_atomic(path, content)
  local stat, err, code = uv.fs_lstat(path)
  if stat and stat.type == "link" then
    local target
    target, err = uv.fs_realpath(path)
    if not target then
      return nil, err
    end
    path = target
    stat, err, code = uv.fs_stat(path)
  end
  if not stat and code ~= "ENOENT" then
    return nil, err
  end

  local tmp = string.format("%s.tmp.%d.%s", path, uv.os_getpid(), tostring(uv.hrtime()))
  local fd, open_err = uv.fs_open(tmp, "wx", stat and 384 or 438)
  if not fd then
    return nil, open_err
  end
  local written, write_err = uv.fs_write(fd, content, 0)
  local ok, close_err = uv.fs_close(fd)
  if written ~= #content or not ok then
    uv.fs_unlink(tmp)
    return nil, write_err or close_err or ("short write: " .. tmp)
  end
  if stat then
    ok, err = uv.fs_chmod(tmp, bit.band(stat.mode, 511))
    if not ok then
      uv.fs_unlink(tmp)
      return nil, err
    end
  end
  ok, err = uv.fs_rename(tmp, path)
  if not ok then
    uv.fs_unlink(tmp)
    return nil, err
  end
  return true
end

local B32 = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
local seeded
--- ULID-format id
function M.new_id()
  if not seeded then
    math.randomseed(uv.hrtime() % 2147483647)
    seeded = true
  end
  local t = math.floor(uv.gettimeofday and (select(1, uv.gettimeofday()) * 1000) or os.time() * 1000)
  local out = {}
  for i = 10, 1, -1 do
    local d = t % 32
    out[i] = B32:sub(d + 1, d + 1)
    t = math.floor(t / 32)
  end
  for i = 11, 26 do
    local d = math.random(0, 31)
    out[i] = B32:sub(d + 1, d + 1)
  end
  return table.concat(out)
end

--- Calendar name usable as a directory name under the root: rejects empty, "/", "\\", "..",
--- a leading "." (hidden directories such as .git), NUL and other control characters
function M.valid_calendar(name)
  return type(name) == "string" and name ~= "" and not name:find("[/\\%c]") and not name:find("..", 1, true) and name:sub(1, 1) ~= "."
end

--- opts: dir (root), calendars (§6.7 settings), default_calendar
function M.new(opts)
  return setmetatable({
    dir = opts.dir,
    cfg = opts.calendars or {},
    default_calendar = opts.default_calendar or "default",
    files = {}, -- files[cal][year] = list of live events
    tombs = {}, -- tombs[cal][year] = tombstone(deleted=true) list
    raw = {}, -- raw[cal][year] = file contents last read or written (nil for a missing file)
    bad = {}, -- bad[cal][year] = invalid and duplicate entries of the file (not loaded, written back as is)
    needed = {}, -- years requested from events_for_year (year -> true)
    needed_recurring = false, -- whether recurring_events was called
    shared_warned = {}, -- ids already reported as being in two files (report only once)
    clock = os.time,
    on_change = nil, -- function(cal, year|nil): called after disk changes are applied to memory
    on_lock_wait = nil, -- function(): called once when a write starts waiting for an external lock to be released
    loc = {}, -- id -> { cal, year }
    hidden = {}, -- runtime visibility toggle (takes precedence over hidden in the settings)
  }, Store)
end

--- key: year (number) | "recurring"
function Store:path(cal, key)
  return vim.fs.joinpath(self.dir, cal, type(key) == "number" and string.format("%04d.json", key) or (key .. ".json"))
end

function Store:_stamp(t)
  return os.date("!%Y-%m-%dT%H:%M:%SZ", t or self.clock())
end

--- Calendar names: subdirectories of the root with a valid name (hidden ones skipped) + names in the settings
function Store:calendars()
  local set = {}
  for name in pairs(self.cfg) do
    set[name] = true
  end
  local h = uv.fs_scandir(self.dir)
  while h do
    local name, typ = uv.fs_scandir_next(h)
    if not name then
      break
    end
    if typ == "directory" and M.valid_calendar(name) then
      set[name] = true
    end
  end
  local list = vim.tbl_keys(set)
  table.sort(list)
  return list
end

function Store:info(cal)
  local c = self.cfg[cal] or {}
  local hidden = self.hidden[cal]
  if hidden == nil then
    hidden = c.hidden or false
  end
  return { name = cal, title = c.name or cal, color = c.color, readonly = c.readonly or false, hidden = hidden }
end

function Store:set_hidden(cal, hidden)
  self.hidden[cal] = hidden
end

function Store:is_visible(cal)
  return not self:info(cal).hidden
end

--- Event color: event color > calendar color > nil (CalendricEvent). An event color that resolves to no
--- highlight group or palette name (e.g. a typo) falls back to the calendar color
function Store:color(ev)
  if ev.color and require("calendric.highlight").event_group(ev.color) ~= "CalendricEvent" then
    return ev.color
  end
  return self:info(ev.calendar or "").color
end

--- Years that exist in the directory
function Store:years(cal)
  local years = {}
  local h = uv.fs_scandir(vim.fs.joinpath(self.dir, cal))
  while h do
    local name = uv.fs_scandir_next(h)
    if not name then
      break
    end
    local y = name:match("^(%d%d%d%d)%.json$")
    if y then
      years[#years + 1] = tonumber(y)
    end
  end
  table.sort(years)
  return years
end

local tz_warned = {} -- "id tz" already reported because an offset notation could not be resolved to a time zone (report only once)

-- Fill in the in-memory fields of a live entry read from a file
local function prepare(ev, cal, year)
  ev.calendar = cal
  local _, terr = tz.normalize_event(ev)
  local key = terr and (tostring(ev.id) .. " " .. tostring(ev.tz))
  if terr and not tz_warned[key] then
    tz_warned[key] = true
    vim.notify(
      string.format("calendric: %s; loading event %q (%s) in %s/%s at its written time without offset conversion", terr, tostring(ev.title), tostring(ev.id), cal, tostring(year)),
      vim.log.levels.WARN
    )
  end
  if ev.all_day == nil then
    ev.all_day = not ev.start:find("T", 1, true)
  end
end

-- Warn about ids that are live in two files. Checked a little later, because an event moved by another program is in
-- both until its old file is written and reloaded too
function Store:_check_shared(id, a, b)
  if self.shared then
    self.shared[id] = { a, b }
    return
  end
  self.shared = { [id] = { a, b } }
  vim.defer_fn(function()
    local shared = self.shared
    self.shared = nil
    local sets = {} -- event list -> set of its ids
    local function live(sid, where)
      local list = self.files[where.cal] and self.files[where.cal][where.year] or {}
      if not sets[list] then
        sets[list] = {}
        for _, ev in ipairs(list) do
          sets[list][ev.id] = true
        end
      end
      return sets[list][sid]
    end
    local pairs_of = {} -- "calendars a and b" | "files a/2025.json and a/2026.json" -> ids
    for sid, w in pairs(shared) do
      if live(sid, w[1]) and live(sid, w[2]) then
        self.shared_warned[sid] = true
        local kind, names = "calendars ", { w[1].cal, w[2].cal }
        if names[1] == names[2] then
          kind = "files "
          for i = 1, 2 do
            names[i] = w[i].cal .. "/" .. vim.fs.basename(self:path(w[i].cal, w[i].year))
          end
        end
        table.sort(names)
        local key = kind .. table.concat(names, " and ")
        pairs_of[key] = pairs_of[key] or {}
        table.insert(pairs_of[key], sid)
      end
    end
    for names, list in pairs(pairs_of) do
      table.sort(list)
      local more = #list > 5 and string.format(" and %d more", #list - 5) or ""
      vim.notify(
        string.format("calendric: %s have events with the same id, only one of each is shown: %s%s", names, table.concat(list, ", ", 1, math.min(#list, 5)), more),
        vim.log.levels.WARN
      )
    end
  end, SHARED_CHECK_MS)
end

--- Apply file contents to memory. merge=true: per id, the one with the newer updated wins (disk on a tie);
--- false: replace with the disk. Tombstones are kept separately from the live list.
function Store:_set_file(cal, year, raw, all, merge, bad)
  for _, t in ipairs({ self.files, self.tombs, self.raw, self.bad }) do
    t[cal] = t[cal] or {}
  end
  local by_id, order = {}, {}
  local function put(ev)
    local old = by_id[ev.id]
    if not old then
      order[#order + 1] = ev.id
    end
    if not old or stamp_of(ev) >= stamp_of(old) then
      by_id[ev.id] = ev
    end
  end
  if merge then
    for _, list in ipairs({ self.files[cal][year], self.tombs[cal][year] }) do
      for _, ev in ipairs(list) do
        put(ev)
      end
    end
  end
  for _, ev in ipairs(all) do
    if not ev.deleted then
      local mem = merge and by_id[ev.id]
      if mem and stamp_of(mem) > stamp_of(ev) and vim.tbl_contains(self.bad[cal][year] or {}, function(x)
        return vim.deep_equal(x, ev)
      end, { predicate = true }) then
        bad[#bad + 1] = vim.deepcopy(ev) -- the kept duplicate of the event in memory, not an older version of it
      end
      prepare(ev, cal, year)
    end
    put(ev)
  end
  if self.files[cal][year] then -- loc only points at loaded files: skip the full scan on a first load (search loads every year)
    for id, loc in pairs(self.loc) do
      if loc.cal == cal and loc.year == year then
        self.loc[id] = nil
      end
    end
  end
  local live, tombs = {}, {}
  local where = { cal = cal, year = year } -- shared by every id of the file (loc entries are never mutated)
  for _, id in ipairs(order) do
    local ev = by_id[id]
    if ev.deleted then
      tombs[#tombs + 1] = ev
    else
      live[#live + 1] = ev
      local other = self.loc[id]
      if other and (other.cal ~= cal or other.year ~= year) and not self.shared_warned[id] then
        self:_check_shared(id, other, where)
      end
      self.loc[id] = where
    end
  end
  self.files[cal][year], self.tombs[cal][year], self.raw[cal][year], self.bad[cal][year] = live, tombs, raw, bad
end

--- Load a year file (cached). Returns: events list | nil, error message
--- keep(raw): optional; when it returns false for a not-yet-loaded file, or the file is missing, return {} without decoding or caching it.
function Store:load_year(cal, year, nowait, keep)
  self.files[cal] = self.files[cal] or {}
  local cached = self.files[cal][year]
  if cached then
    return cached
  end
  local path = self:path(cal, year)
  local raw = read_file(path, nowait)
  if keep and not (raw and keep(raw)) then
    return {}
  end
  local all, bad = {}, nil
  if raw then
    all, bad = decode(raw, path)
    if not all then
      return nil, bad
    end
  end
  self:_set_file(cal, year, raw, all, false, bad)
  return self.files[cal][year]
end

--- Recurring masters of all calendars (recurring.json). Returns: events, errors
function Store:recurring_events()
  local out, errs = {}, {}
  self.needed_recurring = true
  for _, cal in ipairs(self:calendars()) do
    local list, err = self:load_year(cal, "recurring")
    if list then
      vim.list_extend(out, list)
    else
      errs[#errs + 1] = err
    end
  end
  return out, errs
end

--- For search: all year files of all calendars + recurring masters. Returns: events, errors
--- keep(raw): optional; year files not yet loaded whose raw text it rejects are skipped (see load_year)
function Store:all_events(keep)
  local out, errs = self:recurring_events()
  for _, cal in ipairs(self:calendars()) do
    for _, y in ipairs(self:years(cal)) do
      local list, err = self:load_year(cal, y, nil, keep)
      if list then
        vim.list_extend(out, list)
      else
        errs[#errs + 1] = err
      end
    end
  end
  return out, errs
end

--- Whether any not-yet-read file needed to show year `year` holds an external (non-stale) lock.
--- If so, load_year would wait synchronously for the lock, so the caller can skip waiting and retry later.
function Store:is_locked(year)
  for _, cal in ipairs(self:calendars()) do
    for _, y in ipairs({ year, year - 1 }) do
      if not (self.files[cal] and self.files[cal][y]) then
        local lp = self:path(cal, y) .. ".lock"
        if uv.fs_stat(lp) and not lock.is_stale(lp, vim.tbl_extend("keep", { now = self.clock }, lock.defaults)) then
          return true
        end
      end
    end
  end
  return false
end

-- Whether the raw text of a file older than Y-1 can hold an event whose end a time zone shift can carry into Y
-- (plain find: ~3x faster than gmatch)
local function may_reach(raw, year)
  local i = 1
  while true do
    local _, j = raw:find('"end"', i, true)
    if not j then
      return false
    end
    local y = raw:match('^%s*:%s*"(%d%d%d%d)', j + 1)
    if y and tonumber(y) >= year - 1 then
      return true
    end
    i = j + 1
  end
end

-- Whether the raw text of the Y+1 file can hold a timed start on Jan 1 that a time zone shift can carry into Y
local function may_start_early(raw, year)
  return raw:find(string.format('"start"%%s*:%%s*"%04d%%-01%%-01T', year + 1)) ~= nil
end

--- Events of all calendars needed to show year Y: the Y file + events of earlier files whose end reaches into Y
--- + events of the Y+1 file that start in Y. span(ev) -> start JDN, end JDN: optional, the display dates (Model:span);
--- without it the stored dates decide. Files older than Y-1 and the Y+1 file are only decoded when their raw text
--- can hold such an event, and their errors are left to the views of their own years.
--- nowait=true: read without waiting even if a lock is held.
--- Returns: events, errors (list of strings)
function Store:events_for_year(year, nowait, span)
  local out, errs = {}, {}
  local function reaches(ev) -- shown on or after Jan 1 of Y
    local e = ev["end"] or ev.start
    if tonumber(e:sub(1, 4)) >= year then
      return true
    end
    if not span then
      return false
    end
    local _, ej = span(ev)
    return ej ~= nil and date.to_ymd(ej) >= year
  end
  local function long(raw)
    return may_reach(raw, year)
  end
  local function early(raw)
    return may_start_early(raw, year)
  end
  self.needed[year] = true
  for _, cal in ipairs(self:calendars()) do
    local cur, err = self:load_year(cal, year, nowait)
    if cur then
      vim.list_extend(out, cur)
    else
      errs[#errs + 1] = err
    end
    local prev, perr = self:load_year(cal, year - 1, nowait)
    if prev then
      for _, ev in ipairs(prev) do
        if reaches(ev) then
          out[#out + 1] = ev
        end
      end
    else
      errs[#errs + 1] = perr
    end
    for _, y in ipairs(self:years(cal)) do
      if y >= year - 1 then
        break
      end
      for _, ev in ipairs(self:load_year(cal, y, nowait, long) or {}) do
        if reaches(ev) then
          out[#out + 1] = ev
        end
      end
    end
    if span then
      for _, ev in ipairs(self:load_year(cal, year + 1, nowait, early) or {}) do
        local sj = span(ev)
        if sj and date.to_ymd(sj) <= year then
          out[#out + 1] = ev
        end
      end
    end
  end
  return out, errs
end

function Store:_check_writable(cal)
  if self:info(cal).readonly then
    return nil, "calendar is readonly: " .. cal
  end
  return true
end

-- Write a year file after pruning tombstones
function Store:_save(cal, year)
  local b = self._batch
  if b then -- written once when the batch ends; keep the order of the last saves (a move's destination before its source)
    local path = self:path(cal, year)
    for i, d in ipairs(b.dirty) do
      if d.path == path then
        table.remove(b.dirty, i)
        break
      end
    end
    b.dirty[#b.dirty + 1] = { cal = cal, year = year, path = path }
    return true
  end
  vim.fn.mkdir(vim.fs.joinpath(self.dir, cal), "p")
  local cutoff = self:_stamp(self.clock() - TOMBSTONE_DAYS * 86400)
  local tombs = {}
  for _, t in ipairs(self.tombs[cal][year]) do
    if stamp_of(t) >= cutoff or (t.updated ~= nil and type(t.updated) ~= "string") then -- unreadable date: never purged
      tombs[#tombs + 1] = t
    end
  end
  self.tombs[cal][year] = tombs
  local all = vim.list_extend(vim.list_slice(self.files[cal][year]), tombs)
  local content = serialize(year, all, self.bad[cal][year])
  local ok, err = write_atomic(self:path(cal, year), content)
  if not ok then
    return nil, err
  end
  self.raw[cal][year] = content
  return true
end

function Store:_mark(cal, year)
  self.dirty = self.dirty or {}
  self.dirty[#self.dirty + 1] = { cal, year }
end

function Store:_flush()
  local dirty = self.dirty
  self.dirty = nil
  for _, d in ipairs(dirty or {}) do
    if self.on_change then
      self.on_change(d[1], d[2])
    end
  end
end

-- After acquiring the lock, merge if the disk differs from the in-memory baseline (§6.4 step 2)
function Store:_sync(cal, year)
  local path = self:path(cal, year)
  local raw = read_file(path, true)
  if raw == self.raw[cal][year] then
    return true
  end
  local all, bad = {}, nil
  if raw then
    all, bad = decode(raw, path)
    if not all then
      return nil, bad
    end
  end
  self:_set_file(cal, year, raw, all, true, bad)
  self:_mark(cal, year)
  return true
end

-- Lock files={ {cal, year}, ... } (ascending order) + merge them (§6.4 steps 1-2). Returns: handles | nil, err
-- held: optional set of paths already locked (skipped). On failure the handles taken here are released.
function Store:_lock(files, held)
  local entries = {}
  for _, f in ipairs(files) do
    local path = self:path(f[1], f[2])
    if not (held and held[path]) then
      vim.fn.mkdir(vim.fs.joinpath(self.dir, f[1]), "p")
      entries[#entries + 1] = { cal = f[1], key = f[2], path = path }
    end
  end
  local handles, err = lock.acquire_many(entries, { now = self.clock, on_wait = self.on_lock_wait })
  if not handles then
    return nil, err
  end
  local ok, res, serr = pcall(function()
    for _, e in ipairs(entries) do
      local sok, e2 = self:_sync(e.cal, e.key)
      if not sok then
        return nil, e2
      end
    end
    return true
  end)
  if not (ok and res) then
    lock.release(handles)
    if not ok then
      error(res, 0)
    end
    return nil, serr
  end
  for _, e in ipairs(held and entries or {}) do
    held[e.path] = true
  end
  return handles
end

--- Lock files={ {cal, year}, ... } (ascending order) + merge, then run fn(). fn returns true | nil, err
function Store:_write(files, fn)
  local b = self._batch
  if b then -- files of the batch stay locked until it ends; lock (and merge) only the ones not held yet
    local handles, err = self:_lock(files, b.held)
    if not handles then
      return nil, err
    end
    vim.list_extend(b.handles, handles)
    return fn()
  end
  local handles, err = self:_lock(files)
  if not handles then
    self:_flush()
    return nil, err
  end
  local ok, res, rerr = pcall(fn)
  lock.release(handles)
  self:_flush()
  if not ok then
    error(res, 0)
  end
  return res, rerr
end

--- Run fn() as one write batch (§6.4 for bulk operations): files={ {cal, key}, ... } are loaded, locked (ascending
--- order) and merged first, add/update/remove inside fn change memory only, and each changed file is written once
--- (atomically) before the locks are released. Files outside `files` are locked when first written.
--- fn returns true | nil, err; the changed files are written either way (fn is expected to have rolled back its
--- changes on failure). Returns: fn's result | nil, err (load, lock or write failure)
function Store:batch(files, fn)
  assert(not self._batch, "nested store batch")
  for _, f in ipairs(files) do
    local _, err = self:load_year(f[1], f[2])
    if err then
      return nil, err
    end
  end
  local held = {}
  local handles, err = self:_lock(files, held)
  if not handles then
    self:_flush()
    return nil, err
  end
  local b = { held = held, handles = handles, dirty = {} }
  self._batch = b
  local ok, res, rerr = pcall(fn)
  self._batch = nil
  local wok, werr = true, nil
  if ok then
    for _, d in ipairs(b.dirty) do
      wok, werr = self:_save(d.cal, d.year)
      if not wok then
        break
      end
    end
  end
  lock.release(b.handles)
  self:_flush()
  if not ok then
    error(res, 0)
  elseif not wok then
    return nil, werr
  end
  return res, rerr
end

-- A file changed that is not loaded (new, or skipped before): load it if a year requested so far needs it
-- (recurring.json: if recurring events were requested).
-- Returns: loaded(bool) | nil, err
function Store:_load_needed(cal, year)
  local rec = year == "recurring"
  if rec and not self.needed_recurring or not uv.fs_stat(self:path(cal, year)) then
    return false
  end
  local own = rec or self.needed[year] or self.needed[year + 1]
  local list, err = self:load_year(cal, year, nil, function(raw)
    if own then
      return true
    end
    for y in pairs(self.needed) do
      if year < y and may_reach(raw, y) or year == y + 1 and may_start_early(raw, y) then
        return true
      end
    end
    return false
  end)
  if not list then
    if own then
      return nil, err
    end
    return false -- errors of other files are left to the views of their own years
  end
  if not self.files[cal][year] then
    return false
  end
  self:_mark(cal, year)
  self:_flush()
  return true
end

--- Apply external changes (for watch/FocusGained). Returns: changed(bool) | nil, err
function Store:refresh(cal, year)
  if not (self.files[cal] and self.files[cal][year]) then
    return self:_load_needed(cal, year)
  end
  local path = self:path(cal, year)
  local raw = read_file(path)
  if raw == self.raw[cal][year] then
    return false -- our own write, or no change
  end
  local all, bad = {}, nil
  if raw then
    all, bad = decode(raw, path)
    if not all then
      return nil, bad
    end
  end
  self:_set_file(cal, year, raw, all, false, bad)
  self:_mark(cal, year)
  self:_flush()
  return true
end

--- Apply external changes to recurring.json (for watch)
function Store:refresh_recurring(cal)
  return self:refresh(cal, "recurring")
end

--- Drop the cache when a calendar directory disappears
function Store:forget(cal)
  self.files[cal], self.tombs[cal], self.raw[cal], self.bad[cal] = nil, nil, nil, nil
  for id, loc in pairs(self.loc) do
    if loc.cal == cal then
      self.loc[id] = nil
    end
  end
end

-- Storage file key: "recurring" for recurring events, otherwise the start year
local function start_year(ev)
  local y = ev.start and ev.start:match("^(%d%d%d%d)%-%d%d%-%d%d")
  if y and ev.rrule then
    return "recurring"
  end
  return y and tonumber(y)
end

--- Files ({cal, key} list) that add/update (x = event) or remove (x = id) would write, for Store:batch
function Store:files_of(kind, x)
  local loc = self.loc[kind == "remove" and x or x.id]
  local files = {}
  if loc then
    files[1] = { loc.cal, loc.year }
  end
  local year = kind ~= "remove" and start_year(x)
  if year then
    files[#files + 1] = { x.calendar or (loc and loc.cal) or self.default_calendar, year }
  end
  return files
end

local function remove_by_id(list, id)
  for i, x in ipairs(list) do
    if x.id == id then
      table.remove(list, i)
      return x
    end
  end
end

-- Replace the entry with the same id in list (append if missing)
local function put(list, ev)
  remove_by_id(list, ev.id)
  list[#list + 1] = ev
end

-- Record that ev left the file. Entries kept aside because of the same id would count as deleted too: load them under a new id
function Store:_tombstone(cal, year, ev)
  put(self.tombs[cal][year], { id = ev.id, start = ev.start, deleted = true, updated = self:_stamp() })
  local kept = {}
  for _, x in ipairs(self.bad[cal][year] or {}) do
    if type(x) == "table" and x.id == ev.id and not invalid_reason(x) then
      x.id, x.updated = M.new_id(), self:_stamp()
      prepare(x, cal, year)
      table.insert(self.files[cal][year], x)
      self.loc[x.id] = { cal = cal, year = year }
      self:_mark(cal, year)
    else
      kept[#kept + 1] = x
    end
  end
  self.bad[cal][year] = kept
end

--- Add an event (default calendar if ev.calendar is omitted). keep_updated=true keeps ev.updated even when removing a tombstone
--- (for rolling back a failed multi-event operation). Returns: ev | nil, err
function Store:add(ev, keep_updated)
  ev.calendar = ev.calendar or self.default_calendar
  ev.id = ev.id or M.new_id()
  ev.updated = ev.updated or self:_stamp()
  local year = start_year(ev)
  if not year then
    return nil, "invalid start date: " .. tostring(ev.start)
  end
  local ok, err = self:_check_writable(ev.calendar)
  if not ok then
    return nil, err
  end
  local list
  list, err = self:load_year(ev.calendar, year)
  if not list then
    return nil, err
  end
  ok, err = self:_write({ { ev.calendar, year } }, function()
    if remove_by_id(self.tombs[ev.calendar][year], ev.id) and not keep_updated then
      ev.updated = self:_stamp() -- the write that undoes a delete must be newer than the tombstone
    end
    put(self.files[ev.calendar][year], ev)
    self.loc[ev.id] = { cal = ev.calendar, year = year }
    return self:_save(ev.calendar, year)
  end)
  if not ok then
    return nil, err
  end
  return ev
end

--- Update an existing event. If the start year or ev.calendar changes, move it between files (tombstone in the original file). Returns: true | nil, err
function Store:update(ev)
  local loc = self.loc[ev.id]
  if not loc then
    return nil, "unknown event id: " .. tostring(ev.id)
  end
  ev.calendar = ev.calendar or loc.cal
  local year = start_year(ev)
  if not year then
    return nil, "invalid start date: " .. tostring(ev.start)
  end
  for _, cal in ipairs({ loc.cal, ev.calendar }) do
    local ok, err = self:_check_writable(cal)
    if not ok then
      return nil, err
    end
  end
  local dst, err = self:load_year(ev.calendar, year)
  if not dst then
    return nil, err
  end
  local moved = loc.cal ~= ev.calendar or loc.year ~= year
  return self:_write({ { loc.cal, loc.year }, { ev.calendar, year } }, function()
    remove_by_id(self.files[loc.cal][loc.year], ev.id)
    if moved then
      self:_tombstone(loc.cal, loc.year, ev)
    end
    remove_by_id(self.tombs[ev.calendar][year], ev.id)
    put(self.files[ev.calendar][year], ev)
    self.loc[ev.id] = { cal = ev.calendar, year = year }
    local ok, serr = self:_save(ev.calendar, year) -- write the destination first to avoid data loss
    if ok and moved then
      ok, serr = self:_save(loc.cal, loc.year)
    end
    return ok, serr
  end)
end

--- Replace the years of a calendar given in by_year[year] = { ev, ... } (for external imports; works on readonly calendars too).
--- Removes all existing events of those years ({} = clear the year) without leaving tombstones. Returns: true | nil, err
function Store:replace_calendar(cal, by_year)
  local files = {}
  for y, events in pairs(by_year) do
    local _, err = self:load_year(cal, y)
    if err then
      return nil, err
    end
    if #events > 0 or self.raw[cal][y] then -- don't create an empty file
      files[#files + 1] = { cal, y }
    end
  end
  table.sort(files, function(a, b)
    return a[2] < b[2]
  end)
  return self:_write(files, function()
    for id, loc in pairs(self.loc) do
      if loc.cal == cal and by_year[loc.year] then
        self.loc[id] = nil
      end
    end
    for _, f in ipairs(files) do
      local y, list = f[2], {}
      for i, ev in ipairs(by_year[y]) do
        ev.calendar, ev.updated = cal, self:_stamp()
        list[i] = ev
        self.loc[ev.id] = { cal = cal, year = y }
      end
      self.files[cal][y], self.tombs[cal][y], self.bad[cal][y] = list, {}, nil
      local ok, err = self:_save(cal, y)
      if not ok then
        return nil, err
      end
    end
    return true
  end)
end

--- Delete by id (records a tombstone). Returns: true | nil, err
--- Look up an event by id in the files loaded in memory (including events of other years not in the model). nil if missing
function Store:get(id)
  local loc = self.loc[id]
  for _, ev in ipairs(loc and self.files[loc.cal][loc.year] or {}) do
    if ev.id == id then
      return ev
    end
  end
end

function Store:remove(id)
  local loc = self.loc[id]
  if not loc then
    return nil, "unknown event id: " .. tostring(id)
  end
  local ok, err = self:_check_writable(loc.cal)
  if not ok then
    return nil, err
  end
  return self:_write({ { loc.cal, loc.year } }, function()
    local ev = remove_by_id(self.files[loc.cal][loc.year], id)
    if not ev then
      return nil, "unknown event id: " .. tostring(id) -- already deleted externally
    end
    self.loc[id] = nil
    self:_tombstone(loc.cal, loc.year, ev)
    return self:_save(loc.cal, loc.year)
  end)
end

return M
