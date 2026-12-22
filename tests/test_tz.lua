local eq = MiniTest.expect.equality
local tz = require("calendric.tz")
local tzif = require("calendric.tz.tzif")

local T = MiniTest.new_set()

local function utc(s)
  return (tz.parse_stamp(s))
end

local function off(zone, s)
  return (tz.offset_at(zone, utc(s)))
end

T["UTC <-> wall-clock conversion"] = function()
  eq(tz.format_stamp((tz.to_local("Asia/Seoul", utc("2026-11-02T04:00")))), "2026-11-02T13:00")
  eq(tz.convert("2026-11-02T13:00", "Asia/Seoul", "UTC"), "2026-11-02T04:00")
  eq(tz.convert("2026-11-02T13:00", "Asia/Seoul", "Asia/Seoul"), "2026-11-02T13:00")
  local w, o, abbr = tz.to_local("Asia/Seoul", utc("2026-11-02T04:00"))
  eq({ w - utc("2026-11-02T04:00"), o, abbr }, { 32400, 32400, "KST" })
  local u = tz.to_utc("Asia/Seoul", utc("2026-11-02T13:00"))
  eq(u, utc("2026-11-02T04:00"))
  eq(tz.convert("2026-11-02T13:00", "UTC", "UTC"), "2026-11-02T13:00")
  eq(tz.convert("2026-11-02T13:00", "Etc/GMT-9", "UTC"), "2026-11-02T04:00")
end

T["conversion across the date boundary"] = function()
  eq(tz.convert("2026-11-02T23:30", "America/Los_Angeles", "Asia/Seoul"), "2026-11-03T16:30")
  eq(tz.convert("2026-11-02T00:30", "Asia/Seoul", "America/Los_Angeles"), "2026-11-01T07:30")
  eq(tz.convert("2026-12-31T23:00", "UTC", "Asia/Seoul"), "2027-01-01T08:00")
  eq(tz.convert("2026-01-01T00:00", "Asia/Seoul", "UTC"), "2025-12-31T15:00")
end

T["DST boundary: America/New_York"] = function()
  eq(off("America/New_York", "2026-03-08T06:59"), -18000)
  eq(off("America/New_York", "2026-03-08T07:00"), -14400)
  eq(off("America/New_York", "2026-11-01T05:59"), -14400)
  eq(off("America/New_York", "2026-11-01T06:00"), -18000)
  local _, _, abbr = tz.to_local("America/New_York", utc("2026-07-01T00:00"))
  eq(abbr, "EDT")
  _, _, abbr = tz.to_local("America/New_York", utc("2026-01-01T00:00"))
  eq(abbr, "EST")
end

T["DST boundary: Europe/Berlin"] = function()
  eq(off("Europe/Berlin", "2026-03-29T00:59"), 3600)
  eq(off("Europe/Berlin", "2026-03-29T01:00"), 7200)
  eq(off("Europe/Berlin", "2026-10-25T00:59"), 7200)
  eq(off("Europe/Berlin", "2026-10-25T01:00"), 3600)
end

T["a nonexistent time moves to the post-transition time"] = function()
  -- NY 2026-03-08 02:30 does not exist -> 03:30 EDT
  local u = tz.to_utc("America/New_York", utc("2026-03-08T02:30"))
  eq(tz.format_stamp((tz.to_local("America/New_York", u))), "2026-03-08T03:30")
  eq(u, utc("2026-03-08T07:30"))
  -- Berlin 2026-03-29 02:30 does not exist -> 03:30
  u = tz.to_utc("Europe/Berlin", utc("2026-03-29T02:30"))
  eq(tz.format_stamp((tz.to_local("Europe/Berlin", u))), "2026-03-29T03:30")
  -- Boundaries right before/after the transition
  eq(tz.to_utc("America/New_York", utc("2026-03-08T01:59")), utc("2026-03-08T06:59"))
  eq(tz.to_utc("America/New_York", utc("2026-03-08T03:00")), utc("2026-03-08T07:00"))
end

