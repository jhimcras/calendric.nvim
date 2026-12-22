# calendric.nvim Specification

A calendar-based schedule manager for Neovim.

- Status: finalized 2026-11-24, updated 2026-12-11 (§6.8 iCalendar compatibility)
- Target: Neovim 0.10+ (uses `vim.uv`, `nvim_buf_set_extmark`, `vim.fs`); Linux / Windows / macOS
- Language: Lua only (no external dependencies)

---

## 1. Goals / Non-goals

### Goals
- Month / week / day views and switching between them
- Move between dates with a virtual cursor (`hjkl`)
- Show events spanning several days as one continuous highlight
- Event CRUD, search, jump to a given date
- Customizable keymaps
- Detect external changes to the storage files and synchronize through lock files
- Responsive rendering that follows the window size; fast rendering

### Non-goals (implemented separately)
- Integration with external schedulers such as Google Calendar / CalDAV
  - The file format and lock protocol are public so that an external integration tool can edit the storage files directly (§6).
  - iCalendar (`.ics`) import/export is a future goal, and every feature is designed with iCalendar compatibility in mind (§6.8).

---

## 2. Terms

| Term | Meaning |
|---|---|
| Cell | A rectangular area representing one day |
| Week row | A group of cells representing one week |
| Lane | One line inside a cell occupied by one event |
| Virtual cursor | A cursor that marks the selected date with a highlight instead of the real cursor |
| Span | An event whose start and end dates are two or more days apart |

---

## 3. Screens / Views

### 3.1 Common
- Rendered into a dedicated buffer (`buftype=nofile`, `filetype=calendric`, `modifiable=false`).
  - It opens in the current window. If that window cannot show it (a modified buffer with `nohidden`, `winfixbuf`), a one-line message is shown and nothing is opened.
  - Window options that would disturb the grid (`number`, `relativenumber`, `wrap`, `list`, `cursorline`, `cursorcolumn`, `colorcolumn`, `spell`, `signcolumn`) are turned off with window-local values for the calendar only.
  - Closing the calendar (`close`) keeps its window and shows the previous buffer again, or else the alternate buffer or an empty one. An edit window left open can still be saved.
- The real cursor is hidden.
  - A transparent highlight (`CalendricHiddenCursor`, `blend=100`) is applied to `guicursor` when entering the buffer and restored on leaving.
  - Terminals where hiding does not work get no special handling. The real cursor sits on the date number of the cell.
- The weekday range is configurable: Mon–Sun (7 days) / Sun–Sat (7 days). Default is 7 days; the first weekday is configurable.
- **Hide weekend** (`hide_weekend = true`, default `false`): the month and week views do not show the Saturday and Sunday columns (Mon–Fri, 5 columns). It does not apply to the day view.
  - Cell width is recomputed for 5 columns and becomes wider.
  - The virtual cursor skips weekends (`l`: Fri → next Mon, `h`: Mon → previous Fri). `$` (week end) goes to Friday.
  - A span that crosses a weekend (e.g. Fri–Mon) shows `▸` at the end of Friday and `◂` + repeated title on the next Monday.
  - Events that exist only on a weekend are not shown in the month/week views. Instead, `+Nwk` (`CalendricWeekend`) is shown next to the Friday date number (in the week view, in the column title, shortened to `+N` or `+` when the column is narrow); they remain reachable through the day view, search, and `:Calendric goto`.
  - If `:Calendric goto` or a search result lands on a weekend, the view switches to the day view to show it. This automatic switch is not remembered: reopening the calendar shows the view chosen before it.
  - `:Calendric weekend` or the key `gw` (`toggle_weekend`) toggles it immediately.

### 3.2 Month view

```
┌────────┬────────┬────────┬────────┬────────┬────────┬────────┐
│ Mon    │ Tue    │ Wed    │ Thu    │ Fri    │ Sat    │ Sun    │
├────────┴────────┴────────┴────────┴────────┴────────┴────────┤
│ November 2026                                                │
├────────┬────────┬────────┬────────┬────────┬────────┬────────┤
│ 26     │ 27     │ 28     │ 29     │ 30     │ 31     │ 1      │
│        │        │        │        │        │        │ Hike   │
│        │        │        │        │        │        │        │
├────────┼────────┼────────┼────────┼────────┼────────┼────────┤
│ 2      │ 3      │ 4      │ 5      │ 6      │ 7      │ 8      │
│ IMPJ-2732 Munich issue            │ 13:00  │        │ Work..▸│
│        │        │ ↻Week..│        │ +2     │        │        │
├────────┼────────┼────────┼────────┼────────┼────────┼────────┤
│ 9      │ 10     │ 11     │ 12     │ 13     │ 14     │ 15     │
│ ◂Workshop Day   │ ↻Week..│        │        │        │        │
│        │        │        │        │        │        │        │
├────────┴────────┴────────┴────────┴────────┴────────┴────────┤
│   ⋮                                                          │
├────────┬────────┬────────┬────────┬────────┬────────┬────────┤
│ 23     │[24    ]│ 25     │ 26     │ 27     │ 28     │ 29     │
│        │ Trip prep note..│ Due    │        │ Busan trip      │
│        │        │ ↻Week..│        │        │        │        │
├────────┴────────┴────────┴────────┴────────┴────────┴────────┤
│ December                                                     │
├────────┬────────┬────────┬────────┬────────┬────────┬────────┤
│ 30     │ 1      │ 2      │ 3      │ 4      │ 5      │ 6      │
│ Annual leave             │        │        │        │        │
│        │        │ ↻Week..│        │        │        │        │
└────────┴────────┴────────┴────────┴────────┴────────┴────────┘
```

