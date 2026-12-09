local eq = MiniTest.expect.equality
local layout = require("calendric.view.layout")

local T = MiniTest.new_set()

local function sum(t)
  local n = 0
  for _, v in ipairs(t) do
    n = n + v
  end
  return n
end

T["cell width: cw = floor((W-1)/C) - 1, leftover width goes to the leading columns"] = function()
  local widths, cw = layout.columns(64, 7)
  eq(cw, 8)
  eq(widths, { 8, 8, 8, 8, 8, 8, 8 })
  widths, cw = layout.columns(80, 7)
  eq(cw, 10)
  eq(widths, { 11, 11, 10, 10, 10, 10, 10 })
  for W = 30, 120 do
    eq(1 + sum(layout.columns(W, 7)) + 7, W) -- total width including borders equals the window width
    eq(1 + sum(layout.columns(W, 5)) + 5, W)
  end
end

T["5 columns have wider cells than 7 columns"] = function()
  local w7, cw7 = layout.columns(80, 7)
  local w5, cw5 = layout.columns(80, 5)
  eq(cw5 > cw7, true)
  eq(w5, { 15, 15, 15, 15, 14 })
  eq(#w7, 7)
end

T["compact mode switch (cell width < MIN_CW)"] = function()
  local _, cw, compact = layout.columns(64, 7)
  eq({ cw, compact }, { 8, false })
  local _, cw2, c2 = layout.columns(30, 7) -- cw = 3
  eq({ cw2, c2 }, { 3, true })
  local _, _, c3 = layout.columns(36, 7) -- cw = 4
  eq(c3, false)
  local _, _, c4 = layout.columns(30, 5) -- 5 columns are not compact at the same width
  eq(c4, false)
end

T["cell height: auto fits 5 weeks in the window and caps at 3 weeks, the setting takes precedence"] = function()
  eq(layout.cell_height(37, "auto"), 6) -- 5 weeks x (6+1) = 35 <= 37
  eq(layout.cell_height(10, "auto"), 3) -- minimum height
  eq(layout.cell_height(100, "auto"), 19)
  eq(layout.cell_cap(37, "auto"), 11) -- 3 weeks x (11+1) = 36 <= 37
  eq(layout.cell_cap(10, "auto"), 3) -- not smaller than the base height
  eq(layout.cell_height(40, 4), 4)
  eq(layout.cell_cap(40, 4), 4)
  eq(layout.weeks_per_screen(40, 7), 5)
end

T["truncation: .. when exceeding the width"] = function()
  eq(layout.fit("Sprint 42", 6), "Spri..")
  eq(layout.fit("abc", 6), "abc   ")
  eq(layout.fit("abcdef", 6), "abcdef")
  eq(layout.fit("abcdefg", 6), "abcd..")
  eq(layout.fit("abc", 2), "ab") -- 2 cells or less: no ..
  eq(layout.fit("abc", 1), "a")
end

T["truncation: Hangul 2-cell width and padding at the boundary"] = function()
  eq(vim.fn.strdisplaywidth(layout.fit("한글한글", 7)), 7)
  eq(layout.fit("한글한글", 7), "한글.. ") -- two 2-cell characters + .. = 6, the remaining 1 cell is a space
  eq(layout.fit("한글", 4), "한글")
  eq(layout.fit("한글", 6), "한글  ")
  -- Tabs expand to tabstop spaces from the start (so width doesn't depend on the column they land in)
  eq(layout.fit("1.\t한글\tx", 20), "1.      한글    x   ")
  eq(layout.fit("1.\t한글 긴 문장", 12), "1.      한..")
  for w = 1, 12 do
    eq(vim.fn.strdisplaywidth(layout.fit("뮌가 이슈 Plan", w)), w)
  end
end

T["truncation based on the combined span width"] = function()
  local widths = { 8, 8, 8 }
  eq(layout.span_width(widths, 1, 1), 8)
  eq(layout.span_width(widths, 1, 2), 17) -- includes the separator position in between
  eq(layout.span_width(widths, 1, 3), 26)
  -- 2-day span: " " + truncate within width 16
  local text = layout.fit("출장 준비 자료 정리 목록", layout.span_width(widths, 1, 2) - 1)
  eq(vim.fn.strdisplaywidth(text), 16)
  eq(text, "출장 준비 자료..")
end

T["round_corners option: only the corners become rounded characters"] = function()
  local config = require("calendric.config")
  config.options.round_corners = false
  eq(layout.corner("┌"), "┌")
  config.options.round_corners = true
  eq({ layout.corner("┌"), layout.corner("┐"), layout.corner("└"), layout.corner("┘"), layout.corner("┬") }, { "╭", "╮", "╰", "╯", "┬" })
  config.options.round_corners = false
end

T["border_fade: CalendricBorder fades toward the background according to the ratio"] = function()
  local config = require("calendric.config")
  local hl = require("calendric.highlight")
  vim.api.nvim_set_hl(0, "Normal", { fg = 0xffffff, bg = 0x000000 })
  vim.api.nvim_set_hl(0, "FloatBorder", { fg = 0xffffff })
  local function border()
    vim.api.nvim_set_hl(0, "CalendricBorder", {})
    hl.setup()
    return vim.api.nvim_get_hl(0, { name = "CalendricBorder", link = false }).fg
  end
  config.options.border_fade = 0
  eq(border(), 0xffffff)
  config.options.border_fade = 0.5
  eq(border(), 0x808080)
  config.options.border_fade = 1
  eq(border(), 0x000000)
  config.options.border_fade = 0.5
end

return T