T["an ambiguous time uses the earlier (DST) offset"] = function()
  local u, o = tz.to_utc("America/New_York", utc("2026-11-01T01:30"))
  eq({ u, o }, { utc("2026-11-01T05:30"), -14400 })
  u, o = tz.to_utc("Europe/Berlin", utc("2026-10-25T02:30"))
  eq({ u, o }, { utc("2026-10-25T00:30"), 7200 })
  -- Outside the ambiguous range
  eq(tz.to_utc("America/New_York", utc("2026-11-01T00:59")), utc("2026-11-01T04:59"))
  eq(tz.to_utc("America/New_York", utc("2026-11-01T02:00")), utc("2026-11-01T07:00"))
end

T["after the last transition, the future is computed from the POSIX rule"] = function()
  -- 2050-03-13 (second Sunday) 07:00Z start, 2050-11-06 06:00Z end
  eq(off("America/New_York", "2050-03-13T06:59"), -18000)
  eq(off("America/New_York", "2050-03-13T07:00"), -14400)
  eq(off("America/New_York", "2050-11-06T05:59"), -14400)
  eq(off("America/New_York", "2050-11-06T06:00"), -18000)
  eq(off("Europe/Berlin", "2050-03-27T00:59"), 3600) -- last Sunday 01:00Z
  eq(off("Europe/Berlin", "2050-03-27T01:00"), 7200)
  eq(off("Asia/Seoul", "2099-01-01T00:00"), 32400)
  -- Southern hemisphere (DST spans the new year): Sydney
  eq(off("Australia/Sydney", "2050-01-15T00:00"), 39600)
  eq(off("Australia/Sydney", "2050-07-15T00:00"), 36000)
end

T["POSIX TZ parser"] = function()
  local r = tzif.parse_posix("EST5EDT,M3.2.0,M11.1.0")
  eq({ r.std[1], r.dst[1], r.std[2], r.dst[2] }, { -18000, -14400, "EST", "EDT" })
  r = tzif.parse_posix("<+0530>-5:30")
  eq({ r.std[1], r.std[2], r.dst }, { 19800, "+0530", nil })
  r = tzif.parse_posix("CET-1CEST,M3.5.0,M10.5.0/3")
  eq(r["end"].time, 10800)
  eq(tzif.parse_posix(""), nil)
  eq(tzif.parse_posix("garbage!!"), nil)
end

T["bundled/system TZif results match"] = function()
  local dir = vim.env.TZDIR or "/usr/share/zoneinfo"
  if vim.fn.isdirectory(dir) == 0 then
    MiniTest.skip("no system tzdata")
  end
  local zones = { "Asia/Seoul", "America/New_York", "Europe/Berlin", "Australia/Sydney", "America/Sao_Paulo", "Asia/Kolkata", "Europe/London", "UTC" }
  local t0, t1 = utc("2000-01-01T00:00"), utc("2060-01-01T00:00")
  for _, zone in ipairs(zones) do
    local t = t0
    while t < t1 do
      local a = { tz.offset_at(zone, t, "bundled") }
      local b = { tz.offset_at(zone, t, "system") }
      if a[1] ~= b[1] or a[2] ~= b[2] or a[3] ~= b[3] then
        error(string.format("%s mismatch at %d: %s vs %s", zone, t, vim.inspect(a), vim.inspect(b)))
      end
      t = t + 86400 * 3 + 3607
    end
  end
end

T["unknown zone"] = function()
  eq(tz.exists("Nowhere/City"), false)
  eq(tz.exists("../etc/passwd"), false)
  eq(tz.exists("Asia/Seoul"), true)
  eq((tz.get("Nowhere/City")), nil)
end

