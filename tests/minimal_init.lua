-- Minimal init for tests: adds the plugin and mini.nvim to runtimepath.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
vim.opt.runtimepath:prepend(root)
vim.opt.runtimepath:prepend(root .. "/tests/deps/mini.nvim")
package.path = root .. "/tests/?.lua;" .. package.path
vim.opt.swapfile = false
vim.opt.shadafile = "NONE"

require("mini.test").setup({
  collect = {
    find_files = function()
      local files = vim.fn.globpath(root .. "/tests", "test_*.lua", true, true)
      vim.list_extend(files, vim.fn.globpath(root .. "/tests/bench", "bench_*.lua", true, true))
      return files
    end,
  },
})
