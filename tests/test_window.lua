-- Calendar window lifecycle and appearance under user settings
local eq = MiniTest.expect.equality
local H = require("helpers")

local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({ hooks = { post_once = child.stop } })

-- Set up with one coral event on 2026-12-22 (today). The calendar is not open yet
local function start(before)
  local dir = H.tmpdir()
  H.write(dir .. "/default/2026.json", vim.json.encode({
    version = 1, year = 2026,
    events = {
      { id = "A", title = "Plan", start = "2026-12-22T10:00", tz = "Asia/Seoul", color = "coral" },
      { id = "B", title = "Trip", start = "2026-12-23", ["end"] = "2026-12-24", color = "sky", location = "Busan" },
    },
  }))
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.o.lines, child.o.columns = 40, 120
  child.lua(string.format([[
    local date = require("calendric.date")
    date.today = function() return date.ymd(2026, 12, 22) end
    %s
    _G.msgs = {}
    vim.notify = function(msg) table.insert(_G.msgs, msg) end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul" })
  ]], before or "", dir))
  return dir
end

local function nwin() return child.lua_get("#vim.api.nvim_tabpage_list_wins(0)") end
local function has_session() return child.lua_get("require('calendric').session ~= nil") end

T["a window that cannot show the calendar gives a message and leaves nothing behind"] = function()
  for _, before in ipairs({
    "vim.o.hidden = false; vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'changed' })",
    "vim.wo.winfixbuf = true",
  }) do
    start(before)
    local bufs = child.lua_get("#vim.api.nvim_list_bufs()")
    for i, cmd in ipairs({ "Calendric", "Calendric goto 2026-12-25", "Calendric view week" }) do
      child.cmd(cmd)
      local msgs = child.lua_get("_G.msgs")
      eq(#msgs, i)
      eq(msgs[i]:match("^calendric: cannot open in this window: E%d+: [^\n]+$") ~= nil, true)
      eq({ has_session(), child.lua_get("#vim.api.nvim_list_bufs()") }, { false, bufs })
    end
    eq(child.lua_get("#vim.tbl_filter(function(a) return (a.group_name or ''):find('calendric_buf') end, vim.api.nvim_get_autocmds({}))"), 0)
  end
end

T["gq keeps the window and shows the previous buffer with its options"] = function()
  start("vim.o.number = true; vim.o.list = true; vim.o.colorcolumn = '20'")
  child.cmd("edit " .. H.tmpdir() .. "/f.txt")
  local buf = child.api.nvim_get_current_buf()
  child.cmd("vsplit")
  child.cmd("Calendric")
  eq(child.wo.number, false)
  child.type_keys("gq")
  eq({ nwin(), child.api.nvim_get_current_buf(), has_session() }, { 2, buf, false })
  eq({ child.wo.number, child.wo.list, child.wo.colorcolumn }, { true, true, "20" })
  eq(child.lua_get("vim.fn.bufexists('calendric://month')"), 0)
  -- only window; another buffer opened over the calendar keeps the user's options too
  child.cmd("only")
  child.cmd("Calendric")
  child.type_keys("gw", "gq")
  eq({ nwin(), child.api.nvim_get_current_buf(), child.wo.winbar }, { 1, buf, "" })
  child.cmd("Calendric")
  child.cmd("edit " .. H.tmpdir() .. "/g.txt")
  eq({ child.wo.number, child.go.number, has_session() }, { true, true, false })
end

T["gq shows the alternate or an empty buffer if the previous one was deleted"] = function()
  start()
  child.cmd("edit " .. H.tmpdir() .. "/f.txt")
  child.cmd("vsplit")
  child.cmd("Calendric")
  child.cmd("bwipeout " .. child.lua_get("require('calendric').session.prev_buf"))
  eq(nwin(), 1) -- :bwipeout closed the other window showing it
  child.type_keys("gq")
  eq({ nwin(), child.api.nvim_buf_get_name(0), child.bo.buftype, has_session() }, { 1, "", "", false })
end

T[":q and :bdelete on the calendar still close its window"] = function()
  for _, cmd in ipairs({ "q", "bdelete" }) do
    start()
    child.cmd("vsplit")
    child.cmd("Calendric")
    child.cmd(cmd)
    eq({ nwin(), has_session() }, { 1, false })
  end
end

T["saving in the edit window after the calendar was closed saves and closes it"] = function()
  for _, close in ipairs({ "gq", ":q<CR>" }) do
    local dir = start()
    child.cmd("vsplit")
    child.cmd("Calendric")
    child.type_keys("<Tab>", "i")
    eq(child.bo.filetype, "calendric-edit")
    child.api.nvim_buf_set_lines(0, 0, 1, false, { "title: Changed" })
    local edit = child.api.nvim_get_current_win()
    child.lua("vim.api.nvim_set_current_win(require('calendric').session.win)")
    child.type_keys(close)
    eq(has_session(), false)
    child.api.nvim_set_current_win(edit)
    child.cmd("write")
    child.lua("vim.wait(50)")
    eq(child.api.nvim_win_is_valid(edit), false)
    eq(H.read(dir .. "/default/2026.json"):find("Changed", 1, true) ~= nil, true)
    eq(child.lua_get("_G.msgs"), {})
    eq(child.cmd_capture("messages"), "")
  end
end

T["confirming a delete after the calendar was closed raises no error"] = function()
  local dir = start()
  child.cmd("vsplit")
  child.cmd("Calendric")
  child.type_keys("<Tab>", "x")
  child.lua("require('calendric').close()")
  child.type_keys("y")
  eq(H.read(dir .. "/default/2026.json"):find("Plan", 1, true), nil)
  eq(child.cmd_capture("messages"), "")
end

T["event colors survive colorscheme, background and theme changes"] = function()
  start()
  local function bullet()
    return child.lua_get("vim.api.nvim_get_hl(0, { name = 'CalendricBullet_CalendricEventCoralAccent' }).fg or 0")
  end
  child.cmd("colorscheme blue") -- no calendar open
  child.cmd("Calendric")
  eq(bullet() ~= 0, true)
  child.o.background = "light"
  child.cmd("colorscheme blue")
  child.cmd("Calendric theme light")
  eq(bullet(), 0xE07A84)
  child.cmd("colorscheme default")
  eq(bullet(), 0xE07A84)
  child.cmd("Calendric theme dark")
  eq(bullet(), 0xE88D96)
  child.cmd("Calendric theme auto")
  child.o.background = "dark"
  eq(bullet(), 0xE88D96)
  child.o.background = "light"
  eq(bullet(), 0xE07A84)
end

T["cursorcolumn, colorcolumn and spell are off in the calendar window"] = function()
  start("vim.o.cursorcolumn = true; vim.o.colorcolumn = '20'; vim.o.spell = true")
  child.cmd("Calendric")
  eq({ child.wo.cursorcolumn, child.wo.colorcolumn, child.wo.spell }, { false, "", false })
end

-- Display widths of the buffer lines and of the overlay (header, panel) lines that differ from the window width
local function misaligned()
  return child.lua_get([[(function()
    local s, out = require("calendric").session, {}
    local w = vim.api.nvim_win_get_width(s.win)
    for _, l in ipairs(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)) do
      local n = vim.fn.strdisplaywidth(l)
      if l ~= "" and n ~= w - (s.view == "month" and s.panel_w or 0) then out[#out + 1] = n .. ":" .. l end
    end
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(s.buf, require("calendric.render").ns_header, 0, -1, { details = true })) do
      local text = table.concat(vim.tbl_map(function(c) return c[1] end, m[4].virt_text))
      local n = vim.fn.strdisplaywidth(text) + m[4].virt_text_win_col
      if m[4].virt_text_win_col ~= 1 and n ~= w and not (s.panel_w and n == w - s.panel_w) then out[#out + 1] = n .. ":" .. text end
    end
    return out
  end)()]])
end

T["ambiwidth=double: the grid stays aligned with ASCII lines in every view"] = function()
  start("vim.o.ambiwidth = 'double'")
  child.cmd("Calendric")
  for _, columns in ipairs({ 120, 70 }) do -- detail panel at the right / at the bottom
    child.o.columns = columns
    child.lua("vim.wait(100)")
    for _, view in ipairs({ "gm", "gw", "gd" }) do
      child.type_keys(view)
      for _ = 1, 2 do
        child.type_keys("zp")
        eq(misaligned(), {})
      end
    end
  end
  child.type_keys("gm")
  local lines = table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  eq({ lines:find("| * 10:00", 1, true) ~= nil, lines:find("─", 1, true) }, { true, nil })
end

T["changing ambiwidth redraws an open calendar"] = function()
  start()
  child.cmd("Calendric")
  eq(misaligned(), {})
  child.o.ambiwidth = "double"
  child.lua("vim.wait(100)")
  eq(misaligned(), {})
  child.o.ambiwidth = "single"
  child.lua("vim.wait(100)")
  eq(misaligned(), {})
  eq(table.concat(child.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("│ • 10:00", 1, true) ~= nil, true)
end

return T