T["tzdata=system: a directory name (Asia) is an unknown zone, not an error"] = function()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/Asia", "p")
  local orig_dir, orig_src, orig_notify = vim.env.TZDIR, tz.source, vim.notify
  local msgs = {}
  vim.env.TZDIR = dir
  tz.source = "system"
  vim.notify = function(msg) msgs[#msgs + 1] = msg end
  local ok, res = pcall(tz.exists, "Asia")
  local ok2, err2 = pcall(require("calendric.actions").timezone, "Asia")
  vim.env.TZDIR, tz.source, vim.notify = orig_dir, orig_src, orig_notify
  vim.fn.delete(dir, "rf")
  eq({ ok, res }, { true, false })
  eq({ ok2, err2 }, { true, nil })
  eq(msgs, { "calendric: unknown time zone: Asia" })
end

T["offset notation parsing (Z, +09:00)"] = function()
  local w, o, has_time = tz.parse_stamp("2026-11-02T04:00Z")
  eq({ w, o, has_time }, { utc("2026-11-02T04:00"), 0, true })
  w, o = tz.parse_stamp("2026-11-02T13:00:00+09:00")
  eq({ w, o }, { utc("2026-11-02T13:00"), 32400 })
  w, o = tz.parse_stamp("2026-11-02T13:00-0330")
  eq(o, -12600)
  w, o, has_time = tz.parse_stamp("2026-11-02")
  eq({ o, has_time }, { nil, false })
  eq((tz.parse_stamp("2026-11-02T25:00")), nil)
  eq((tz.parse_stamp("2026-11-02T13:00+9")), nil)
  eq((tz.parse_stamp("nope")), nil)
  local ev = tz.normalize_event({ start = "2026-11-02T13:00+09:00", ["end"] = "2026-11-02T14:30+09:00" })
  eq({ ev.start, ev["end"], ev.tz }, { "2026-11-02T04:00", "2026-11-02T05:30", "UTC" })
  ev = tz.normalize_event({ start = "2026-11-02T04:00Z", tz = "Asia/Seoul" })
  eq({ ev.start, ev.tz }, { "2026-11-02T13:00", "Asia/Seoul" })
  ev = tz.normalize_event({ start = "2026-11-02T13:00", tz = "Asia/Seoul" })
  eq(ev.start, "2026-11-02T13:00")
end

-- Detection -------------------------------------------------------------

local function deps(over)
  return vim.tbl_extend("force", {
    getenv = function() end,
    is_windows = function()
      return false
    end,
    readlink = function() end,
    readfile = function() end,
    run = function() end,
    warn = function() end,
  }, over or {})
end

T["detection: TZ environment variable"] = function()
  eq({ tz.detect(deps({ getenv = function() return "Europe/Berlin" end })) }, { "Europe/Berlin", "env" })
  eq({ tz.detect(deps({ getenv = function() return ":Asia/Seoul" end })) }, { "Asia/Seoul", "env" })
  -- Unknown values are ignored and the next step is tried
  eq({ tz.detect(deps({
    getenv = function() return "Bogus/Zone" end,
    readlink = function() return "/usr/share/zoneinfo/Asia/Tokyo" end,
  })) }, { "Asia/Tokyo", "localtime" })
end

T["detection: /etc/localtime link"] = function()
  eq({ tz.detect(deps({ readlink = function() return "../usr/share/zoneinfo/America/New_York" end })) }, { "America/New_York", "localtime" })
  eq({ tz.detect(deps({ readlink = function() return "/var/db/timezone/zoneinfo/Asia/Seoul" end })) }, { "Asia/Seoul", "localtime" })
end

T["detection: /etc/timezone, timedatectl"] = function()
  eq({ tz.detect(deps({ readfile = function() return "Europe/London\n" end })) }, { "Europe/London", "timezone" })
  eq({ tz.detect(deps({ run = function() return "Asia/Seoul\n" end })) }, { "Asia/Seoul", "timedatectl" })
end

T["detection: Windows registry name mapping (mocked)"] = function()
  local out = "\r\nHKEY_LOCAL_MACHINE\\SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation\r\n    TimeZoneKeyName    REG_SZ    Korea Standard Time\r\n\r\n"
  local seen
  local d = deps({
    is_windows = function() return true end,
    run = function(cmd)
      seen = cmd
      return out
    end,
    readlink = function() error("must not be called on Windows") end,
  })
  eq({ tz.detect(d) }, { "Asia/Seoul", "registry" })
  eq(seen[1], "reg")
  d.run = function() return out:gsub("Korea Standard Time", "Eastern Standard Time") end
  eq({ tz.detect(d) }, { "America/New_York", "registry" })
  d.run = function() return "    TimeZoneKeyName    REG_SZ    Mars Standard Time" end
  local warned
  d.warn = function() warned = true end
  local name, src = tz.detect(d)
  eq(src, "fallback")
  eq(warned, true)
end

T["detection: fixed-offset fallback on failure + one warning"] = function()
  local warns = 0
  local name, src = tz.detect(deps({ warn = function() warns = warns + 1 end }))
  eq(src, "fallback")
  eq(warns, 1)
  assert(name == "UTC" or name:match("^Etc/GMT[+-]%d+$"), name)
  assert(tz.exists(name))
  -- The fixed offset matches the actual OS offset
  local now = os.time()
  local lt, ut = os.date("*t", now), os.date("!*t", now)
  ut.isdst = lt.isdst
  local expected = math.floor((os.time(lt) - os.time(ut)) / 3600 + 0.5) * 3600
  eq((tz.offset_at(name, now)), expected)
end

T["windows mapping table / bundled data exist"] = function()
  local w = require("calendric.tz.windows")
  eq(w["Korea Standard Time"], "Asia/Seoul")
  for _, iana in pairs(w) do
    assert(tz.exists(iana) or iana == "Europe/Budapest" or iana == "Europe/Warsaw" or iana == "Europe/Bucharest" or iana == "Europe/Chisinau" or iana == "America/Regina", iana)
  end
end

T["converting a time zone not in the bundle returns nil, err instead of an error"] = function()
  local c, err = tz.convert("2027-01-01T00:00", "Pacific/Kiritimati", "Asia/Seoul")
  eq({ c, err }, { nil, "unknown time zone: Pacific/Kiritimati" })
  eq(tz.convert("2026-12-31T19:00", "Asia/Seoul", "No/Such_Zone"), nil)
end

T["redetect: updates a changed zone, asynchronously if a command is needed, and never warns"] = function()
  local config = require("calendric.config")
  local detect, notify, env = tz.detect, vim.notify, vim.env.TZ
  local changes, warns = 0, 0
  local function on_change()
    changes = changes + 1
  end
  local ok, err = pcall(function()
    vim.notify = function()
      warns = warns + 1
    end
    config.setup({})
    tz.redetect(on_change) -- nothing detected yet
    vim.env.TZ = "Asia/Seoul"
    eq(tz.local_zone(), "Asia/Seoul")
    tz.redetect(on_change)
    eq(changes, 0) -- unchanged
    vim.env.TZ = "Europe/London"
    tz.redetect(on_change)
    eq({ changes, tz.local_zone() }, { 1, "Europe/London" })
    -- The display override stays, the zone below it is updated
    tz.set_display_zone("America/New_York")
    vim.env.TZ = "Asia/Tokyo"
    tz.redetect(on_change)
    eq({ changes, tz.local_zone(), tz.home_zone() }, { 2, "America/New_York", "Asia/Tokyo" })
    tz.set_display_zone(nil)
    -- A detection command does not block
    local function detect_with(cmd)
      tz.detect = function(d)
        local out = d.run(cmd)
        if out then
          return vim.trim(out), "timedatectl"
        end
        d.warn("failed")
        return "Etc/GMT-3", "fallback"
      end
    end
    detect_with({ vim.v.progpath, "--headless", "-u", "NONE", "+lua io.write('Asia/Kolkata')", "+q" })
    tz.redetect(on_change)
    eq(tz.local_zone(), "Asia/Tokyo")
    assert(vim.wait(3000, function()
      return changes == 3
    end))
    eq(tz.local_zone(), "Asia/Kolkata")
    -- A failed detection keeps the detected zone
    detect_with({ "calendric-no-such-command" })
    tz.redetect(on_change)
    eq({ changes, tz.local_zone(), warns }, { 3, "Asia/Kolkata", 0 })
    -- A configured zone is never detected
    config.setup({ timezone = "Asia/Seoul" })
    eq(tz.local_zone(), "Asia/Seoul")
    tz.detect = function()
      error("must not detect")
    end
    tz.redetect(on_change)
    eq(tz.local_zone(), "Asia/Seoul")
  end)
  tz.detect, vim.notify, vim.env.TZ = detect, notify, env
  config.setup({})
  assert(ok, err)
end

return T
