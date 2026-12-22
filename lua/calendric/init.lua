local M = {}

M.session = nil

-- Redefine the highlight groups and redraw an open calendar, which recreates the groups derived from event colors
local function update_highlights()
  require("calendric.highlight").setup()
  if M.session then
    require("calendric.render").draw(M.session)
  end
end

function M.setup(opts)
  require("calendric.config").setup(opts)
  require("calendric.highlight").setup()
  local group = vim.api.nvim_create_augroup("calendric_hl", { clear = true })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = update_highlights,
  })
  vim.api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = "background",
    callback = update_highlights,
  })
end

-- Keymap settings { action name = key | list of keys | false } -> { [lhs] = function }
local function resolve_keys(keymaps)
  local actions = require("calendric.actions")
  local lhss = {}
  for name, keys in pairs(keymaps) do
    if keys and actions[name] then
      for _, lhs in ipairs(type(keys) == "table" and keys or { keys }) do
        -- visual_nop only blocks keys not assigned to another action
        lhss[lhs] = name == "visual_nop" and lhss[lhs] or actions[name]
      end
    end
  end
  return lhss
end

-- <LeftRelease> in the calendar. A press in another window is not seen by the buffer-local click mapping: Neovim moves the
-- focus here (WinEnter records s.entered) and only the release arrives. Click then, unless the mouse was dragged in between
local function click_release(s)
  vim.cmd.normal({ vim.keycode("<LeftRelease>"), bang = true })
  local e, pos = s.entered, vim.fn.getmousepos()
  s.entered = nil
  if e and pos.winid == s.win and pos.screenrow == e.pos.screenrow and pos.screencol == e.pos.screencol then
    vim.fn.winrestview(e.view) -- the native press may have scrolled ('scrolloff')
    require("calendric.actions").click()
  end
end

--- Set the calendar buffer keymaps. In visual mode (s.vis) visual_keymaps are layered on top and the original keymaps are restored afterwards
function M.set_keymaps(s)
  if not vim.api.nvim_buf_is_valid(s.buf) then
    return -- the calendar was closed
  end
  local o = require("calendric.config").options
  local visual = resolve_keys(o.visual_keymaps)
  for lhs in pairs(visual) do
    pcall(vim.keymap.del, "n", lhs, { buffer = s.buf })
  end
  local lhss = resolve_keys(o.keymaps)
  local click = require("calendric.actions").click
  for lhs, fn in pairs(lhss) do
    -- Keys that are a prefix of another mapping (e.g. `d` and `dd`) do not use nowait (they run after timeoutlen)
    local prefix = false
    for other in pairs(lhss) do
      prefix = prefix or (other ~= lhs and vim.startswith(other, lhs))
    end
    local name = lhs:lower()
    if name == "<leftmouse>" and fn == click and not lhss["<LeftRelease>"] then
      vim.keymap.set("n", "<LeftRelease>", function()
        click_release(s)
      end, { buffer = s.buf, silent = true })
    end
    if name:match("^<.*mouse>$") or name:match("^<scrollwheel.*>$") then
      local action, key = fn, vim.keycode(lhs)
      fn = function()
        if vim.fn.getmousepos().winid == s.win then
          s.entered = nil
          action()
        else
          vim.api.nvim_feedkeys(key, "in", false)
        end
      end
    end
    vim.keymap.set("n", lhs, fn, { buffer = s.buf, nowait = not prefix, silent = true })
  end
  for lhs, fn in pairs(s.vis and visual or {}) do
    vim.keymap.set("n", lhs, fn, { buffer = s.buf, nowait = true, silent = true })
  end
end

