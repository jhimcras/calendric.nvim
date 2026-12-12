-- The week/day views move the current time slot as time passes, without cursor movement
local eq = MiniTest.expect.equality
local H = require("helpers")

local T = MiniTest.new_set()
local child = MiniTest.new_child_neovim()

T["now timer"] = MiniTest.new_set({ hooks = { post_case = child.stop } })

local function start(view)
  child.restart({ "-u", "tests/minimal_init.lua" })
  child.lua(string.format([[
    -- Clock mock: os.time() returns _G.fake_now (UTC epoch), os.time(t) is unchanged
    local orig = os.time
    _G.fake_now = 1793754300 -- 2026-11-04T01:05Z = 10:05 KST
    os.time = function(t)
      if t then
        return orig(t)
      end
      return _G.fake_now
    end
    local render = require("calendric.render")
    render.NOW_TICK_MS = 20
    _G.draws = 0
    local draw_grid = render.draw_grid
    render.draw_grid = function(...)
      _G.draws = _G.draws + 1
      return draw_grid(...)
    end
    require("calendric").setup({ storage = { dir = %q }, timezone = "Asia/Seoul", default_view = %q, slot_minutes = 60 })
    vim.cmd("only")
    vim.cmd("Calendric")
    _G.now_row = function()
      local s = require("calendric").session
      for _, m in ipairs(vim.api.nvim_buf_get_extmarks(s.buf, render.ns, 0, -1, { details = true })) do
        if m[4].hl_group == "CalendricNowSlot" then
          return m[2]
        end
      end
    end
  ]], H.tmpdir(), view))
end

local function advance(sec)
  child.lua("_G.fake_now = _G.fake_now + " .. sec)
  child.lua("vim.wait(200, function() return false end)") -- let the timer ticks run
end

for _, view in ipairs({ "week", "day" }) do
  T["now timer"]["moves the current time slot without cursor movement (" .. view .. ")"] = function()
    start(view)
    local row = child.lua_get("_G.now_row()") -- 10:05 KST
    assert(row, "no current time slot drawn")
    local draws = child.lua_get("_G.draws")
    advance(20 * 60) -- 10:25: same slot, no redraw
    eq(child.lua_get("_G.draws"), draws)
    eq(child.lua_get("_G.now_row()"), row)
    advance(2 * 3600) -- 12:25: two slots later
    eq(child.lua_get("_G.now_row()"), row + 2)
    eq(child.lua_get("_G.draws"), draws + 1)
  end
end

T["now timer"]["runs only while the week/day view is shown"] = function()
  start("week")
  eq(child.lua_get([[require("calendric").session.now_timer ~= nil]]), true)
  child.cmd("Calendric view month")
  eq(child.lua_get([[require("calendric").session.now_timer == nil]]), true)
  child.cmd("Calendric view week")
  eq(child.lua_get([[require("calendric").session.now_timer ~= nil]]), true)
  child.lua([[_G.s = require("calendric").session; require("calendric").close()]])
  eq(child.lua_get([[_G.s.now_timer == nil]]), true)
end

return T
