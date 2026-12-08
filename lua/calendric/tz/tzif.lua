-- TZif / POSIX TZ rule parser and zone lookup.
-- zone = { trans = {utc...}, idx = {type indices...}, types = {{off, dst, abbr}...}, footer = "POSIX TZ" }
local date = require("calendric.date")

local M = {}

-- Read big-endian integers (LuaJIT has no string.unpack)
local function be(data, pos, size, signed)
  local v = 0
  for i = 0, size - 1 do
    v = v * 256 + data:byte(pos + i)
  end
  if signed and data:byte(pos) >= 128 then
    v = v - 2 ^ (8 * size)
  end
  return v
end

--- TZif binary string -> zone (prefers the v2+ 64-bit block). Returns nil, err on failure
function M.parse(data)
  if data:sub(1, 4) ~= "TZif" then
    return nil, "not a TZif file"
  end
  local version = data:sub(5, 5)
  local pos = 1
  local function block(tsize)
    local isut, isstd, leap, timecnt, typecnt, charcnt =
      be(data, pos + 20, 4), be(data, pos + 24, 4), be(data, pos + 28, 4), be(data, pos + 32, 4), be(data, pos + 36, 4), be(data, pos + 40, 4)
    local p = pos + 44
    local trans, idx, types = {}, {}, {}
    for i = 1, timecnt do
      trans[i] = be(data, p, tsize, true)
      p = p + tsize
    end
    for i = 1, timecnt do
      idx[i] = data:byte(p) + 1
      p = p + 1
    end
    local raw = {}
    for i = 1, typecnt do
      raw[i] = { be(data, p, 4, true), data:byte(p + 4), data:byte(p + 5) }
      p = p + 6
    end
    local chars = data:sub(p, p + charcnt - 1)
    p = p + charcnt
    for i, r in ipairs(raw) do
      types[i] = { r[1], r[2], chars:match("^[^%z]*", r[3] + 1) }
    end
    p = p + leap * (tsize + 4) + isstd + isut
    return { trans = trans, idx = idx, types = types }, p
  end
  local zone, p = block(4)
  if version >= "2" then
    pos = p
    zone, p = block(8)
    zone.footer = data:match("^\n([^\n]*)\n", p) or ""
  end
  return zone
end

local function parse_offset(s, i)
  local sign, h, rest = s:match("^([+-]?)(%d+)()", i)
  if not h then
    return nil, i
  end
  local secs = tonumber(h) * 3600
  i = rest
  local m, r2 = s:match("^:(%d+)()", i)
  if m then
    secs = secs + tonumber(m) * 60
    i = r2
    local sec, r3 = s:match("^:(%d+)()", i)
    if sec then
      secs = secs + tonumber(sec)
      i = r3
    end
  end
  return sign == "-" and -secs or secs, i
end

local function parse_name(s, i)
  local n, r = s:match("^<([^>]+)>()", i)
  if n then
    return n, r
  end
  n, r = s:match("^(%a%a%a+)()", i)
  return n, r or i
end

local function parse_date_rule(s)
  local body, time = s:match("^([^/]+)/?(.*)$")
  local r = { time = 7200 }
  if time ~= "" then
    r.time = parse_offset(time, 1)
  end
  local m, w, d = body:match("^M(%d+)%.(%d+)%.(%d+)$")
  if m then
    r.kind, r.m, r.w, r.d = "M", tonumber(m), tonumber(w), tonumber(d)
  elseif body:match("^J%d+$") then
    r.kind, r.n = "J", tonumber(body:sub(2))
  elseif body:match("^%d+$") then
    r.kind, r.n = "n", tonumber(body)
  else
    return nil
  end
  return r
end

--- POSIX TZ string -> rule { std = {off, abbr}, dst = {off, abbr}|nil, start, end }. nil for an empty string or on failure
function M.parse_posix(s)
  if not s or s == "" then
    return nil
  end
  local name, i = parse_name(s, 1)
  if not name then
    return nil
  end
  local off
  off, i = parse_offset(s, i)
  if not off then
    return nil
  end
  local rule = { std = { -off, name } }
  if i > #s then
    return rule
  end
  local dname
  dname, i = parse_name(s, i)
  if not dname then
    return nil
  end
  local doff, ni = parse_offset(s, i)
  rule.dst = { doff and -doff or rule.std[1] + 3600, dname }
  i = doff and ni or i
  local a, b = s:match("^,([^,]+),([^,]+)$", i)
  rule.start = parse_date_rule(a or "M3.2.0")
  rule["end"] = parse_date_rule(b or "M11.1.0")
  if not rule.start or not rule["end"] then
    return nil
  end
  return rule
end

-- Epoch seconds (local wall clock) of the rule for the given year
local function rule_secs(r, year)
  local day
  if r.kind == "M" then
    local first = date.ymd(year, r.m, 1)
    day = first + (r.d - date.weekday(first)) % 7 + (r.w - 1) * 7
    local last = first + date.days_in_month(year, r.m) - 1
    while day > last do
      day = day - 7
    end
  elseif r.kind == "J" then
    day = date.ymd(year, 1, 1) + r.n - 1 + ((date.is_leap(year) and r.n >= 60) and 1 or 0)
  else
    day = date.ymd(year, 1, 1) + r.n
  end
  return (day - date.EPOCH_JDN) * 86400 + r.time
end

--- rule and UTC epoch -> off, isdst(0/1), abbr
function M.rule_lookup(rule, utc)
  if not rule.dst then
    return rule.std[1], 0, rule.std[2]
  end
  local year = (date.to_ymd(math.floor((utc + rule.std[1]) / 86400) + date.EPOCH_JDN))
  local s = rule_secs(rule.start, year) - rule.std[1]
  local e = rule_secs(rule["end"], year) - rule.dst[1]
  local dst
  if s < e then
    dst = utc >= s and utc < e
  else
    dst = not (utc >= e and utc < s)
  end
  if dst then
    return rule.dst[1], 1, rule.dst[2]
  end
  return rule.std[1], 0, rule.std[2]
end

--- zone and UTC epoch (seconds) -> off, isdst(0/1), abbr
function M.lookup(zone, utc)
  if zone.rule == nil then
    zone.rule = M.parse_posix(zone.footer) or false
  end
  local trans = zone.trans
  local n = #trans
  if n == 0 then
    if zone.rule then
      return M.rule_lookup(zone.rule, utc)
    end
    local t = zone.types[1]
    return t[1], t[2], t[3]
  end
  if utc < trans[1] then
    local t = zone.types[1]
    return t[1], t[2], t[3]
  end
  if utc >= trans[n] and zone.rule then
    return M.rule_lookup(zone.rule, utc)
  end
  local lo, hi = 1, n
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if trans[mid] <= utc then
      lo = mid
    else
      hi = mid - 1
    end
  end
  local t = zone.types[zone.idx[lo]]
  return t[1], t[2], t[3]
end

return M