Notes on the example (`⋮` abbreviates the example; the real view shows every week continuously):
- Default 7 days (Monday start), cell width 8, cell height 3 (date + 2 lanes).
- `26`–`31` (October) and `30` (November): dates of another month, dimmed with `CalendricOtherMonth`.
- `IMPJ-2732 Munich issue`: a Nov 2–5 span. The `│` between cells is removed and a background highlight is applied.
- `Work..▸` / `◂Workshop Day`: a Nov 8–10 span that crosses a week boundary. The earlier week ends with `▸`; the next week starts with `◂` and repeats the title.
- `13:00` / `+2`: three events on Nov 6. Timed events show the time first; lanes beyond the cell height collapse into `+N`.
- `↻Week..`: a weekly recurring event (RRULE) on Wednesdays, truncated with `..`.
- `Trip prep note..`: truncated because the title exceeds the combined width (17) of its 2-day span.
- `[24    ]`: the virtual cursor (today, `CalendricCursor` + `CalendricToday`).
- `December`: when the year is unchanged only the month name is shown; when the year changes, or for the first separator row on screen, the year is included, as in `November 2026`.
- `Annual leave`: a Nov 30 – Dec 2 span; a span that crosses a month boundary is drawn continuously in the same row.
- The event background color is chosen as event `color` > calendar color (§6.7).

- **Weekday header**: pinned at the top of the buffer, implemented with `winbar` or a separate 1–2 line float so it stays visible while scrolling.
- **Month separator row**: a row with the month name (`November`) is inserted before the week in which the month changes. Separator rows where the year changes, and the topmost separator row on screen, include the year (`January 2027`).
  - If a week straddles two months, it is placed below the new month's separator row and the previous month's dates are dimmed (`CalendricOtherMonth`).
- **Continuous scrolling**: all months connect seamlessly up and down (§7 virtual scrolling).
- **Cell content**
  - Row 1: the date number (today uses `CalendricToday`).
  - Row 2 onwards: event lanes. If events exceed the cell height, the last lane shows `+N`.
- **Span events**: the vertical separators (`│`) between the cells from the start date to the end date are replaced by spaces, the title is drawn continuously like a single bar, and a background highlight is applied.
  - When the week changes, drawing continues in the next row. The first cell of a continuation row starts with `◂` to show the event continues from the previous week, followed by the repeated title (e.g. `◂IMPJ-2732 Mun..`). The `◂` takes 1 column in the truncation width.
    - A row that continues into the next week ends with `▸` in its last cell (e.g. `IMPJ-2732 Munich ..▸`). The `▸` takes 1 column in the truncation width.
    - With `span_continuation = "arrow"`, only `◂` is shown.
  - Lane assignment: within a week, spans are assigned greedily so they never share a lane (ascending start date, then descending length). Spans take upper lanes before single-day events.
- **Timed events**: a single-day event with a time shows the time (`13:00`) first, and the title if space remains.
- **Text truncation**: event text is shown on one lane (one line) and never wraps. If it exceeds the allotted width (the cell width for a single-day event; the combined width of the cells it continues across in that week for a span), the end is truncated with `..`.
  - Example: `IMPJ-2732` → `IMPJ..` at cell width 6.
  - Display width follows `vim.fn.strdisplaywidth` (CJK characters take 2 columns). If a wide character straddles the boundary and 1 column remains, it is padded with a space.

### 3.3 Week view

Example (`extra_timezones = { "UTC" }`, `░` = event background highlight, `[      ]` = virtual cursor):
```
┌─────┬─────┬────────┬────────┬────────┬────────┬────────┬────────┬────────┐
│ KST │ UTC │ Mon 2  │ Tue 3  │ Wed 4  │ Thu 5  │ Fri 6  │ Sat 7  │ Sun 8  │
├─────┴─────┼────────┼────────┼────────┼────────┼────────┼────────┼────────┤
│ All-day   │ IMPJ-2732 Munich issue            │        │        │ Work..▸│
│           │        │ Leave  │        │        │        │        │        │
├─────┬─────┼────────┼────────┼────────┼────────┼────────┼────────┼────────┤
│09:00│00:00│        │        │        │        │        │        │        │
│10:00│01:00│        │        │ ↻Week..│        │        │        │        │
│11:00│02:00│[      ]│        │ ░░░░░░ │        │        │        │        │
│12:00│03:00│        │        │        │        │        │        │        │
│13:00│04:00│        │        │        │        │ Review │        │        │
│14:00│05:00│        │        │        │        │ ░░░░░░ │        │        │
│15:00│06:00│        │        │        │        │        │        │        │
└─────┴─────┴────────┴────────┴────────┴────────┴────────┴────────┴────────┘
```

