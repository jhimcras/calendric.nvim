-- Holiday import: Nager.Date API → yearly all-day events in a read-only calendar
local M = {}

local URL = "https://date.nager.at/api/v3/PublicHolidays/%d/%s"

--- Guess the country code from the locale. Region settings (LC_MONETARY/LC_TIME etc.) take precedence over the language (LANG)
--- (e.g. LANG=en_US but LC_TIME=ko_KR gives KR). env: { NAME = value } for tests. nil if not found
function M.locale_country(env)
  env = env or vim.env
  for _, name in ipairs({ "LC_ALL", "LC_MONETARY", "LC_TIME", "LC_PAPER", "LC_ADDRESS", "LC_NUMERIC", "LANG" }) do
    local code = (env[name] or ""):match("^%a%a%a?_(%u%u)")
    if code then
      return code
    end
  end
  local code = (vim.v.lang or ""):match("^%a%a%a?_(%u%u)")
  return env == vim.env and code or nil
end

--- Nager response (decoded list) → event list. Holidays that apply only to some regions are excluded.
function M.to_events(list)
  local out, seen = {}, {}
  for _, h in ipairs(list) do
    if type(h) == "table" and h.date and h.counties == nil then
      seen[h.date] = (seen[h.date] or 0) + 1
      out[#out + 1] = {
        id = string.format("holiday-%s-%d", h.date, seen[h.date]),
        title = h.localName or h.name or h.date,
        start = h.date,
        all_day = true,
      }
    end
  end
  return out
end

--- Per-date event list → list where consecutive dates are merged into a single multi-day event.
--- Adjacent days are merged even if their names differ; titles are joined with ", " in date order without duplicates.
--- The id is based on the start date (holiday-<start date>), so it stays the same across refreshes.
function M.merge(events)
  local date = require("calendric.date")
  local sorted = vim.list_slice(events)
  table.sort(sorted, function(a, b)
    if a.start ~= b.start then
      return a.start < b.start
    end
    return a.id < b.id
  end)
  local out, cur, last = {}, nil, nil
  for _, ev in ipairs(sorted) do
    local d = date.parse_iso(ev.start)
    if cur and d and d <= last + 1 then
      last = math.max(last, d)
      cur["end"] = date.format(last)
      if not cur._names[ev.title] then
        cur._names[ev.title] = true
        cur.title = cur.title .. ", " .. ev.title
      end
    else
      cur = { id = "holiday-" .. ev.start, title = ev.title, start = ev.start, all_day = true, _names = { [ev.title] = true } }
      last = d
      out[#out + 1] = cur
    end
  end
  for _, ev in ipairs(out) do
    ev._names = nil
  end
  return out
end

local function stamp_path(store, cal)
  return vim.fs.joinpath(store.dir, cal, "fetched")
end

local function read_stamp(store, cal)
  local f = io.open(stamp_path(store, cal))
  if not f then
    return nil
  end
  local n = tonumber(f:read("*l"))
  f:close()
  return n
end

local function write_stamp(store, cal)
  local f = io.open(stamp_path(store, cal), "w")
  if f then
    f:write(tostring(os.time()), "\n")
    f:close()
  end
end

--- Fetch one year asynchronously. cb(events | nil, err)
local function request(client, year, country, cb)
  local url = string.format(URL, year, country)
  local cmd, opts = { client, "-fsSL", "--max-time", "15", url }, { text = true }
  if client == "powershell.exe" then
    cmd = { client, "-NoProfile", "-NonInteractive", "-Command", [[
      $ErrorActionPreference = "Stop";
      (Invoke-WebRequest -UseBasicParsing -TimeoutSec 15 -Uri $env:CALENDRIC_HOLIDAY_URL).RawContentStream.CopyTo([Console]::OpenStandardOutput())
    ]] }
    opts.env = { CALENDRIC_HOLIDAY_URL = url }
  end
  local started, err = pcall(vim.system, cmd, opts, function(r)
    vim.schedule(function()
      if r.code ~= 0 then
        return cb(nil, string.format("%d: %s exit %d %s", year, client, r.code, vim.trim(r.stderr or "")))
      end
      local ok, data = pcall(vim.json.decode, r.stdout, { luanil = { object = true, array = true } })
      if not ok or type(data) ~= "table" then
        return cb(nil, year .. ": invalid response")
      end
      cb(M.to_events(data))
    end)
  end)
  if not started then
    cb(nil, string.format("%d: %s: %s", year, client, err))
  end
end

--- Fetch holidays and replace the fetched years of the calendar. opts.silent=true skips the success notification. Runs asynchronously.
function M.fetch(opts)
  opts = opts or {}
  local config = require("calendric.config").options.holidays
  local function fail(msg)
    vim.notify("calendric: holidays: " .. msg, vim.log.levels.ERROR)
  end
  local powershell = vim.fn.has("win32") == 1 and vim.fn.executable("powershell.exe") == 1 and "powershell.exe"
  local client = vim.fn.executable("curl") == 1 and "curl" or powershell
  if not client then
    return fail("curl not found (Windows can also use powershell.exe)")
  end
  local country = config.country or M.locale_country()
  if not country then
    return fail("cannot detect country from locale; set holidays.country")
  end
  country = country:upper()
  local this_year = tonumber(os.date("%Y"))
  local years = {}
  for y = this_year - config.years_before, this_year + config.years_after do
    years[#years + 1] = y
  end
  local all, by_year = {}, {}
  local function step(i, previous_err)
    if i > #years then
      local merged = M.merge(all)
      for _, y in ipairs(years) do
        by_year[y] = {} -- a year without any holidays is cleared; years outside the range are left alone
      end
      for _, ev in ipairs(merged) do
        local y = tonumber(ev.start:sub(1, 4))
        by_year[y] = by_year[y] or {}
        table.insert(by_year[y], ev)
      end
      local s = require("calendric").session
      local store = s and s.store or require("calendric.storage").new()
      local ok, err = store:replace_calendar(config.calendar, by_year)
      if not ok then
        return fail(err)
      end
      write_stamp(store, config.calendar)
      if store.on_change then
        store.on_change(config.calendar, nil)
      end
      if not opts.silent then
        vim.notify(string.format("calendric: %d holidays (%s, %d-%d)", #merged, country, years[1], years[#years]))
      end
      return
    end
    request(client, years[i], country, function(events, err)
      if not events then
        if client == "curl" and powershell then
          client = powershell
          return step(i, err)
        end
        return fail(previous_err and (previous_err .. "\n" .. err) or err)
      end
      for _, ev in ipairs(events) do
        all[#all + 1] = ev
      end
      step(i + 1)
    end)
  end
  step(1)
end

--- When opening the calendar: quietly refresh if refresh_days has passed
function M.auto()
  local config = require("calendric.config").options.holidays
  local days = config.refresh_days
  if type(days) ~= "number" or days <= 0 then
    return
  end
  local s = require("calendric").session
  local last = s and read_stamp(s.store, config.calendar)
  if not last or os.time() - last >= days * 86400 then
    M.fetch({ silent = true })
  end
end

return M
