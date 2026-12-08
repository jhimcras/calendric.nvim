local eq = MiniTest.expect.equality
local H = require("helpers")
local holidays = require("calendric.holidays")

local T = MiniTest.new_set()

T["locale_country: region settings take precedence over the language (LANG)"] = function()
  eq(holidays.locale_country({ LANG = "ko_KR.UTF-8" }), "KR")
  eq(holidays.locale_country({ LANG = "en_US.UTF-8", LC_TIME = "ko_KR.UTF-8" }), "KR")
  eq(holidays.locale_country({ LANG = "en_US.UTF-8", LC_MONETARY = "ko_KR.UTF-8", LC_TIME = "ja_JP.UTF-8" }), "KR")
  eq(holidays.locale_country({ LC_ALL = "de_DE.UTF-8", LC_TIME = "ko_KR.UTF-8" }), "DE")
  eq(holidays.locale_country({ LANG = "en_US" }), "US")
  eq(holidays.locale_country({ LANG = "C" }), nil)
end

T["to_events: local-language titles, excludes regional holidays, distinguishes ids on the same date"] = function()
  local evs = holidays.to_events({
    { date = "2026-03-01", localName = "삼일절", name = "Independence Movement Day" },
    { date = "2026-03-01", localName = "대체공휴일" },
    { date = "2026-06-03", localName = "지역", counties = { "KR-11" } },
  })
  eq(#evs, 2)
  eq(evs[1].title, "삼일절")
  eq(evs[1].start, "2026-03-01")
  eq(evs[1].all_day, true)
  eq(evs[1].id == evs[2].id, false)
end

T["merge: consecutive dates become one multi-day event, merged even if names differ"] = function()
  local evs = holidays.merge(holidays.to_events({
    { date = "2026-02-17", localName = "설날" },
    { date = "2026-02-16", localName = "설날 전날" },
    { date = "2026-02-18", localName = "설날 다음날" },
    { date = "2026-03-01", localName = "삼일절" },
    { date = "2026-03-01", localName = "대체공휴일" },
    { date = "2026-03-02", localName = "삼일절" },
    { date = "2026-12-31", localName = "연말" },
    { date = "2027-01-01", localName = "신정" },
  }))
  eq(#evs, 3)
  eq(evs[1].title, "설날 전날, 설날, 설날 다음날")
  eq(evs[1].start, "2026-02-16")
  eq(evs[1]["end"], "2026-02-18")
  eq(evs[2].title, "삼일절, 대체공휴일")
  eq(evs[2].start .. evs[2]["end"], "2026-03-012026-03-02")
  eq(evs[3].start .. evs[3]["end"], "2026-12-312027-01-01") -- year boundaries are merged too
  eq(evs[3].id, "holiday-2026-12-31")
  eq(evs[3]._names, nil)
  -- Same id when run again
  eq(holidays.merge(holidays.to_events({ { date = "2026-02-17", localName = "설날" } }))[1].id, "holiday-2026-02-17")
end

T["merge: single-day holidays stay without end"] = function()
  local evs = holidays.merge(holidays.to_events({ { date = "2026-05-05", localName = "어린이날" } }))
  eq(#evs, 1)
  eq(evs[1]["end"], nil)
end

T["replace_calendar: replaces even a read-only calendar, previous events and years are cleared"] = function()
  local store, dir = H.store({ calendars = { holidays = { readonly = true } } })
  eq(store:add(H.event({ calendar = "holidays" })), nil) -- regular writes are refused
  assert(store:replace_calendar("holidays", {
    [2025] = holidays.to_events({ { date = "2025-01-01", localName = "신정" } }),
    [2026] = holidays.to_events({ { date = "2026-01-01", localName = "신정" } }),
  }))
  eq(#store:load_year("holidays", 2025), 1)
  assert(store:replace_calendar("holidays", {
    [2026] = holidays.to_events({ { date = "2026-03-01", localName = "삼일절" } }),
  }))
  local fresh = H.store({ dir = dir, calendars = { holidays = { readonly = true } } })
  eq(#fresh:load_year("holidays", 2025), 0)
  local list = fresh:load_year("holidays", 2026)
  eq(#list, 1)
  eq(list[1].title, "삼일절")
  eq(list[1].calendar, "holidays")
end

T["storage.new: the holidays calendar is read-only by default"] = function()
  require("calendric.config").setup({ storage = { dir = H.tmpdir() } })
  eq(require("calendric.storage").new():info("holidays").readonly, true)
  require("calendric.config").setup({})
end

return T
