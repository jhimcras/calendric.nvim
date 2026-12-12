# calendric.nvim

A calendar-based schedule management plugin for Neovim.

Month / week / day views, a virtual cursor you move with `hjkl`, multi-day
events, full RRULE recurrence, time zones, Vim-style operators and visual
mode, and plain JSON file storage that external tools can read and write.

## Features

- **Views** — month, week and day views with a virtual cursor (`hjkl`, `gg`,
  `G`, `]m`, `[y`, …) and a detail panel
- **Events** — create, edit and delete events in a buffer-based editor;
  multi-day spans, all-day and timed events, per-event and per-calendar colors
- **Vim motions** — operators (`d`, `c`, `y` + motion), visual / linewise /
  blockwise selection (`v`, `V`, `<C-v>`), paste (`p`), undo / redo (`u`,
  `<C-r>`)
- **Search** — `/` `?` `n` `N` across titles, locations, descriptions and
  tags, plus a quickfix list via `:Calendric search`
- **Recurring events** — full RFC 5545 RRULE support (`BYDAY`, `BYSETPOS`,
  `BYWEEKNO`, …), with "this / following / all occurrences" editing
- **Time zones** — IANA time zones with bundled tzdata, DST-correct
  recurrence, and extra time zone columns in the week/day views
- **Multiple calendars** — one directory per calendar, visibility toggling,
  read-only calendars for external sync
- **Public holidays** — fetched from the [Nager.Date](https://date.nager.at) API
- **File-based storage** — documented JSON format and lock convention,
  automatic detection of external changes
- **Mouse support**, session support (`:mksession`), light / dark themes
- No external dependencies — pure Lua

## Requirements

- Neovim **0.10+**
- `curl` (only for `:Calendric holidays`; Windows falls back to PowerShell)

## Installation

[lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "jhimcras/calendric.nvim",
  cmd = "Calendric",
  opts = {},
}
```

[packer.nvim](https://github.com/wbthomason/packer.nvim):

```lua
use({
  "jhimcras/calendric.nvim",
  config = function()
    require("calendric").setup()
  end,
})
```

Calling `setup()` is optional; defaults are used if it is omitted.

## Quick start

```vim
:Calendric                         " open the month view at today
:Calendric add 11-02 13:00-14:00 Meeting
:Calendric add 2026-11-02..05 Trip " all-day, multi-day event
:Calendric goto next friday
:Calendric view week
```

Inside the calendar: `a` adds an event, `i` / `<CR>` edits it, `x` deletes it,
`T` checks/unchecks a TODO event (`todo: open` in the editor), `K` shows details, `gm` / `gw` / `gd` switch views, `t` jumps to today and
`gq` closes.

## Configuration

Some commonly used options (see `:help calendric-config` for all of them):

```lua
require("calendric").setup({
  storage = { dir = nil },     -- nil = ~/.calendric (Windows: %LOCALAPPDATA%\.calendric)
  calendars = {
    default = { name = "Personal", color = "blue" },
    work = { name = "Work", color = "red" },
  },
  default_calendar = "default",
  timezone = nil,              -- nil = auto-detect the OS local time zone
  extra_timezones = {},        -- e.g. { "UTC", "America/Los_Angeles" }
  week_start = 1,              -- 1 = Monday, 0 = Sunday
  hide_weekend = false,
  default_view = "month",
  day_start = 7, day_end = 20, -- visible time range of the week/day views
  theme = nil,                 -- nil = follow 'background' | "light" | "dark"
  holidays = {},               -- see :help calendric-holidays
  keymaps = {},                -- see :help calendric-keymaps
})
```

Keymaps can be remapped or disabled:

```lua
require("calendric").setup({
  keymaps = {
    new = { "a", "o" },
    delete = false,
    next_month = "J",
  },
})
```

## Commands

| Command | Description |
| --- | --- |
| `:Calendric` | Open the calendar |
| `:Calendric goto {date}` | Go to a date (`2026-11-02`, `11-02`, `+3d`, `-1w`, `next friday`, …) |
| `:Calendric view {month\|week\|day}` | Switch views |
| `:Calendric add {spec}` | Quick-add an event: `{date}[..{end}] [HH:MM[-HH:MM]] {title}` |
| `:Calendric search {pattern}` | Search events into the quickfix list |
| `:Calendric weekend` | Toggle weekend display |
| `:Calendric calendars` | Toggle calendar visibility |
| `:Calendric reload` | Re-read the storage |
| `:Calendric holidays` | Fetch public holidays |
| `:Calendric theme [{light\|dark\|auto}]` | Switch the color mode |

## Storage

Events are stored as JSON files, one directory per calendar and one file per
year:

```
~/.calendric/
  default/
    2026.json
    recurring.json
  work/
    2026.json
    recurring.json
```

The file format and lock convention are public, so external tools (e.g. a
Google Calendar sync script) can modify the files directly. Changes made
outside Neovim are picked up automatically. See `:help calendric-format`.

## Documentation

Full documentation is available in Neovim:

```vim
:help calendric
```

## Development

Tests use [mini.test](https://github.com/echasnovski/mini.nvim):

```sh
make test
```