- Columns are weekdays and rows are time slots (default 1 hour, `slot_minutes`). The time ruler on the left shows the local time zone plus the `extra_timezones` columns (§5.2).
- The **all-day area** at the top holds all-day and span events. It follows the month view's lane assignment, `..` truncation, and `◂`/`▸` continuation rules.
- Timed events: the title is shown in the start slot and the background is highlighted through the end slot. A time that does not align with a slot boundary highlights every slot it touches.
- If events overlap in the same weekday and slot, only the first event's title is shown, followed by `(+N)`. `<Tab>` cycles through them on that slot.
- Visible time range: default `day_start = 8`, `day_end = 20`. If events fall outside the range, it expands in that direction; if it exceeds the vertical space, the view scrolls vertically.
- The current time slot is highlighted on the ruler with `CalendricNow`.
- `j/k`: move between time slots; `h/l`: move between weekdays (previous/next week at the week boundary); the all-day area sits above the first slot.

### 3.4 Day view

Example (Nov 4, recurring event "Weekly sync" selected):
```
┌───────────────────────────────────────────────────────────────────┐
│ 2026-11-04 Wed                                         KST +09:00 │
├─────┬─────┬────────────────────────┬──────────────────────────────┤
│ KST │ UTC │ Events                 │ Details                      │
├─────┴─────┼────────────────────────┼──────────────────────────────┤
│ All-day   │ ◂IMPJ-2732 Munich..▸   │ Weekly sync ↻                │
├─────┬─────┼────────────────────────┤ 10:00-11:30 KST              │
│09:00│00:00│                        │ 01:00-02:30 UTC              │
│10:00│01:00│ ↻Weekly sync           │ Calendar: Work               │
│11:00│02:00│ ░░░░░░░░░░░░░░░░░░░░░  │ Repeats: every Wednesday     │
│12:00│03:00│                        │ tags: work                   │
│13:00│04:00│ Review (+1)            │ ──────────                   │
│14:00│05:00│                        │ Regular weekly meeting       │
│15:00│06:00│                        │ - Share progress             │
└─────┴─────┴────────────────────────┴──────────────────────────────┘
```

- Left: the time ruler (local + `extra_timezones`) and the day's timeline. All-day, span, and overlap display are the same as in the week view.
- Right, the **detail panel**: the selected event's title, time (local + extra time zones, plus the original time if its `tz` differs), calendar, recurrence rule (human readable), tags, and description. With no selection, it lists the day's events.
- If the window is narrow (setting `day_detail_min_width`, default 30), the detail panel is hidden and `K` shows it in a float.
- `j/k`: move between time slots; `<Tab>`/`<S-Tab>`: select the day's events in order; `h/l`: previous/next day.

### 3.5 Switching views
- Keys (default `m`/`w`/`d`) or `:Calendric view {month|week|day}`.
- The virtual cursor's date is kept across a switch.

---

## 4. Interaction

### 4.1 Virtual cursor
- State: `{ date = "YYYY-MM-DD", slot = nil|minutes, event_idx = nil|n }`
- Shown with a single extmark (`CalendricCursor` highlight); moving only updates its position, so no full re-render happens.
- If the cursor leaves the screen, the viewport moves through virtual scrolling.
- A mouse click moves the cursor to the clicked cell, also when another window had the focus. Entering the calendar window by keyboard does not move it.

### 4.2 Default keymaps (all can be redefined)

| Action | Default key | action name |
|---|---|---|
| Move left / down / up / right | `h` `j` `k` `l` | `left` `down` `up` `right` |
| Week start / week end | `0` (`^`) / `$` | `week_start` `week_end` |
| Next / previous month | `]m` / `[m` (`<C-d>`/`<C-u>` also possible) | `next_month` `prev_month` |
| Next / previous year | `]y` / `[y` | `next_year` `prev_year` |
| Today | `t` | `today` |
| New event | `a` (`o`) | `new` |
| Edit event | `e` (`<CR>`) | `edit` |
| Delete event | `dd` / `x` | `delete` |
| Move event (change date) | `D` + move + `<CR>` | `move` |
| Cycle selected event in a cell | `<Tab>` / `<S-Tab>` | `next_event` `prev_event` |
| Month / week / day view | `m` / `w` / `d` (`gd`) | `view_month` `view_week` `view_day` |
| Search | `/` `?` `n` `N` | (mirrors vim search, §4.4) |
| Event detail float | `K` | `detail` |
| Toggle weekend display | `gw` | `toggle_weekend` |
| Reload | `R` | `reload` |
| Close | `q` | `close` |
| Help | `g?` | `help` |

Configuration:
```lua
require("calendric").setup({
  keymaps = {
    new = { "a", "o" },
    delete = false,          -- disable
    next_month = "J",
  },
})
```
- Users can also map `require("calendric.actions").<name>()` directly.
- If two actions share a key (also in different notations such as `<c-r>` and `<C-r>`), a key set by the user wins over a default one; between two keys set by the user, the first action name in alphabetical order wins. `setup()` warns with both names. `keymaps` and `visual_keymaps` are checked separately, and `visual_nop` yields without a warning.

### 4.3 Editing events
- New / edit: edit in a float window's edit buffer (`filetype=calendric-edit`) in a YAML-like format; `:w` saves and `q` cancels.
  ```
  title: IMPJ-2732 Munich issue
  start: 2026-11-02
  end:   2026-11-05
  time:  13:00-14:00     # all-day when omitted
  location: 3F meeting room    # location (iCalendar LOCATION)
  color: red             # highlight group or palette name
  tags:  work, jira
  ---
  Description (free text)
  ```
