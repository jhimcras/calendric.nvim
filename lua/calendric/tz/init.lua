-- Time zone conversion and local time zone detection. Epoch seconds are integers (UTC epoch or "wall-clock epoch").
local date = require("calendric.date")
local tzif = require("calendric.tz.tzif")

local M = {}

M.source = "bundled" -- "bundled" | "system" (set in setup)

local cache = {}

local windows -- vim.fn.has is slow (it would run on every get), so check only once
local function is_windows()
  if windows == nil then
    windows = vim.fn.has("win32") == 1
  end
  return windows
end

local function load_bundled(name)
  local ok, data = pcall(require, "calendric.tz.data")
  local code = ok and data[name]
  if not code then
    return nil
  end
  local t = load(code)()
  local types = {}
  for i, y in ipairs(t.y) do
    types[i] = y
  end
  return { trans = t.t, idx = t.i, types = types, footer = t.f }
end

local function load_system(name)
  local dir = vim.env.TZDIR or "/usr/share/zoneinfo"
  local f = io.open(dir .. "/" .. name, "rb")
  if not f then
    return nil
  end
  local data = f:read("*a") -- nil when name is a directory (e.g. "Asia")
  f:close()
  return data and tzif.parse(data)
end

--- Load a zone. source defaults to M.source. system is replaced by bundled on Windows, and falls back to bundled when the file is missing.
function M.get(name, source)
  source = source or M.source
  if is_windows() then
    source = "bundled"
  end
  local key = source .. ":" .. name
  if cache[key] == nil then
    local z
    if name:match("^[%w_+%-/]+$") and not name:find("..", 1, true) then
      z = source == "system" and load_system(name) or load_bundled(name)
      z = z or (source == "system" and load_bundled(name)) or nil
    end
    cache[key] = z or false
  end
  return cache[key] or nil, "unknown time zone: " .. name
end

function M.exists(name)
  return M.get(name) ~= nil
end

--- UTC epoch -> offset, isdst, abbr
function M.offset_at(name, utc, source)
  local z, err = M.get(name, source)
  if not z then
    error(err)
  end
  return tzif.lookup(z, utc)
end

--- UTC epoch -> wall-clock epoch, offset, abbr, isdst
function M.to_local(name, utc, source)
  local off, dst, abbr = M.offset_at(name, utc, source)
  return utc + off, off, abbr, dst
end

--- Wall-clock epoch -> UTC epoch, offset.
--- A nonexistent time (spring forward) maps to the post-transition time; an ambiguous time (fall back) uses the earlier (DST) offset.
function M.to_utc(name, wall, source)
  local a = M.offset_at(name, wall - 86400, source)
  local b = M.offset_at(name, wall + 86400, source)
  local best
  for _, off in ipairs(a == b and { a } or { a, b }) do
    local u = wall - off
    if (M.offset_at(name, u, source)) == off and (not best or u < best) then
      best = u
    end
  end
  if best then
    return best, wall - best
  end
  return wall - a, a -- gap: apply the pre-transition offset = pushed forward to the post-transition wall clock
end

--- Parse a wall-clock string: "YYYY-MM-DD[THH:MM[:SS]][Z|±HH[:MM]]" -> wall-clock epoch, offset (seconds)|nil, has_time
function M.parse_stamp(s)
  local y, mo, d, rest = tostring(s):match("^(%d%d%d%d)-(%d%d)-(%d%d)(.*)$")
  local jdn = y and date.parse_iso(s)
  if not jdn then
    return nil, "invalid timestamp: " .. tostring(s)
  end
  local secs, off, has_time = 0, nil, false
  if rest ~= "" then
    local h, mi, sec, tail = rest:match("^[T ](%d%d):(%d%d):?(%d*)(.*)$")
    if not h or tonumber(h) > 23 or tonumber(mi) > 59 then
      return nil, "invalid timestamp: " .. tostring(s)
    end
    secs = tonumber(h) * 3600 + tonumber(mi) * 60 + (tonumber(sec) or 0)
    has_time = true
    if tail == "Z" then
      off = 0
    elseif tail ~= "" then
      local sign, oh, om = tail:match("^([+-])(%d%d):?(%d%d)$")
      if not sign then
        sign, oh = tail:match("^([+-])(%d%d)$")
        om = "00"
      end
      if not sign then
        return nil, "invalid timestamp: " .. tostring(s)
      end
      off = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "-" and -1 or 1)
    end
  end
  return (jdn - date.EPOCH_JDN) * 86400 + secs, off, has_time
end

--- Wall-clock epoch -> "YYYY-MM-DDTHH:MM" ("YYYY-MM-DD" if date_only)
function M.format_stamp(wall, date_only)
  local days = math.floor(wall / 86400)
  local day = date.format(days + date.EPOCH_JDN)
  if date_only then
    return day
  end
  local s = wall - days * 86400
  return string.format("%sT%02d:%02d", day, math.floor(s / 3600), math.floor(s % 3600 / 60))
end

--- Convert a wall-clock string in the from zone to a wall-clock string in the to zone. Returns nil, err if it cannot be resolved
function M.convert(stamp, from, to)
  local wall, err = M.parse_stamp(stamp)
  if not wall then
    return nil, err
  end
  for _, name in ipairs({ from, to }) do
    local z, zerr = M.get(name)
    if not z then
      return nil, zerr
    end
  end
  local utc = M.to_utc(from, wall)
  return M.format_stamp((M.to_local(to, utc)))
end

local STAMP_KEYS = { "start", "end" }

