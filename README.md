# Foamy Clock

A clock, month calendar, and calendar agenda.

![Foamy Clock screenshot](preview.png)

## Install

Requires Omarchy 4.5 or 4.6 and Python 3. Agenda access also uses
`python-gobject` and Evolution Data Server (`evolution-data-server`).

The agenda helper is Python on purpose, unlike the Rust helpers in other
Foamy plugins. It reads calendars through Evolution's own library (libecal),
which expands recurring events, exceptions and time zones. Evolution's D-Bus
interface is private, changes version when its protocol changes, and returns
only the master events, so a Rust helper would have to redo all of that.

For events, install GNOME Calendar (`gnome-calendar`) and select your calendars.

```sh
omarchy plugin add https://github.com/foamrider/foamy-clock.git --enable
```

## Use

- Left-click the clock to open the calendar. Select a day to see its events.
- Use the chevrons (or the scroll wheel) to change month; click the header to return to today.
- Open the cog to change the date locale, time format, bar formats and agenda settings.
- Right-click the bar clock to cycle formats. Middle-click opens the timezone picker.

Keyboard: arrows or `hjkl` move the day cursor (a day, or a week up/down),
Enter or Space selects that day (or returns to today when there is no cursor),
`[` `]` and `{` `}` step months and years (the keys' cursor moves with them),
`t` is today, `w` flips the week
start, `s` opens Settings, `r` refreshes the agenda, Page Up/Down scroll the
agenda, Tab/Shift-Tab switch to the neighbouring bar panel and Esc closes.

"Show seconds in the popup" affects the popup clock only. The bar shows
seconds when its format contains them (for example `HH:mm:ss`); the bar label
then ticks every second, otherwise every minute.

The date locale setting "Omarchy language" uses the date conventions of the
language picked in Omarchy Setup. Pick a locale to override it.

IPC (`omarchy-shell foamy.clock <fn>`, or `qs ipc call foamy.clock <fn>`):
`open`, `close`, `toggle`, `settings`, `refresh`, `resync`, `cycleFormat`, `toggleWeekStart`.
The same functions answer on `omarchy.clock`, where Omarchy's own commands call
the stock clock. `resync` is for Omarchy 4.6's `omarchy-clock-resync.timer`,
which calls it after a resume, a clock change or a timezone change: the label
on every monitor shows the new time at once, and an open popup keeps the month
you are browsing. At midnight the calendar follows today only when today was
selected in the current month. Browsing another month or selecting a different
day keeps that selection. A confirmed timezone change refreshes the agenda.

The calendar shortcut opens GNOME Calendar by default; change it in settings.

## Agenda behavior

The agenda preloads event summaries for all 42 dates in the visible month grid
with one range query per selected calendar. Each recurring event in it also
gets one lookup of its moved occurrences: Evolution's range query misses an
occurrence that was moved out of the 42 days and would show it on its old
date. Event dots and daily agendas use the
same data. Selecting a loaded day, including an empty day, is immediate and does
not query Evolution or interrupt a background refresh.

On 4.5, with a bar on every monitor, one shared engine serves all of them.
While a popup is open, the current month and the months ahead (**Preload months
ahead**, 0–6, default 3) are refreshed automatically. With **Update in the
background** (on by default) they are also kept fresh while the popup is
closed: a minute after the shell starts, then at the refresh interval, one month per minute, written
to the disk cache only (no event data reaches the shell). Turn it off and
nothing touches Evolution until you open the popup, and nothing polls while it
is closed. Opening the popup shows cached data at once and refreshes stale
months behind it; the footer reads "Updating…" until they arrive. The visible
month loads first; background months load one at a time and yield when you need
another month or press Refresh. Fresh cached months are reused. Background work
uses the configured agenda refresh interval, with due times checked each minute;
failed attempts wait for that interval before retrying. Moving the system clock
back does not extend an attempt’s cooldown. A saved update dated in the future
is treated as stale. When an interval expires, the helper compares the disk
snapshot with the one the scheduler last saw. Reading the same snapshot after the
popup closes keeps its original deadline. A fresh replacement can be reused
even if both snapshots have the same wall-clock timestamp.

Month views are cached across shell restarts; there is no month-cache setting.
Cached events remain visible while stale data refreshes in the background. The
refresh button always requests fresh data for the visible month. The months-ahead
horizon rolls forward with the current date and uses your configured week start.

The footer shows **Partial update · open calendar** when the selected day's
refresh is incomplete. Click it, or the Calendar button, to open the full calendar
app. Complete cached dates remain available when their refresh fails, while
successful dates update normally. Empty partial results do not mean that the day
has no events. Incomplete dates also have a warning in their calendar tooltip.

To protect the desktop shell, each month holds at most 1,000 event summaries and
2 MiB of encoded data, with at most 100 events per date. An occurrence spanning
several dates is stored once and referenced from each date. Event titles,
locations, and calendar names have fixed length limits. The panel renders up to
five calendar markers per date and only creates visible agenda rows.

Queries allow 32 selected calendars, two active clients, and 2,048 occurrence
callbacks per source. The lookups of recurring events have a limit on their
work: per source they read at most 4,096 components, counting each lookup and
the event and changed occurrences it returns. Evolution hands over a lookup's
components whole, so the memory limit and deadline below bound the transfer.
Past the limit, the dates of the events left unchecked are marked incomplete;
like a date whose refresh failed, such a date keeps its last complete cached
day and does not update while the limit is exceeded. Worker
processes retain the 512 MiB virtual-memory limit
and 45-second deadline. The bridge bounds the full month before parsing it, then
sends at most twelve bounded messages (256 KiB each) to the shell. The shell also
checks the assembled month and replaces its previous view only after receiving
the complete transaction. Resource limits or source failures produce an explicit
incomplete state; displayed partial counts say how many events are shown.
Background prefetch uses the same worker and limits, writes to the disk cache,
and sends no event data to the shell. If the cache cannot be saved, the
background helper exits with status 3 and the shell logs the failure. An open
popup can still show events from the live query. Prefetch does not run alongside a foreground
calendar worker or multiply the shell's in-memory month views.

The private disk cache is limited to 8 MiB and eight recently used views; older
views are evicted automatically. Retained months remain available offline. The
first visit to an uncached month needs a refresh, and offline coverage depends
on which views remain in the cache. The months ahead become available as
background loading completes; source failures and the fixed cache/event limits
can prevent complete coverage.

The cache lives at `$XDG_CACHE_HOME/foamy-clock/agenda-v3.json` (default:
`~/.cache/foamy-clock/agenda-v3.json`). Writes are serialized with a lock file
beside it. Older `agenda-v1.json` and `agenda-v2.json` files may contain
event titles and locations. You can review and remove them manually. Event times without a time zone ("floating") are read in your local
zone (`TZ`, or `/etc/localtime`; `TZ=:/etc/localtime` and absolute paths work). Calendar accounts and events remain
managed by Evolution.

## Remove

```sh
omarchy plugin remove foamy.clock
```

When removing an enabled replacement, Omarchy restores `omarchy.clock`.
Calendar accounts, events, GNOME Calendar, and the agenda cache remain on disk.

Omarchy manages the plugin entry in `shell.json`. Packages and data outside
the plugin directory are retained unless you remove them separately.

## License

Licensed under [MIT](LICENSE), with [Omarchy](LICENSE-OMARCHY) and
[Lucide](LICENSE-LUCIDE) notices.

Provided **as is**, without warranty or guaranteed support. Use at your own risk.

## Language

Language follows **Omarchy → Setup → Language** on Omarchy 4.5. Plugin language overrides are no longer used. Missing translations fall back to English.

Date patterns (for example "Friday, October 30" / "fredag 30. oktober") come
from the plugin's translation catalogs, so they follow the Omarchy language. A
date locale other than the Omarchy language uses that locale's own
long date format without the year.

## Development

Shared UI parts come from [foamy-kit](https://github.com/foamrider/foamy-kit),
vendored under `kit/` (never edit those files; sync from foamy-kit).

```sh
mise install                             # the pinned linters and formatters (mise.toml)
tests/validate.sh                        # kit checks, linters, formatters, then tests/suite.sh
tests/validate.sh --ci                   # what CI runs: no Quickshell, no Omarchy host
```

See [tests/suite.sh](tests/suite.sh) for the Node, Python and offscreen test commands.

The runtime test runs once per release available to foamy-kit. Set
`FOAMY_HOST_45` or `FOAMY_HOST_46` to the extracted release's `shell`
directory, or set `OMARCHY_TEST_ROOT` to a package directory containing
`shell/`. An explicit release override selects the tree for that release.

Two of the helper's Python tests use the real Evolution Data Server and
libical libraries (`python-gobject`, `evolution-data-server`) and are skipped
where those are missing. The CI workflow installs neither, so these two run
only on a machine that has them, such as the Omarchy host. One of them holds
that an unreachable Evolution registry fails the month instead of reading as
"No calendars selected".

`preview/Preview.qml` holds mock states for the foamy-kit preview harness
(`foamy-kit/preview/render.py`).
