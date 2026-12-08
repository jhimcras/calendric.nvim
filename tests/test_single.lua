local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

local function start()
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
    vim.cmd("only")
    vim.cmd("Calendric")
    _G.msgs = {}
    vim.notify = function(msg) table.insert(_G.msgs, msg) end
  ]], H.tmpdir()))
end

local function nwin() return child.lua_get("#vim.api.nvim_list_wins()") end
local function nmsg() return child.lua_get("#_G.msgs") end

T["running Calendric again warns and does not add buffers"] = function()
  start()
  local buf = child.lua_get("require('calendric').session.buf")
  child.cmd("Calendric")
  eq(child.lua_get("require('calendric').session.buf"), buf)
  eq(nwin(), 1)
  eq(nmsg(), 1)
end

T["split / vsplit closes the new window and warns"] = function()
  start()
  child.cmd("split")
  child.lua("vim.wait(100)")
  eq(nwin(), 1)
  eq(nmsg(), 1)
  child.cmd("vsplit")
  child.lua("vim.wait(100)")
  eq(nwin(), 1)
  eq(nmsg(), 2)
  eq(child.lua_get("vim.bo.filetype"), "calendric")
end

-- When the window briefly narrows, Neovim moves leftcol to keep the cursor visible, but rendering fits the window width so it must return to 0
local function view()
  child.lua("vim.wait(100)")
  child.cmd("redraw")
  return child.lua_get([[(function()
    local s = require("calendric").session
    local v = vim.api.nvim_win_call(s.win, vim.fn.winsaveview)
    local line = vim.api.nvim_buf_get_lines(s.buf, v.lnum - 1, v.lnum, false)[1]
    return { leftcol = v.leftcol, fits = vim.fn.strdisplaywidth(line) <= vim.api.nvim_win_get_width(s.win) }
  end)()]])
end

T["horizontal scroll (leftcol) stays 0 after vsplit"] = function()
  start()
  child.o.columns = 120
  child.lua("vim.wait(100)")
  child.type_keys("$") -- cursor to the rightmost column
  eq(view(), { leftcol = 0, fits = true })
  child.cmd("vsplit") -- same buffer: the new window is closed, but the window narrows in the meantime
  eq(view(), { leftcol = 0, fits = true })
  child.cmd("vsplit " .. H.tmpdir() .. "/x.txt") -- another buffer: redraw at the narrowed width
  child.cmd("wincmd p")
  eq(view(), { leftcol = 0, fits = true })
  child.cmd("only")
  eq(view(), { leftcol = 0, fits = true })
end

local function session_file()
  return H.tmpdir() .. "/Session.vim"
end

T["session save/load: restores view and date"] = function()
  start()
  local f = session_file()
  child.cmd("split " .. H.tmpdir() .. "/x.txt")
  child.cmd("wincmd j")
  child.lua("require('calendric.actions').view('week')")
  child.lua("require('calendric.cursor').goto_date(require('calendric').session.cursor, require('calendric.date').parse_iso('2026-03-10'), {})")
  child.lua("require('calendric.render').draw(require('calendric').session)")
  child.o.sessionoptions = "blank,buffers,curdir,globals,winsize"
  child.cmd("mksession! " .. f)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua("require('calendric').setup({ storage = { dir = " .. string.format("%q", H.tmpdir()) .. " }, timezone = 'Asia/Seoul' })")
  child.o.sessionoptions = "blank,buffers,curdir,globals,winsize"
  child.cmd("source " .. f)
  eq(child.lua_get("vim.bo.filetype"), "calendric")
  eq(child.lua_get("require('calendric').session.view"), "week")
  eq(child.lua_get("require('calendric').session.cursor.date"), "2026-03-10")
  eq(child.lua_get("vim.api.nvim_get_current_buf() == require('calendric').session.buf"), true)
  eq(nwin(), 2)
end

T["loading a session without a calendar window raises no error"] = function()
  child.restart({ "-u", "tests/minimal_init.lua" })
  local f = session_file()
  child.cmd("edit " .. H.tmpdir() .. "/y.txt")
  child.cmd("mksession! " .. f)
  child.cmd("source " .. f)
  eq(child.lua_get("require('calendric').session"), vim.NIL)
end

return T
