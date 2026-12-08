-- Shared test utilities: temporary store, event factory, today mocking
local date = require("calendric.date")

local H = {}

local tmpdirs = {}
vim.api.nvim_create_autocmd("VimLeavePre", {
  callback = function()
    for _, d in ipairs(tmpdirs) do
      vim.fn.delete(d, "rf")
    end
  end,
})

--- Temporary directory (deleted on exit)
function H.tmpdir()
  local d = vim.fn.tempname()
  vim.fn.mkdir(d, "p")
  tmpdirs[#tmpdirs + 1] = d
  return d
end

--- Temporary store { store, dir }
function H.store(opts)
  opts = opts or {}
  local dir = opts.dir or H.tmpdir()
  local store = require("calendric.storage.json").new({
    dir = dir,
    calendars = opts.calendars,
    default_calendar = opts.default_calendar,
  })
  return store, dir
end

local seq = 0
--- Event factory
function H.event(over)
  seq = seq + 1
  local ev = { id = string.format("EV%04d", seq), title = "event" .. seq, start = "2026-11-02", all_day = true, updated = "2026-01-01T00:00:00Z" }
  return vim.tbl_extend("force", ev, over or {})
end

--- Mock date.today. Returns a restore function.
function H.mock_today(y, m, d)
  local orig = date.today
  date.today = function()
    return date.ymd(y, m, d)
  end
  return function()
    date.today = orig
  end
end

function H.read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

function H.write(path, content)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(content)
  f:close()
end

local snap_dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/snapshots"

--- Compare an array of lines with tests/snapshots/{name}.txt. With UPDATE_SNAPSHOTS=1, (re)generates the file.
function H.expect_snapshot(name, lines)
  local path = snap_dir .. "/" .. name .. ".txt"
  local actual = table.concat(lines, "\n") .. "\n"
  if os.getenv("UPDATE_SNAPSHOTS") then
    H.write(path, actual)
    return
  end
  MiniTest.expect.equality(H.read(path), actual)
end

return H