- `tags` are comma-separated; a comma inside a tag is written `\,` and a backslash `\\` (the same as iCalendar TEXT escaping).
- `title`, `location`, and `calendar` values are read verbatim (` # ` is not treated as a comment). A value that contains a line break is shown folded onto one line.
- Whitespace around a typed `location` or tag is dropped, but a stored `location` or tag left unchanged in the edit buffer keeps its original whitespace. A description is shown split at any line break (`\r\n`, `\r`, `\n`), and one left unchanged keeps its original line breaks, even if it is only whitespace. A description edited to only whitespace is removed.
- Saving asks for confirmation (`Save` / `Cancel`; `Cancel` keeps the edit window open) when:
  - the `calendar` exists neither as a directory nor in the settings and would be created (the `default_calendar` never asks);
  - the event would be shown on no date because of `exdate` or `skip_weekend` (for a recurring event: within 10 years of its first occurrence). Weekends or calendars hidden only in the view do not count;
  - this edit set or changed the start date or `rrule`, and the start date is not an occurrence of the rule (§5.1). The first occurrence is shown.
- Quick add: `:Calendric add 2026-11-02..05 13:00 IMPJ-2732 Munich issue`. A time range may have spaces around the dash (`13:00 - 14:00 Lunch`); without a second time the dash belongs to the title.
- Delete: a confirmation prompt (can be turned off). If a cell has several events, the selected event (§4.2 `<Tab>`) or `vim.ui.select` decides.
- Undo: reverts the last N changes (`u`), limited to the session's memory.

### 4.4 Search
- In the calendar buffer, `/` and `?` perform an **event search**, not an ordinary buffer search.
  - `/` → command-line input (`vim.ui.input` or `getcmdline`-based) → matches title / location / description / tags with a Lua pattern or a vim regex (`vim.regex`, honoring `ignorecase`/`smartcase`).
  - Results are listed by date. `n`/`N` move the virtual cursor to the date of the next/previous matching event, including months not on screen. A count moves that many matches (`2n`), wrapping around like single steps.
  - Matching events are highlighted with `CalendricSearch`, cleared by `:nohlsearch`.
- `:Calendric search {pattern}` → also provided as a quickfix list.

### 4.5 Commands

| Command | Description |
|---|---|
| `:Calendric` | Open (month view, today, by default) |
| `:Calendric goto {date}` | Jump to a date: `2026-11-02`, `11-02`, `+3d`, `-1w`, `next friday`, etc. |
| `:Calendric view {month\|week\|day}` | Switch view |
| `:Calendric add {spec}` | Quick-add an event |
| `:Calendric search {pattern}` | Search → quickfix |
| `:Calendric weekend` | Toggle weekend display |
| `:Calendric reload` | Re-read storage |

- Subcommands have completion.

---

## 5. Data model

```lua
---@class calendric.Event
---@field id string        -- ULID/UUID, avoids collisions with external tools
---@field title string
---@field start string     -- "YYYY-MM-DD" or "YYYY-MM-DDTHH:MM"
---@field end string?      -- inclusive; same as start when omitted
---@field tz string?       -- IANA time zone ("Asia/Seoul"); floating (always in the display zone) when omitted
---@field all_day boolean
---@field color string?
---@field tags string[]?
---@field location string? -- location (iCalendar LOCATION, a single TEXT value)
---@field desc string?
---@field source string?   -- origin of an external integration (e.g. "google:abc123")
---@field updated string   -- ISO8601, used to resolve conflicts
```

- Time zone: the per-event `tz` field (§5.2).
- Whether an event is timed follows its `start`: one without a time is an all-day event even when `all_day` is false. A timed event whose `end` has no time ends at its start time on that date.
- Location (`location`): in every view the event bar appends it after the title as `title · location`, but only when the whole text fits in the width; otherwise it is omitted (the title is shown as before). In the week/day views, a timed event block two or more slots tall shows the location on its own line after the title (shortened with `..` if the width is short). Event details show a `Location:` line.

### 5.1 Recurring events
- **Full RRULE support** (RFC 5545 §3.3.10): `FREQ`, `INTERVAL`, `COUNT`, `UNTIL`, `BYDAY` (including ordinals such as `-1FR`), `BYMONTHDAY` (including negative values), `BYMONTH`, `BYYEARDAY`, `BYWEEKNO`, `BYSETPOS`, `WKST`. Sub-daily frequencies (`HOURLY`/`MINUTELY`/`SECONDLY`) are not supported given the nature of events.
- Additional fields:
  ```lua
  ---@field rrule string?      -- "FREQ=MONTHLY;BYDAY=-1FR"
  ---@field exdate string[]?   -- original start dates of excluded occurrences (exception list)
  ---@field recurrence_id string?  -- override event: original start date of the source occurrence
  ---@field parent string?     -- override event: id of the source recurring event
  ```
  - `start`/`end` describe the first occurrence, and every occurrence keeps the duration `end - start`. A `start` that does not match the rule is not an occurrence itself (unlike an RFC 5545 DTSTART); the edit buffer asks before saving one (§4.3).
- **Exception list**: "delete this occurrence only" → add the original start date to the source's `exdate`.
- **Changed occurrence**: "edit this occurrence only" → add it to the source's `exdate` and create a **separate ordinary event** carrying `parent`/`recurrence_id`, stored in the year file of the modified start date.
  - An override event is displayed, searched, and edited like any ordinary event. When the source is deleted, the user is asked whether to delete the linked overrides too. Overrides that are kept lose `parent`/`recurrence_id` and become standalone events (so they never point at an occurrence lacking a RECURRENCE-ID). If a later "all occurrences" edit removes the master (because all earlier occurrences were excluded), the earlier occurrences' overrides also become standalone events.