--- Open the calendar (current window, month view, today). opts: { win = window to show it in, state = { view, date, slot } to restore }
function M.open(opts)
  opts = opts or {}
  local cur = M.session
  if cur and vim.api.nvim_buf_is_valid(cur.buf) then
    -- Only one calendar can be open: jump to the existing window and warn
    if vim.api.nvim_win_is_valid(cur.win) and vim.api.nvim_win_get_buf(cur.win) == cur.buf then
      vim.api.nvim_set_current_win(cur.win)
    end
    return vim.notify("calendric: already open (only one calendar buffer is allowed)", vim.log.levels.WARN)
  end
  local config = require("calendric.config")
  local highlight = require("calendric.highlight")
  local tz = require("calendric.tz")
  highlight.setup()
  local store = require("calendric.storage").new()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "calendric"
  vim.api.nvim_buf_set_name(buf, "calendric://month")
  local win = opts.win or vim.api.nvim_get_current_win()
  local prev_buf = vim.api.nvim_win_get_buf(win)
  local shown, msg = pcall(vim.api.nvim_win_set_buf, win, buf)
  if not shown then -- modified buffer with 'nohidden' (E37), 'winfixbuf' (E1513)
    vim.api.nvim_buf_delete(buf, { force = true })
    msg = msg:gsub("^Vim:", ""):gsub(" %(add ! to override%)", "")
    return vim.notify("calendric: cannot open in this window: " .. msg, vim.log.levels.ERROR)
  end
  -- Local values only ([0], like :setlocal), so other buffers shown in this window later keep the user's settings
  for _, o in ipairs({ "number", "relativenumber", "wrap", "list", "cursorline", "cursorcolumn", "spell" }) do
    vim.wo[win][0][o] = false
  end
  vim.wo[win][0].signcolumn = "no"
  vim.wo[win][0].colorcolumn = ""
  local s = {
    buf = buf,
    win = win,
    prev_buf = prev_buf,
    store = store,
    cursor = require("calendric.cursor").new(),
    view = config.options.default_view,
    loaded = {},
  }
  local saved = require("calendric.viewstate").load()
  s.view = saved.view or s.view
  s.panel_on = saved.panel
  if saved.hide_weekend ~= nil then
    s.hide_weekend_override = saved.hide_weekend
    config.options.hide_weekend = saved.hide_weekend
  end
  local st = opts.state
  if st then
    s.view = st.view
    s.cursor.date, s.cursor.slot = st.date, st.slot
  end
  -- The restored/initial date may be a weekend while weekends are hidden: move it to a visible day
  require("calendric.cursor").snap(s.cursor, { hide_weekend = config.options.hide_weekend, view = s.view })
  s.model = require("calendric.model").new({
    display_tz = tz.local_zone(),
    holiday_calendars = config.options.holiday_calendars,
    visible = function(ev)
      return store:is_visible(ev.calendar)
    end,
  })
  M.session = s
  store.on_change = function(cal, year)
    require("calendric.render").on_store_change(s, cal, year)
  end
  store.on_lock_wait = function() -- writes wait synchronously for lock release, so show that we are waiting first
    vim.notify("calendric: waiting for sync lock...")
    vim.cmd.redraw()
  end
  s.watch = require("calendric.storage.watch").start(store)

  M.set_keymaps(s)

  local group = vim.api.nvim_create_augroup("calendric_buf_" .. buf, { clear = true })
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, { group = group, buffer = buf, callback = highlight.hide_cursor })
  -- Keep external settings (turning cursorline on at InsertLeave/WinEnter) from re-enabling cursorline in the calendar window
  vim.api.nvim_create_autocmd({ "InsertLeave", "WinEnter", "BufEnter" }, {
    group = group,
    buffer = buf,
    callback = function()
      vim.wo[0][0].cursorline = false
    end,
  })
  vim.api.nvim_create_autocmd("WinEnter", { -- possibly by a mouse press (click_release)
    group = group,
    buffer = buf,
    callback = function()
      s.entered = { pos = vim.fn.getmousepos(), view = vim.fn.winsaveview() }
    end,
  })
  -- If the same buffer is opened in a second window via :split / :vsplit etc., close the new window
  vim.api.nvim_create_autocmd({ "BufWinEnter", "WinNew" }, {
    group = group,
    callback = function()
      if not vim.api.nvim_buf_is_valid(buf) then
        return true
      end
      local wins = vim.fn.win_findbuf(buf)
      if #wins < 2 then
        return
      end
      local extra = vim.api.nvim_get_current_win()
      if extra == s.win then
        extra = vim.tbl_filter(function(w)
          return w ~= s.win
        end, wins)[1]
      end
      vim.schedule(function()
        if not (vim.api.nvim_win_is_valid(extra) and vim.api.nvim_win_get_buf(extra) == buf and extra ~= s.win) then
          return
        end
        pcall(vim.api.nvim_win_close, extra, true)
        vim.notify("calendric: only one calendar window is allowed", vim.log.levels.WARN)
      end)
    end,
  })
  vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter" }, {
    group = group,
    callback = function()
      if not vim.api.nvim_buf_is_valid(buf) then
        return true -- remove the autocmd after the session ends
      end
      s.watch:check_all()
    end,
  })
  vim.api.nvim_create_autocmd("FocusGained", {
    group = group,
    callback = function()
      require("calendric.actions").redetect_timezone()
    end,
  })
  -- Redraw when search highlighting is turned off with `:nohlsearch` (the command runs after CmdlineLeave, hence schedule)
  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = group,
    callback = function()
      vim.schedule(function()
        if s.hl_on and vim.v.hlsearch == 0 and vim.api.nvim_buf_is_valid(buf) then
          require("calendric.render").draw(s)
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "BufWipeout" }, { group = group, buffer = buf, callback = highlight.restore_cursor })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      require("calendric.render").detach(s)
      if M.session == s then
        M.session = nil
      end
    end,
  })
  -- :edit clears the nofile buffer contents, so redraw
  vim.api.nvim_create_autocmd("BufReadCmd", {
    group = group,
    buffer = buf,
    callback = function()
      require("calendric.render").draw(s)
    end,
  })
  require("calendric.render").attach(s, group)
  highlight.hide_cursor()
  local ok, err = pcall(require("calendric.render").draw, s)
  if not ok then
    M.close() -- wiping the buffer detaches the session, so the next :Calendric is not blocked by "already open"
    error(err, 0)
  end
  require("calendric.holidays").auto()
