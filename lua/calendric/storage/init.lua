-- Storage interface. The only backend right now is JSON.
local M = {}

--- Create the store from the settings (config.options)
function M.new(opts)
  local config = require("calendric.config")
  opts = opts or {}
  local calendars = opts.calendars or config.options.calendars
  local hol = config.options.holidays.calendar
  if not calendars[hol] then -- the holiday calendar is read-only by default
    calendars = vim.tbl_extend("force", calendars, { [hol] = { name = "공휴일", color = "red", readonly = true } })
  end
  return require("calendric.storage.json").new({
    dir = opts.dir or config.storage_dir(),
    calendars = calendars,
    default_calendar = opts.default_calendar or config.options.default_calendar,
  })
end

return M