- Scope choice for edit/delete: `this occurrence only` / `this and all following` (set `UNTIL` on the source and split off a new recurring event) / `all occurrences`.
- The edit buffer gets an `rrule:` field (e.g. `rrule: FREQ=WEEKLY;BYDAY=MO,WE`). Aliases for quick entry: `daily`, `weekly`, `monthly`, `yearly`, `weekdays`.
- Recurring events show `↻` in the cell (configurable).
- In search, a recurring event matches as one source event, and `n`/`N` jump to the date of the next occurrence.

### 5.2 Time zones
- **Supported platforms**: Linux, Windows, macOS (the same code path must work on all). iOS is out of scope because it is not a Neovim environment.
- **Storage**: `start`/`end` of a timed event are stored as wall-clock time in `tz` (`2026-11-02T13:00`). Storing wall-clock time plus an IANA name, not UTC, keeps a recurring event at the same time after a daylight-saving change.
  - The default `tz` of a new event is the current OS local (or configured `timezone`) zone, also while `:Calendric timezone` displays another one. Times typed for a new event (quick add, edit buffer, visual add), or for an all-day event that becomes timed, mean the display zone and are converted to that `tz`, so the event appears at the typed time. The display zone is kept as `tz` only when:
    - the event has an `rrule` or `exdate` and the conversion would change its start date (the weekdays and dates in the rule refer to the start date), or
    - the time cannot be written in the local zone (a time around a daylight-saving transition).
  - A timed event without `tz` is floating (the same digits in whichever zone it is viewed). All-day events are always floating.
  - Values written by external tools with an offset notation such as `2026-11-02T04:00Z` or `+09:00` can also be read (when read without a `tz`, they are interpreted as UTC time).
- **Time zone data (tzdata)**:
  - The plugin bundles IANA tzdata as **compressed Lua tables based on TZif** (`lua/calendric/tz/data.lua`, generated by `scripts/gen_tzdata`). This gives identical results across operating systems and is required for Windows support.
  - Each zone holds an array of transition instants (UTC) plus offset / DST flag / abbreviation; after the last transition, future daylight saving is computed from a POSIX TZ rule string.
  - Setting `tzdata = "bundled" | "system"`. With `system`, Linux/macOS parse TZif files directly from `$TZDIR` or `/usr/share/zoneinfo` (possibly newer than the bundle). Windows always uses the bundle.
  - Bundled data loads lazily, only for the zones in use.
- **OS local time zone detection** (once at startup, cached):
  1. The `TZ` environment variable (if it is an IANA name)
  2. Linux/macOS: the path after `zoneinfo/` in the `/etc/localtime` symlink target; otherwise `/etc/timezone`, then `timedatectl` output
  3. Windows: registry `HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation\TimeZoneKeyName` (`reg query`, asynchronous) → converted to an IANA name with the bundled CLDR `windowsZones` mapping
  4. On failure, use a fixed offset (`Etc/GMT-9`, etc.) derived from the difference between `os.date("*t")` and `os.date("!*t")`, with one warning
  - It can be forced with the setting `timezone = "Asia/Seoul"`. It is re-detected on `FocusGained` (to reflect OS time zone changes such as business trips).
- **Conversion**: UTC ↔ wall-clock conversion uses binary search over the transition table. DST edges:
  - A nonexistent time (spring transition, 02:30): moved to the post-transition time (+1h), the same as the RFC 5545 rule.
  - A repeated time (autumn transition, 01:30 twice): the earlier (DST) offset is chosen.
- **RRULE**: occurrences are expanded in wall-clock time of the event's `tz` and then converted to the display zone. `UNTIL` (UTC) comparisons are performed in UTC.
- **Display**:
  - By default every timed event is shown in the OS local time zone. If the converted date changes, the event is placed in the cell of the changed date.
  - With `extra_timezones = { "UTC", "America/Los_Angeles" }` they are shown together:
    - Week/day views: extra time zone columns are shown beside the time ruler (`KST │ UTC │ PST`, abbreviations reflect DST).
    - Event details / edit buffer: each extra zone's time is shown alongside (`13:00 KST (04:00 UTC, 20:00 PST -1d)`).
    - Month view: only local time is shown, because of cell width limits.
  - If the event's `tz` differs from local, the event details also show the time in its original zone.
  - `:Calendric timezone {zone}`: temporarily changes the display zone (with completion).

---

## 6. Storage

### 6.1 Format: JSON
- Read and written with `vim.json`, without external dependencies. It is human-readable, can be managed with git, and is easy for external tools in any language.
- At personal-schedule scale (up to a few thousand events), loading a whole file takes a few ms.
- Replacing the format with iCalendar was considered and rejected. iCalendar is supported through import/export (§6.8).