end

--- Session saving: state lives in vim.g.Calendric_state (JSON) so it is saved via 'sessionoptions' globals,
--- and the calendar window is saved as an empty buffer with `file calendric://month` ('sessionoptions' blank).
--- Validate and return the saved state. nil if invalid
local function decode_state(raw)
  local ok, st = pcall(vim.json.decode, type(raw) == "string" and raw or "")
  if not (ok and type(st) == "table") then
    return nil
  end
  local date = require("calendric.date")
  if not (st.view == "month" or st.view == "week" or st.view == "day") or type(st.date) ~= "string" or not date.parse_iso(st.date) then
    return nil
  end
  return { view = st.view, date = st.date, slot = type(st.slot) == "number" and st.slot or nil }
end

--- After loading a session: turn the restored empty `calendric://month` buffer into the calendar (SessionLoadPost)
function M.restore_session()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b) == "calendric://month" and vim.bo[b].buftype == "" then
      local win = vim.fn.win_findbuf(b)[1]
      local cur = M.session
      if win and not (cur and vim.api.nvim_buf_is_valid(cur.buf)) then
        vim.api.nvim_buf_set_name(b, "") -- avoid name collisions
        M.open({ win = win, state = decode_state(vim.g.Calendric_state) })
      end
      pcall(vim.api.nvim_buf_delete, b, { force = true })
    end
  end
end

-- :Calendric subcommands. Value: function(arg). Commands that need a session open one first if none exists.
local function with_session(fn)
  return function(arg)
    if not M.session then
      M.open()
    end
    if M.session then -- nil if the calendar could not be opened
      fn(arg)
    end
  end
end
local function action(name)
  return function(arg)
    require("calendric.actions")[name](arg)
  end
end
M.commands = {
  ["goto"] = with_session(action("goto_date")),
  add = with_session(action("quick_add")),
  weekend = with_session(action("toggle_weekend")),
  calendars = with_session(action("calendars")),
  view = with_session(action("view")),
  search = with_session(action("search_quickfix")),
  reload = with_session(action("reload")),
  timezone = with_session(action("timezone")),
  holidays = function()
    require("calendric.holidays").fetch()
  end,
  --- Color mode: light | dark | auto (vim 'background'); with no argument, toggle light/dark
  theme = function(arg)
    local highlight = require("calendric.highlight")
    if arg == "" then
      arg = highlight.mode() == "dark" and "light" or "dark"
    end
    if arg ~= "light" and arg ~= "dark" and arg ~= "auto" then
      return vim.notify("calendric: theme must be light, dark or auto", vim.log.levels.ERROR)
    end
    require("calendric.config").options.theme = arg ~= "auto" and arg or nil
    update_highlights()
  end,
}

function M.command(args)
  if args == "" then
    return M.open()
  end
  local sub, arg = args:match("^(%S+)%s*(.-)%s*$")
  local fn = M.commands[sub]
  if not fn then
    return vim.notify("calendric: unknown subcommand: " .. sub, vim.log.levels.ERROR)
  end
  fn(arg)
end

function M.complete(lead, line)
  if line:match("^%S+%s+view%s+%S*$") then
    return vim.tbl_filter(function(n)
      return vim.startswith(n, lead)
    end, { "month", "week", "day" })
  end
  if line:match("^%S+%s+theme%s+%S*$") then
    return vim.tbl_filter(function(n)
      return vim.startswith(n, lead)
    end, { "light", "dark", "auto" })
  end
  if line:match("^%S+%s+timezone%s+%S*$") then
    return vim.tbl_filter(function(n)
      return vim.startswith(n, lead)
    end, require("calendric.tz").names())
  end
  if line:match("^%S+%s+%S*$") then
    return vim.tbl_filter(function(n)
      return vim.startswith(n, lead)
    end, vim.tbl_keys(M.commands))
  end
  return {}
end

-- Buffer to show in the calendar window after closing: the one it showed before, the alternate buffer, or an empty one
local function buffer_after(s)
  local alt = vim.api.nvim_win_call(s.win, function()
    return vim.fn.bufnr("#")
  end)
  for _, b in ipairs({ s.prev_buf, alt }) do
    if b ~= s.buf and vim.api.nvim_buf_is_valid(b) and (vim.bo[b].buflisted or vim.api.nvim_buf_is_loaded(b)) then
      return b
    end
  end
  return vim.api.nvim_create_buf(true, false)
end

--- Close the calendar. Its window stays, showing the previous buffer
function M.close()
  local s = M.session
  M.session = nil
  if not s then
    return
  end
  if vim.api.nvim_win_is_valid(s.win) and vim.api.nvim_win_get_buf(s.win) == s.buf and not vim.wo[s.win].winfixbuf then
    pcall(vim.api.nvim_win_set_buf, s.win, buffer_after(s)) -- wipes the calendar ('bufhidden')
  end
  if vim.api.nvim_buf_is_valid(s.buf) then
    vim.api.nvim_buf_delete(s.buf, { force = true })
  end
end

return M
