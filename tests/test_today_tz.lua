-- "Today" follows the display time zone, not the system (process) time zone
local eq = MiniTest.expect.equality
local date = require("calendric.date")
local tz = require("calendric.tz")
local cursor = require("calendric.cursor")
local week = require("calendric.view.week")
local H = require("helpers")

-- 2026-12-10T23:00Z = Seoul 2026-12-11 08:00, New York 2026-12-10 18:00
local UTC = (tz.parse_stamp("2026-12-10T23:00Z"))

local orig_time, orig_date, orig_tz
local T = MiniTest.new_set({
  hooks = {
    pre_case = function()
      orig_time, orig_date, orig_tz = os.time, os.date, vim.env.TZ
      os.time = function(t)
        if t then
          return orig_time(t)
        end
        return UTC
      end
      os.date = function(f, t)
        return orig_date(f, t or UTC)
      end
      vim.env.TZ = "Asia/Seoul" -- system time zone
      tz.set_display_zone("America/New_York")
    end,
    post_case = function()
      os.time, os.date, vim.env.TZ = orig_time, orig_date, orig_tz
      tz.set_display_zone(nil)
    end,
  },
})

T["today is the date in the display time zone"] = function()
  eq(date.format(date.today()), "2026-12-10")
  tz.set_display_zone("Asia/Seoul")
  eq(date.format(date.today()), "2026-12-11")
end

T["cursor today move uses the display time zone date"] = function()
  local c = cursor.new("2026-11-01")
  cursor.move(c, "today")
  eq(c.date, "2026-12-10")
end

T["now marker only drawn when now's date is the today column"] = function()
  local now = (tz.to_local("America/New_York", UTC)) -- 2026-12-10 18:00 wall
  local function now_count(today)
    local r = week.build({
      model = require("calendric.model").new({ display_tz = "America/New_York" }),
      store = H.store(),
      today = today,
      cursor = cursor.new("2026-12-10"),
      width = 100,
      week_start = 1,
      hide_weekend = false,
      slot_minutes = 60,
      day_start = 8,
      day_end = 20,
      day_detail_min_width = 30,
      local_tz = "America/New_York",
      extra_timezones = {},
      now = now,
    })
    local n = 0
    for _, h in ipairs(r.hls) do
      if h.group == "CalendricNowSlot" then
        n = n + 1
      end
    end
    return n
  end
  eq(now_count(date.ymd(2026, 12, 10)), 1)
  eq(now_count(date.ymd(2026, 12, 11)), 0) -- today column is a different date from now
end

return T