### 6.2 File layout
- **A directory per calendar, split into one file per year.** Default root (configurable):
  - Linux / macOS: `~/.calendric/`
  - Windows: `%LOCALAPPDATA%\.calendric\`
  - A fixed path is used so that external integration tools can find it regardless of the Neovim configuration. It is created on first save if missing.
  ```
  ~/.calendric/
    default/
      2026.json
      recurring.json
    work/
      2025.json
      2026.json
      recurring.json
    google-family/      -- a calendar maintained exclusively by an external integration tool
      2026.json
  ```
- A calendar is one subdirectory of the root, and its name is the directory name. Event data has no calendar field (the location decides).
- A calendar's display name / color / visibility / read-only flag are set in the configuration (§6.7). Directories missing from the configuration are recognized automatically (default color, visible).
- Moving an event to another calendar removes it from the original calendar's file and adds it to the target calendar's file (both files are locked).
- An event is stored in the **year file of its start date (`start`)**. A span that crosses a year (e.g. 2026-12-30 – 2027-01-02) exists only in `2026.json`.
  - So that it also shows in the next year's screen, when year Y is displayed the index also includes events from the `Y-1` file whose `end` reaches into Y.
- Lazy loading: only the year files needed for the screen (the virtual scroll range) are read and cached. Search covers all year files of the directory.
- If an edit changes the year of an event's `start`, the event is removed from the old file and added to the new file (both files are locked).
- File format:
```json
{
  "version": 1,
  "year": 2026,
  "events": [ { "id": "...", "title": "...", "start": "2026-11-02", "end": "2026-11-05", ... } ]
}
```
- `events` must be a list. A file whose `events` is a non-empty object is treated like invalid JSON: a warning is shown and saving to the file is refused, so its contents stay untouched.
- Entries that cannot be loaded (e.g. no `id` or an invalid date) are skipped with a warning and written back unchanged on save.
- An `id` is unique within the storage root:
  - Live entries with the same `id` in one file: only the newest (`updated`; the first one on a tie) is shown, with a warning, and the others are kept in the file. When the shown one is deleted or moved to another file, the others are loaded under new ids. A live entry and a tombstone with the same `id` are not duplicates (§6.6).
  - The same `id` in two calendars, or in two files of one calendar (year files, `recurring.json`): only one of the events is shown, with one warning naming both calendars or files. An event that is in both only briefly while it is being moved is not warned about.
- On save, events are sorted by `start` then `id` and indented, to keep git diffs friendly. Only changed year files are rewritten.

### 6.3 Recurring event storage (`recurring.json`)
- The source recurring events are gathered in a per-calendar `{calendar}/recurring.json`, not in the year files. Whatever year is displayed, only this one extra file per calendar is read.
- The format is the same as a year file (`"version"`, `"events"`) without a `year` field. The lock / watch / merge rules are the same too (`recurring.json.lock`; locks are acquired after the year files).
- Only the occurrences within the displayed range are expanded into the `by_day` index (§5.1).

### 6.4 Lock protocol (shared with external tools)
- Locks are **per file** (calendar/year). When several files are locked, they are acquired in ascending order of (calendar name, year, `recurring.json`) to prevent deadlock.
- Lock file: `{year}.json.lock` (e.g. `2026.json.lock`), with content `{"pid":1234,"host":"...","owner":"calendric.nvim","time":"..."}`
- Write procedure:
  1. Create the lock with `uv.fs_open(lock, "wx")` (O_EXCL). On failure, retry every 50ms for up to 2s.
  2. After acquiring the lock, re-read the file; if its mtime/content hash differs from the in-memory state, **merge** (§6.6).
  3. Write `{year}.json.tmp` and replace atomically with `fs_rename`.
  4. Delete the lock.
- Stale lock: if `time` is more than 10s old, or the pid does not exist on the same host, remove it and retry.
- Reads take no lock (atomic rename means they never see a partial write). If a lock exists, wait briefly until it is released.

### 6.5 Detecting external changes
- Watch the **directories** with `vim.uv.new_fs_event()` (a file watch is lost when the file is replaced by rename). Linux has no recursive watch, so the root directory (calendar added/removed) and each calendar directory are watched individually.
- Events are debounced by 100ms, and the plugin's own writes (last saved mtime/hash match) are ignored.
- As a fallback for environments without `fs_event` (some network file systems), check mtime on `FocusGained`/`BufEnter`.
- On a detected change, only the changed year files are reloaded → only the changed date range is re-rendered. Creation/deletion of year files is also detected.
- A changed year file that has not been loaded (e.g. a new file of an old year) is loaded only if a year shown so far needs it (§6.2). A `recurring.json` that could not be read is loaded once it is repaired.
- While the root directory is missing, its nearest existing ancestor is watched instead, only for the next directory on the way to the root. Once the root exists, only the root and the calendar directories are watched.

### 6.6 Conflict handling
- Merge per event: by `id`, the side with the more recent `updated` wins.
- Deletion is recorded as a tombstone (`deleted: true`, purged after 30 days) to prevent deletion conflicts with external tools.
- An `updated` that is not a string is warned about and counts as older than any date. A tombstone with such a value is kept in the file and never purged.
- If an event being edited was changed externally, saving the edit buffer warns and offers a choice (overwrite / cancel).

### 6.7 Calendar settings
```lua
calendars = {
  default = { name = "Personal", color = "blue" },
  work = { name = "Work", color = "red" },
  ["google-family"] = { name = "Family", color = "green", readonly = true },
},
default_calendar = "default",   -- default calendar for new events
```
- Event color priority: event `color` > calendar `color` > `CalendricEvent`.
- A `readonly = true` calendar cannot be edited, deleted from, or moved within (meant for external integrations).
- Refreshing the holiday calendar replaces only the fetched years (`years_before`/`years_after` around this year); files of other years are left alone.
- A hidden calendar's files are still loaded but excluded from rendering and search. `:Calendric calendars` toggles visibility (`vim.ui.select`); key `C` (`calendars`).
- The edit buffer gets a `calendar:` field (changing it moves the event between calendars).

### 6.8 iCalendar (RFC 5545) compatibility
Decision (2026-12-11): **keep JSON as the storage format**, and support iCalendar as a future **import/export feature**. It is not implemented yet.

#### Why the storage format is not replaced by iCalendar
- Performance: `vim.json.decode` is implemented in C, whereas an ICS parser would have to be pure Lua. A minimal prototype measured parsing about 10× slower (1,000 events 1.9ms → 22ms, 5,000 events 10ms → 115ms). A real parser must also handle VTIMEZONE, VALARM, and preservation of unknown properties, so it would be slower still. The difference matters in search, which reads every year file.
- Compatibility: per-year file splitting, tombstones, `skip_weekend`, and `done` have no iCalendar counterpart and would become `X-` properties. Only the file would be iCalendar while the semantics stay calendric-specific, so it would not be truly compatible with other tools.
- Optimizations that scan the raw text directly (the year-boundary check in §6.2, the search pre-filter) presuppose JSON text. ICS folds lines every 75 bytes, so they cannot be used as-is.
- If CalDAV synchronization becomes necessary, instead of replacing the storage format we would consider adding a vdir backend (one event = one `.ics` file, compatible with vdirsyncer/khal) **as an option** behind the `storage/init.lua` interface.

#### Import/export (future)
- Commands (proposed): `:Calendric export [{calendar}] {file.ics}`, `:Calendric import {file.ics} [{calendar}]`
- Export lists VEVENTs in a single VCALENDAR and generates a VTIMEZONE from the bundled tzdata for every `TZID` used. Tombstones are not exported.
- Import uses `UID` as the key so that importing again creates no duplicates (existing events are updated). Unknown properties and components are discarded, and the discarded kinds are reported.
- Field mapping:

| calendric | iCalendar | Conversion rule |
|---|---|---|
| `id` | `UID` | Used as is |
| `title` / `desc` | `SUMMARY` / `DESCRIPTION` | TEXT escaping (`\\ \; \, \n`), 75-octet line folding (preserving UTF-8 boundaries) |
| `tags` | `CATEGORIES` | Comma-separated |
| `location` | `LOCATION` | TEXT escaping; a single value |
| `start` / `end` | `DTSTART` / `DTEND` | All-day events use `VALUE=DATE`, and `end` (inclusive) → `DTEND` (exclusive), so +1 day. The `end` of a timed event is the end time as is |
| `tz` | `TZID` parameter | Floating (local time without TZID) when absent. `Z`/offset notation is converted to UTC. Windows TZIDs are converted to IANA names with `tz/windows.lua` |
| `updated` | `LAST-MODIFIED`, `DTSTAMP` | UTC `YYYYMMDDTHHMMSSZ` |
| `rrule` / `exdate` | `RRULE` / `EXDATE` | The value format and TZID of `EXDATE` match `DTSTART` |
| `parent` + `recurrence_id` | Same `UID` as the master + `RECURRENCE-ID` | Export: change the override's UID to the master's UID and remove that occurrence from the master's `exdate` (using EXDATE together with RECURRENCE-ID makes some clients hide the override). Import: convert the other way and create a new `id` |
| `color` | `COLOR` (RFC 7986) + `X-CALENDRIC-COLOR` | If it is not a CSS3 color name, record it in `X-` only |
| `done` | `X-CALENDRIC-DONE` | Kept as a VEVENT (turning it into a VTODO would hide it from the calendar in other clients) |
| `skip_weekend` | `X-CALENDRIC-SKIP-WEEKEND` | Ignored by other clients, which then show the weekend occurrences (accepted) |
| `source` | `X-CALENDRIC-SOURCE` | |
| `deleted` | none | Not exported |

#### Design principle: consider iCalendar compatibility (required)
When adding a feature or changing the data model, follow these rules.
1. **New fields**: first check whether RFC 5545/7986 has a matching property. If so, follow its meaning and value range. The field name may keep the JSON convention.
2. **If there is no matching property**: the value must be representable losslessly as `X-CALENDRIC-<NAME>` text. Even if other clients ignore the value, the event's basic meaning (title, time, recurrence) must not break.
3. **Date, time, recurrence**: use only representations that convert to RFC 5545 without loss. Do not extend the RRULE grammar. Recurrence-related extensions must be expressible within the RRULE/EXDATE/RECURRENCE-ID model.
4. **Time zones**: store only IANA names (a VTIMEZONE must be producible).
5. When the data model changes, update this section's field mapping table too.

---

## 7. Rendering

### 7.1 Layout computation
- Column count `C` (5 or 7), window width `W` → cell width `cw = floor((W - 1) / C) - 1`; leftover width is distributed 1 column at a time starting from the front columns.
- Cell height `ch` = the setting (default auto: about 5 weeks visible in the window height, at least 3 lines).
- Below the minimum width, compact mode shows only the date number.
- Grid lines, corners, and the bullet of timed events fall back to ASCII (`-` `|` `+` `*`) when they are displayed two cells wide (`ambiwidth=double`), so columns stay aligned. Changing `ambiwidth` redraws an open calendar.
- On `WinResized`/`VimResized`, recompute the layout and re-render (30ms debounce).

### 7.2 Virtual scrolling (month view)
- The buffer renders only the weeks corresponding to the **viewport plus one screen of buffer above and below**.
- The anchor week is remembered; when the cursor/scroll reaches the edge of the buffer area, the anchor week moves and the view is re-rendered, so it looks like infinite scrolling.
- `<C-e>`/`<C-y>`/`<C-f>`/`<C-b>`/mouse scroll are mapped to the virtual scroll function.

### 7.3 Performance principles
- Target: full month view re-render < 5ms, cursor movement < 1ms (with 1,000 events).
- The date → events index (`by_day[date] = {events}`) is built once at load and, on change, updated only for the affected event's range.
- Lane assignment results are cached per week (`week_key → lanes`); only the affected weeks are invalidated when an event changes.
- Text is built as an array of lines in one pass and written with a single `nvim_buf_set_lines` call.
- Highlights are set in bulk as extmarks in a dedicated namespace, and rebuilt after `nvim_buf_clear_namespace` on re-render.
  - The cursor and search highlights use separate namespaces so they update without re-rendering text.
- String width results are cached (title → display width and truncated string).
- Date arithmetic uses pure integer math (Julian Day Number) instead of `os.time`/`os.date`.

### 7.4 Highlight groups
| Group | Purpose | Default link |
|---|---|---|
| `CalendricBorder` | Border | `FloatBorder` |
| `CalendricHeader` | Weekday header | `Title` |
| `CalendricMonth` | Month separator row | `Title` |
| `CalendricDay` | Date number | `Normal` |
| `CalendricToday` | Today | `Special` |
| `CalendricWeekend` | Sat/Sun | `Comment` |
| `CalendricOtherMonth` | Dates of another month | `NonText` |
| `CalendricCursor` | Virtual cursor | `Visual` |
| `CalendricEvent` | Default event | `PmenuSel` |
| `CalendricEvent{Color}` | Per-color events (Red, Green, Blue, ...) | Palette |
| `CalendricNow` | Current time slot in week/day views | `CursorLineNr` |
| `CalendricSearch` | Search match | `Search` |
| `CalendricHiddenCursor` | Hides the real cursor | `blend=100` |

- All are defined with `default = true` so colorschemes/users can override them. They are redefined on the `ColorScheme` event, a `background` change, and `:Calendric theme`, and an open calendar is redrawn with them.
- If an event's `color` value is a highlight group name it is used as is; if it is a palette name, `CalendricEvent{Color}` is used. If the event has no color, the calendar color is used (§6.7).
- Palette values (`colors`, `colors_dark`) are `"#RRGGBB"` or `{ bg = "#RRGGBB", accent = "#RRGGBB" }` (`accent` optional). An invalid entry is ignored with a warning: a built-in name keeps its default color, any other name is dropped. If only `accent` is invalid, only `accent` is ignored.

---

## 8. Configuration (defaults)

```lua
require("calendric").setup({
  storage = { dir = nil },   -- nil = ~/.calendric (Windows: %LOCALAPPDATA%\.calendric), {calendar}/{year}.json
  calendars = {},            -- §6.7
  default_calendar = "default",
  timezone = nil,            -- nil = auto-detect the OS local time zone (§5.2)
  extra_timezones = {},      -- time zones to show alongside (IANA names)
  tzdata = "bundled",        -- "bundled" | "system"
  week_start = 1,            -- 1 = Monday, 0 = Sunday
  hide_weekend = false,      -- true: hide Sat/Sun in the month/week views
  default_view = "month",    -- "month" | "week" | "day"
  cell_height = "auto",
  slot_minutes = 60,         -- time slot of the week/day views
  day_start = 8, day_end = 20, -- default visible time range of the week/day views
  day_detail_min_width = 30, -- minimum width of the day view detail panel
  border = "single",
  span_continuation = "repeat", -- "repeat" (◂ + title) | "arrow" (◂ only)
  confirm_delete = true,
  keymaps = { --[[ §4.2 ]] },
  colors = { red = "#e06c75", green = "#98c379", blue = "#61afef", yellow = "#e5c07b" },
})
```

An invalid `week_start` or `default_view` gives a warning and the default is used.

---

## 9. Module structure (proposed)

```
lua/calendric/
  init.lua          -- setup, command registration
  config.lua
  date.lua          -- JDN-based date arithmetic, parsing (goto expressions)
  model.lua         -- event index (by_day), lane assignment
  recur.lua         -- RRULE parsing / occurrence expansion, exceptions
  tz/
    init.lua        -- conversion, local time zone detection
    tzif.lua        -- TZif / POSIX TZ rule parser
    data.lua        -- bundled tzdata (generated)
    windows.lua     -- Windows time zone name → IANA mapping (generated)
  storage/
    init.lua        -- interface
    json.lua
    lock.lua
    watch.lua
  view/
    month.lua
    week.lua
    day.lua
    layout.lua      -- cell size computation, string truncation
  render.lua        -- buffer/extmark output, namespace management
  cursor.lua        -- virtual cursor
  actions.lua       -- functions targeted by keymaps
  search.lua
  editor.lua        -- event edit float
  highlight.lua
plugin/calendric.lua
scripts/gen_tzdata    -- generates data.lua / windows.lua from IANA tzdata
spec/spec.md
doc/calendric.txt   -- :help calendric
tests/              -- mini.test unit tests
```
