-- Display settings remembered across openings and Neovim restarts: <storage dir>/view.json
-- { view = "month"|"week"|"day", panel = bool, hide_weekend_override = bool }
local M = {}

local function path()
  return vim.fs.joinpath(require("calendric.config").storage_dir(), "view.json")
end

--- Saved settings. Missing or invalid fields are nil (the file missing or unreadable gives {})
function M.load()
  local f = io.open(path(), "rb")
  if not f then
    return {}
  end
  local ok, st = pcall(vim.json.decode, f:read("*a"))
  f:close()
  if not (ok and type(st) == "table") then
    return {}
  end
  local out = {}
  if st.view == "month" or st.view == "week" or st.view == "day" then
    out.view = st.view
  end
  if type(st.panel) == "boolean" then
    out.panel = st.panel
  end
  -- Older files saved the configured default and explicit toggles under the same key.
  if type(st.hide_weekend_override) == "boolean" then
    out.hide_weekend = st.hide_weekend_override
  end
  return out
end

--- Save the session's current settings (write failures are ignored)
function M.save(s)
  local p = path()
  pcall(vim.fn.mkdir, vim.fs.dirname(p), "p")
  local f = io.open(p, "wb")
  if not f then
    return
  end
  f:write(vim.json.encode({
    view = s.saved_view or s.view, -- saved_view: the view before an automatic switch to the day view
    panel = s.panel_on == true,
    hide_weekend_override = s.hide_weekend_override,
  }))
  f:close()
end

return M