--- Normalize start/end written with an offset (`Z`, `+09:00`) to the wall clock of (ev.tz or UTC).
--- If ev.tz cannot be resolved, keep the written wall clock with the offset stripped and return ev, err
function M.normalize_event(ev)
  local zone = ev.tz or "UTC"
  local err
  for _, k in ipairs(STAMP_KEYS) do
    if type(ev[k]) == "string" and #ev[k] > 10 then -- a date-only "YYYY-MM-DD" has no offset (skip parsing for fast bulk loads)
      local wall, off = M.parse_stamp(ev[k])
      if wall and off then
        local z, zerr = M.get(zone)
        local local_wall = z and M.to_local(zone, wall - off) or wall
        if not z then
          err = zerr
        end
        ev[k] = M.format_stamp(local_wall)
        if local_wall % 60 ~= 0 then
          ev[k] = ev[k] .. string.format(":%02d", local_wall % 60)
        end
        ev.tz = zone
      end
    end
  end
  return ev, err
end

local default_deps = {
  getenv = os.getenv,
  is_windows = is_windows,
  readlink = function(p)
    return vim.uv.fs_readlink(p)
  end,
  readfile = function(p)
    local f = io.open(p, "r")
    if not f then
      return nil
    end
    local s = f:read("*a")
    f:close()
    return s
  end,
  run = function(cmd)
    local ok, res = pcall(function()
      return vim.system(cmd, { text = true }):wait(2000)
    end)
    return ok and res.code == 0 and res.stdout or nil
  end,
  warn = function(msg)
    vim.notify("calendric: " .. msg, vim.log.levels.WARN)
  end,
}

--- Detect the OS local time zone -> IANA name, detection path. Dependencies can be injected via deps (for tests).
function M.detect(deps)
  deps = vim.tbl_extend("keep", deps or {}, default_deps)
  local env = deps.getenv("TZ")
  if env then
    env = env:gsub("^:", "")
    if env ~= "" and M.exists(env) then
      return env, "env"
    end
  end
  if deps.is_windows() then
    local out = deps.run({
      "reg", "query", [[HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation]], "/v", "TimeZoneKeyName",
    })
    local key = out and out:match("TimeZoneKeyName%s+REG_SZ%s+([^\r\n]-)%s*[\r\n]")
    key = key or (out and out:match("TimeZoneKeyName%s+REG_SZ%s+(.-)%s*$"))
    local name = key and require("calendric.tz.windows")[key]
    if name and M.exists(name) then
      return name, "registry"
    end
  else
    local link = deps.readlink("/etc/localtime")
    local name = link and link:match("zoneinfo/(.+)$")
    if name and M.exists(name) then
      return name, "localtime"
    end
    local txt = deps.readfile("/etc/timezone")
    name = txt and vim.trim(txt:match("^[^\n]*"))
    if name and M.exists(name) then
      return name, "timezone"
    end
    local out = deps.run({ "timedatectl", "show", "-p", "Timezone", "--value" })
    name = out and vim.trim(out)
    if name and M.exists(name) then
      return name, "timedatectl"
    end
  end
  local now = os.time()
  local lt, ut = os.date("*t", now), os.date("!*t", now)
  ut.isdst = lt.isdst
  local hours = math.floor((os.time(lt) - os.time(ut)) / 3600 + 0.5)
  deps.warn("could not detect time zone; using a fixed UTC offset")
  if hours == 0 then
    return "UTC", "fallback"
  end
  return "Etc/GMT" .. (hours > 0 and "-" or "+") .. math.abs(hours), "fallback"
end

local local_zone, display_zone
local detected_by -- detection path of local_zone (nil if configured)
--- Cached local time zone (config.timezone if set), or the zone set by set_display_zone. refresh=true forces re-detection.
--- This is the display time zone.
function M.local_zone(refresh)
  if refresh or not local_zone then
    local_zone, detected_by = require("calendric.config").options.timezone, nil
    if not local_zone then
      local_zone, detected_by = M.detect()
    end
  end
  return display_zone or local_zone
end

--- The configured/detected zone, ignoring the display override: the default tz of new events
function M.home_zone()
  if not local_zone then
    M.local_zone()
  end
  return local_zone
end

--- Detect the OS time zone again (unless configured or not detected yet) and call on_change() if it changed.
--- Never blocks (external commands run asynchronously) or warns; a failed detection does not replace a detected zone
function M.redetect(on_change)
  if require("calendric.config").options.timezone or not local_zone then
    return
  end
  local resume
  resume = coroutine.wrap(function()
    local name, how = M.detect({
      run = function(cmd)
        local ok = pcall(vim.system, cmd, { text = true, timeout = 2000 }, vim.schedule_wrap(function(res)
          resume(res.code == 0 and res.stdout or nil)
        end))
        return ok and coroutine.yield() or nil
      end,
      warn = function() end,
    })
    if name == local_zone or how == "fallback" and detected_by ~= "fallback" or require("calendric.config").options.timezone then
      return
    end
    local_zone, detected_by = name, how
    on_change()
  end)
  resume()
end

--- Temporarily override the display time zone (:Calendric timezone). nil restores the configured/detected zone
function M.set_display_zone(name)
  display_zone = name
end

--- Forget the cached local zone and the display override (called by setup: timezone/tzdata may have changed)
function M.reset()
  local_zone, display_zone = nil, nil
end

--- Bundled zone names (sorted, for completion)
function M.names()
  local names = vim.tbl_keys(require("calendric.tz.data"))
  table.sort(names)
  return names
end

return M
