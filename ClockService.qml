pragma Singleton
import QtQuick
import Quickshell
import Quickshell.Io
import "kit"
import "Model.js" as Model

// The calendar state and the Evolution agenda engine, once per shell.
//
// 4.5 draws one bar per monitor, and each bar builds its own clock widget.
// This plugin-local singleton is shared by all of them, so the bridge and
// worker processes, timers and month cache run once, not once per monitor.
// The leader widget (FoamyMember) feeds it the settings; any widget's popup
// raises demand while it is open.
//
// The shell's month view, the popup clock and the visible-month refresh wait
// for the first popup open (activate()) and pause while every popup is
// closed; on open, stale data is shown from the cache at once and refreshed
// behind it. With every popup closed, only "Update in the background" (on
// by default) reaches Evolution: one month per minute check, the first a
// minute after the shell starts, written to the disk cache only. Off,
// Evolution Data Server is never woken just for the bar.
QtObject {
  id: root

  // ---- Inputs (the leader widget binds these).
  property bool agendaEnabled: true
  property int refreshMinutes: 30
  property int weekStart: 1
  property bool showSeconds: true
  // Active bar membership and open-popup demand come from FoamyShared directly
  // so removing the last BarWidget stops timers and helpers instead of leaving
  // RestoreNone values running in the singleton.
  readonly property bool hasMembers: FoamyShared.memberCount("clock") > 0
  readonly property bool demanded: FoamyShared.demandCount("clock") > 0
  // Set by activate() on the first popup open; cleared when the last bar widget leaves.
  property bool activated: false
  readonly property bool agendaActive: hasMembers && activated && agendaEnabled
  // Background updates: with every popup closed, the month prefetch keeps
  // this month and the months ahead fresh on disk (no event data reaches the
  // shell), so opening shows current events. Off: nothing polls while closed.
  property bool backgroundRefresh: true
  // Months loaded ahead of the current one (0-6): with it, at most seven
  // prefetched months, inside the helper's eight-view disk cache.
  property int monthsAhead: 3
  readonly property bool backgroundActive: hasMembers && agendaEnabled && backgroundRefresh && !demanded

  // The agenda list scrolls back to the top when its day is replaced.
  signal agendaReset

  // System Python 3, isolated from user site/PYTHONPATH so mise/uv/pyenv on
  // PATH cannot shadow Arch's python-gobject / libecal bindings.
  property string pythonCommand: "/usr/bin/python3"
  property string localtimePath: "/etc/localtime"
  property string cacheTimeoutCommand: "timeout"
  property string agendaSetprivCommand: "setpriv"
  property bool timeZoneProcessPending: false
  property bool timeZoneRefreshQueued: false
  property bool cacheProcessPending: false
  property bool agendaProcessPending: false
  readonly property string helperPath: decodeURIComponent(Qt.resolvedUrl("calendar-events.py").toString().replace(/^file:\/\//, ""))

  // ---- Today and the shown month. FoamyWallClock keeps this honest across
  //      midnight while a popup is open; open() resets it to the real today.
  property date today: new Date()
  readonly property string todayKey: Model.keyForDate(today)
  property date selectedDate: new Date(today.getFullYear(), today.getMonth(), today.getDate())
  readonly property string selectedDateKey: Model.keyForDate(selectedDate)
  readonly property bool selectedDateIsToday: selectedDateKey === todayKey
  property date now: new Date()
  property string timeZoneName: ""

  // Month stepping does not change the selected agenda date until a day is
  // clicked, keeping browsing and selection as separate deliberate actions.
  property int viewYear: today.getFullYear()
  property int viewMonth: today.getMonth()
  readonly property date viewDate: new Date(viewYear, viewMonth, 1)
  readonly property bool viewingCurrentMonth: viewYear === today.getFullYear() && viewMonth === today.getMonth()
  readonly property var weekdays: Model.weekdayOrder(weekStart)
  readonly property var weeks: Model.monthGrid(viewYear, viewMonth, weekStart, todayKey)

  // ---- Agenda. The selected Evolution Data Server calendars are the same
  //      source set GNOME Calendar presents. A private on-disk cache is
  //      loaded first so a slow account never blanks the panel.
  property var agendaEvents: []
  property var calendarDates: ({})
  property var monthView: null
  property var pendingMonth: null
  property int pendingMonthBytes: 0
  property int pendingMonthChunks: 0
  property string agendaState: "loading"
  property int selectedCalendars: 0
  property double lastAgendaRefreshMs: 0
  property string agendaProcessRangeStartKey: ""
  property string agendaProcessRangeEndKey: ""
  property string cacheProcessRangeStartKey: ""
  property string cacheProcessRangeEndKey: ""
  property bool agendaRequestCancelled: false
  property bool agendaPrefetch: false
  property bool agendaRefreshPending: false
  property var prefetchAttempts: ({})
  property bool agendaForceRefresh: false
  property string agendaExcludedSnapshot: ""
  property var agendaResultReceipt: null
  property bool agendaPayloadApplied: false
  // Disk timestamps use wall time. Attempt cooldowns use elapsed time across clock changes.
  readonly property ElapsedTimer cooldownClock: ElapsedTimer {}
  property var lastAgendaAttempt: null
  readonly property int agendaRefreshIntervalMs: Math.max(1, refreshMinutes) * 60000
  readonly property bool agendaLoading: agendaRefreshing || cacheProcess.running
  // Evolution is being asked for the visible month (not a background prefetch).
  readonly property bool agendaRefreshing: agendaProcess.running && !agendaPrefetch
  readonly property date agendaRangeStartDate: new Date(weeks[0].days[0].year, weeks[0].days[0].month, weeks[0].days[0].day)
  readonly property date agendaRangeEndDate: new Date(agendaRangeStartDate.getFullYear(), agendaRangeStartDate.getMonth(), agendaRangeStartDate.getDate() + 42)
  readonly property string agendaRangeStartKey: Model.keyForDate(agendaRangeStartDate)
  readonly property string agendaRangeEndKey: Model.keyForDate(agendaRangeEndDate)
  readonly property string agendaRangeKey: agendaRangeStartKey + ":" + agendaRangeEndKey
  readonly property string prefetchHorizonKey: today.getFullYear() + ":" + today.getMonth() + ":" + weekStart

  // Opening the panel publishes its demand after the click requests today.
  onDemandedChanged: if (demanded)
    Qt.callLater(root.requestAgendaDate)

  onAgendaRangeKeyChanged: {
    root.calendarDates = ({})
    root.monthView = null
    root.pendingMonth = null
    Qt.callLater(root.requestAgendaDate)
  }
  onPrefetchHorizonKeyChanged: {
    root.prefetchAttempts = ({})
    // Only an open popup prefetches the new horizon at once. With every popup
    // closed, the minute checks (prefetchTimer) do it: the leader's settings
    // and locale move weekStart while the shell starts, and that must not wake
    // Evolution before the first check, a minute in.
    if (root.demanded)
      Qt.callLater(root.schedulePrefetch)
  }
  onAgendaEnabledChanged: {
    // Drop visible data immediately. In-flight results are ignored when disabled.
    root.calendarDates = ({})
    root.monthView = null
    root.pendingMonth = null
    if (!agendaEnabled && agendaProcess.running) {
      root.agendaRequestCancelled = true
      agendaProcess.signal(15)
    }
    root.resetAgendaView()
    root.lastAgendaAttempt = null
    root.prefetchAttempts = ({})
    root.agendaRefreshPending = false
    if (agendaEnabled)
      Qt.callLater(root.requestAgendaDate)
  }
  onHasMembersChanged: {
    if (hasMembers)
      return
    root.activated = false
    root.agendaRefreshPending = false
    root.timeZoneRefreshQueued = false
    if (agendaProcess.running) {
      root.agendaRequestCancelled = true
      agendaProcess.signal(15)
    }
    if (cacheProcess.running)
      cacheProcess.running = false
    if (timeZoneProcess.running)
      timeZoneProcess.running = false
  }

  // First popup open: from here on the agenda may query Evolution.
  function activate() {
    if (root.activated)
      return
    root.activated = true
  }

  function startTimeZoneRead() {
    if (timeZoneProcess.running) {
      root.timeZoneRefreshQueued = true
      return
    }
    root.timeZoneRefreshQueued = false
    root.timeZoneProcessPending = true
    timeZoneProcess.running = true
  }

  // Called on popup open and explicit refresh: today, the zone label and
  // (once activated) the agenda.
  function refresh(activateNow) {
    if (!root.hasMembers)
      return
    if (activateNow !== false)
      root.activate()
    else
      root.prefetchAttempts = ({})
    root.today = new Date()
    root.now = root.today
    root.startTimeZoneRead()
    root.goToToday()
  }

  // After a resume, a stepped clock or a timezone change (the
  // `omarchy.clock resync` IPC). With every popup closed nothing here ticks
  // and the next open refreshes, so there is nothing to do. With one open,
  // the shared clock re-reads the time: its onDateChanged moves today and
  // follows it only from the current month, so a browsed month stays. The
  // zone label is re-read too; the agenda reloads only if the zone changed.
  function resync() {
    if (!root.hasMembers || !root.demanded)
      return
    root.clock.refresh()
    root.startTimeZoneRead()
  }

  function monthIsCurrent() {
    return root.monthView && root.monthView.date === root.agendaRangeStartKey && root.monthView.rangeEnd === root.agendaRangeEndKey
  }

  function showSelectedDay() {
    if (!root.monthIsCurrent())
      return false
    return root.showDay(root.monthView, root.selectedDateKey)
  }

  function showDay(month, key) {
    var day = month.dates[key]
    if (!day || day.state === "missing")
      return false
    root.agendaEvents = day.events.map(index => month.events[index])
    root.agendaState = day.state
    root.selectedCalendars = month.selectedCalendars
    root.lastAgendaRefreshMs = day.updatedAt * 1000
    return true
  }

  function requestAgendaDate() {
    if (!root.agendaActive || !root.demanded)
      return
    root.showSelectedDay()
    if (cacheProcess.running || agendaProcess.running) {
      if (agendaProcess.running && root.agendaPrefetch) {
        // Loaded day clicks leave background work alone. A new visible month
        // takes priority, including its fast disk read, before more prefetching.
        if (!root.monthIsCurrent()) {
          root.agendaRequestCancelled = true
          agendaProcess.signal(15)
        }
        return
      }
      // Day selection uses the shared month view and never cancels its refresh.
      if (agendaProcess.running && (root.agendaProcessRangeStartKey !== root.agendaRangeStartKey || root.agendaProcessRangeEndKey !== root.agendaRangeEndKey)) {
        root.agendaRequestCancelled = true
        agendaProcess.signal(15)
      }
      return
    }
    if (root.monthIsCurrent()) {
      root.refreshAgenda(false)
      return
    }
    root.cacheProcessRangeStartKey = root.agendaRangeStartKey
    root.cacheProcessRangeEndKey = root.agendaRangeEndKey
    root.agendaRequestCancelled = false
    root.cacheProcessPending = true
    cacheProcess.running = true
  }

  // `base`: the first month (default today as the popup last saw it; the
  // background uses the real date, as nothing ticks while closed).
  function prefetchRanges(base) {
    base = base || root.today
    var ranges = []
    var ahead = Math.max(0, Math.min(6, Math.floor(Number(root.monthsAhead) || 0)))
    for (var offset = 0; offset <= ahead; offset++) {
      var month = Model.stepMonth(base.getFullYear(), base.getMonth(), offset)
      var first = Model.monthGrid(month.year, month.month, root.weekStart, "")[0].days[0]
      ranges.push({
        start: first.key,
        end: Model.keyForDate(new Date(first.year, first.month, first.day + 42))
      })
    }
    return ranges
  }

  function latestAttempt(key) {
    const foreground = root.lastAgendaAttempt
    const background = root.prefetchAttempts[key]
    if (foreground && foreground.key === key && (!background || foreground.finishedMs >= background.finishedMs))
      return foreground
    return background
  }

  function completedAttempt(key, snapshot, diskUpdatedMs) {
    const now = root.cooldownClock.elapsedMs()
    const previous = root.latestAttempt(key)
    // Reading the same bytes advances the check time, but keeps their original
    // freshness deadline. A live query or failed attempt starts a new cooldown.
    if (diskUpdatedMs !== undefined && previous && previous.snapshot === snapshot)
      return Object.assign({}, previous, {
        finishedMs: now
      })
    const age = diskUpdatedMs === undefined ? 0 : Date.now() - diskUpdatedMs
    return {
      key: key,
      snapshot: snapshot,
      finishedMs: now,
      refreshFromMs: age >= 0 ? now - age : -Infinity,
      diskUpdatedMs: diskUpdatedMs
    }
  }

  function refreshDue(attempt) {
    // A cache read can establish freshness without making a live attempt.
    // Invalidate that observation immediately if its wall timestamp moves into the future.
    return (attempt.diskUpdatedMs !== undefined && attempt.diskUpdatedMs > Date.now()) || root.cooldownClock.elapsedMs() - attempt.refreshFromMs >= root.agendaRefreshIntervalMs
  }

  function schedulePrefetch() {
    var background = root.backgroundActive
    if (!(root.demanded && root.agendaActive && root.monthIsCurrent()) && !background || cacheProcess.running || agendaProcess.running)
      return
    var ranges = root.prefetchRanges(background ? new Date() : root.today)
    var attempts = ({})
    // Keep only the horizon's timestamps. Completed failures also get a cooldown;
    // an unavailable account must not create an immediate retry loop.
    for (var range of ranges) {
      var key = range.start + ":" + range.end
      attempts[key] = root.prefetchAttempts[key] ?? null
    }
    root.prefetchAttempts = attempts
    // Serve never-attempted and oldest months first. Short refresh intervals
    // must not let the nearest month repeatedly starve the farther months.
    // Ties go nearest first. QV4's sort is not stable, so the tie-break is explicit.
    var nearest = ranges.slice()
    ranges.sort((a, b) => (attempts[a.start + ":" + a.end]?.finishedMs ?? -Infinity) - (attempts[b.start + ":" + b.end]?.finishedMs ?? -Infinity) || nearest.indexOf(a) - nearest.indexOf(b))
    for (var range of ranges) {
      var key = range.start + ":" + range.end
      // An open popup refreshes its visible month itself; in the background
      // that month is prefetched like the others.
      if (key === root.agendaRangeKey && !background)
        continue
      const latest = root.latestAttempt(key)
      const due = latest && root.refreshDue(latest)
      if (attempts[key] && !due)
        continue
      const attempt = due ? latest : null
      root.agendaPrefetch = true
      root.agendaRequestCancelled = false
      root.agendaExcludedSnapshot = attempt?.snapshot ?? ""
      root.agendaResultReceipt = null
      root.agendaForceRefresh = !!attempt && !root.agendaExcludedSnapshot
      root.agendaProcessRangeStartKey = range.start
      root.agendaProcessRangeEndKey = range.end
      root.agendaProcessPending = true
      agendaProcess.running = true
      return
    }
  }

  function finishPrefetch(ok) {
    var key = root.agendaProcessRangeStartKey + ":" + root.agendaProcessRangeEndKey
    if (!root.agendaRequestCancelled && root.prefetchRanges(root.backgroundActive ? new Date() : root.today).some(range => range.start + ":" + range.end === key)) {
      var attempts = root.prefetchAttempts
      const receipt = root.agendaResultReceipt
      attempts[key] = root.completedAttempt(key, receipt?.snapshot || root.agendaExcludedSnapshot, ok ? receipt?.diskUpdatedMs : undefined)
      root.prefetchAttempts = attempts
      if (!ok)
        console.warn("foamy-clock: background calendar cache update failed; retry after the refresh interval")
    }
    root.agendaRequestCancelled = false
    root.agendaPrefetch = false
    // Serialize disk readers/writers and workers through the same request
    // path. A foreground request interrupted this job, so satisfy it first.
    // With the popup closed nothing else is due: the shell's month view
    // catches up from the fresh disk copy on the next open.
    if (root.demanded || root.agendaRefreshPending)
      Qt.callLater(root.requestAgendaDate)
  }

  function resetAgendaView() {
    root.agendaReset()
    root.agendaEvents = []
    root.agendaState = "loading"
    root.lastAgendaRefreshMs = 0
  }

  function refreshAgenda(force) {
    if (!root.agendaActive || !root.demanded)
      return
    if (agendaProcess.running || cacheProcess.running) {
      // The disk read ends in refreshAgenda(false), which takes this over.
      if (force && cacheProcess.running)
        root.agendaRefreshPending = true
      else if (force && root.agendaPrefetch && agendaProcess.running) {
        root.agendaRefreshPending = true
        root.agendaRequestCancelled = true
        agendaProcess.signal(15)
      }
      return
    }
    force = force || root.agendaRefreshPending
    const view = root.monthIsCurrent() ? root.monthView : null
    const attempt = root.latestAttempt(root.agendaRangeKey)
    const elapsed = root.cooldownClock.elapsedMs()
    const due = attempt && root.refreshDue(attempt)
    if (!force) {
      const fresh = view && view.state === "ok" && view.updatedAt * 1000 <= Date.now() && elapsed - view.updatedElapsedMs < root.agendaRefreshIntervalMs
      const sameSnapshot = attempt && view && attempt.snapshot === view.snapshot
      if ((attempt && attempt === root.lastAgendaAttempt && !due) || (fresh && (!attempt || (sameSnapshot && !due)))) {
        if (fresh && !attempt) {
          // Anchor a first disk read to elapsed time, including the age it already had.
          root.lastAgendaAttempt = {
            key: root.agendaRangeKey,
            finishedMs: elapsed,
            refreshFromMs: view.updatedElapsedMs,
            diskUpdatedMs: view.updatedAt * 1000,
            snapshot: view.snapshot
          }
        }
        root.schedulePrefetch()
        return
      }
    }
    // Let the bridge compare the actual disk contents. Another writer may
    // have replaced this snapshot, even within the same wall-clock second.
    root.agendaExcludedSnapshot = (due ? attempt.snapshot : "") || view?.snapshot || ""
    root.agendaResultReceipt = null
    force = force || (!!due && !root.agendaExcludedSnapshot)
    root.agendaRefreshPending = false
    root.agendaPrefetch = false
    root.agendaRequestCancelled = false
    root.agendaForceRefresh = force
    root.agendaPayloadApplied = false
    root.pendingMonth = null
    root.agendaProcessRangeStartKey = root.agendaRangeStartKey
    root.agendaProcessRangeEndKey = root.agendaRangeEndKey
    if (root.agendaEvents.length === 0 && root.lastAgendaRefreshMs <= 0)
      root.agendaState = "loading"
    root.agendaProcessPending = true
    agendaProcess.running = true
  }

  function applyAgendaPayload(raw, rangeStart, rangeEnd) {
    if (!root.agendaEnabled || rangeStart !== root.agendaRangeStartKey || rangeEnd !== root.agendaRangeEndKey)
      return false
    try {
      // The bridge bounds each line before Qt reads it. Bound the assembled
      // transaction too, and retain the previous view until the commit marker.
      if (String(raw).length > 262144)
        throw new Error("oversized calendar line")
      var payload = JSON.parse(String(raw || ""))
      if (!payload || payload.date !== rangeStart || payload.rangeEnd !== rangeEnd)
        return false
      if (payload.kind === "month-start") {
        if (!payload.dates || Object.keys(payload.dates).length !== 42 || ["ok", "partial", "error", "missing"].indexOf(payload.state) < 0)
          return false
        root.pendingMonth = payload
        root.pendingMonth.events = []
        root.pendingMonthBytes = String(raw).length
        root.pendingMonthChunks = 0
        return false
      }
      if (!root.pendingMonth)
        return false
      root.pendingMonthBytes += String(raw).length
      if (root.pendingMonthBytes > 2162688)
        throw new Error("oversized calendar month")
      if (payload.kind === "month-events") {
        root.pendingMonthChunks++
        if (!Array.isArray(payload.events) || payload.events.length > 100 || root.pendingMonthChunks > 10 || root.pendingMonth.events.length + payload.events.length > 1000)
          throw new Error("too many calendar events")
        root.pendingMonth.events = root.pendingMonth.events.concat(payload.events)
        return false
      }
      if (payload.kind !== "month-end")
        throw new Error("invalid calendar message")
      var month = root.pendingMonth
      root.pendingMonth = null
      if (month.state === "missing")
        return false
      var dates = ({})
      for (var key of Object.keys(month.dates)) {
        var day = month.dates[key]
        if (!day || !Array.isArray(day.events) || day.events.length > 100 || ["ok", "partial", "error", "missing"].indexOf(day.state) < 0)
          throw new Error("invalid calendar date")
        var seen = new Set()
        var dots = []
        for (var index of day.events) {
          if (!Number.isInteger(index) || index < 0 || index >= month.events.length)
            throw new Error("invalid calendar reference")
          var event = month.events[index]
          var id = String(event.id).split(":")[0]
          if (!seen.has(id) && dots.length < 5) {
            seen.add(id)
            dots.push({
              id: id,
              color: event.color
            })
          }
        }
        dates[key] = dots
      }
      if (typeof month.snapshot !== "string" || !/^[0-9a-f]{64}$/.test(month.snapshot))
        throw new Error("invalid calendar snapshot")
      const age = Date.now() - month.updatedAt * 1000
      month.updatedElapsedMs = age >= 0 ? root.cooldownClock.elapsedMs() - age : -Infinity
      root.monthView = month
      root.calendarDates = dates
      root.showSelectedDay()
      return true
    } catch (error) {
      root.pendingMonth = null
      return false
    }
  }

  function dotsForDate(key) {
    var dots = root.calendarDates[key]
    return Array.isArray(dots) ? dots : []
  }

  // A date the agenda could not load. With the agenda off no date is loaded
  // on purpose, so none is incomplete.
  function dateIsIncomplete(key) {
    if (!root.agendaEnabled)
      return false
    var day = root.monthIsCurrent() ? root.monthView.dates[key] : null
    return !day || day.state !== "ok"
  }

  function goToToday() {
    root.viewYear = today.getFullYear()
    root.viewMonth = today.getMonth()
    if (!root.selectedDateIsToday) {
      root.selectDate(today.getFullYear(), today.getMonth(), today.getDate())
      return
    }
    // Reads the disk cache first when this month is not loaded yet.
    root.requestAgendaDate()
  }

  function selectDate(year, month, day) {
    var nextDate = new Date(year, month, day)
    var nextKey = Model.keyForDate(nextDate)
    // The adjacent dates are cached too. Preserve their ready agenda when
    // selecting one also changes the visible month and starts a new preload.
    var cachedMonth = root.monthView
    root.viewYear = nextDate.getFullYear()
    root.viewMonth = nextDate.getMonth()
    if (nextKey === root.selectedDateKey)
      return
    root.selectedDate = nextDate
    // A previous date may still be loading. Clear it immediately so its rows
    // are never presented under the newly selected date heading.
    root.resetAgendaView()
    if (cachedMonth)
      root.showDay(cachedMonth, nextKey)
    root.requestAgendaDate()
  }

  function moveMonth(delta) {
    var next = Model.stepMonth(viewYear, viewMonth, delta)
    root.viewYear = next.year
    root.viewMonth = next.month
  }

  function moveYear(delta) {
    moveMonth(delta * 12)
  }

  // Resolve the system's IANA zone when opened or refreshed, including
  // timezone changes made from the bar. A non-zoneinfo localtime file uses
  // Qt's zone label.
  property Process timeZoneProcess: Process {
    // null before the first lookup, empty after a failed lookup.
    property var lastPath: null
    command: ["timeout", "--kill-after=1s", "2s", "readlink", "-e", root.localtimePath]
    stdout: StdioCollector {
      id: timeZoneOutput
    }
    function settle(ok) {
      if (!root.timeZoneProcessPending)
        return
      root.timeZoneProcessPending = false
      // A failed resync keeps the last known zone. On recovery, replace any
      // month the helper loaded in the fallback zone during the outage.
      var path = ok ? String(timeZoneOutput.text || "").trim() : ""
      var changed = ok && lastPath !== null && path !== lastPath
      lastPath = path
      if (ok) {
        const match = path.match(/\/zoneinfo\/(.+)$/)
        root.timeZoneName = match ? match[1] : ""
      }
      if (changed) {
        root.resetAgendaView()
        root.calendarDates = ({})
        root.monthView = null
        root.pendingMonth = null
        root.lastAgendaAttempt = null
        root.prefetchAttempts = ({})
        root.today = new Date()
        root.now = root.today
        // The range can stay identical across zones. Ignore buffered output
        // until the old process settles, then read the replacement month.
        if (root.agendaProcess.running || root.cacheProcess.running) {
          root.agendaRequestCancelled = true
          if (root.agendaProcess.running)
            root.agendaProcess.signal(15)
          else
            root.cacheProcess.signal(15)
        } else if (root.agendaActive)
          Qt.callLater(root.requestAgendaDate)
      }
      if (root.timeZoneRefreshQueued && root.hasMembers)
        Qt.callLater(root.startTimeZoneRead)
    }
    onExited: function (exitCode, exitStatus) {
      settle(exitStatus === 0 && exitCode === 0)
    }
    onRunningChanged: if (!running)
      settle(false)
  }

  // Ticks only while a popup is open: seconds when the popup shows them,
  // else minutes (for "Updated N minutes ago", ongoing events and midnight).
  property FoamyWallClock clock: FoamyWallClock {
    enabled: root.hasMembers && root.demanded
    step: root.showSeconds ? 1000 : 60000
    onDateChanged: {
      if (!root.hasMembers || !root.demanded)
        return
      root.now = date
      if (Model.keyForDate(date) === String(root.todayKey))
        return
      var followToday = root.viewingCurrentMonth && root.selectedDateIsToday
      root.today = date
      if (followToday)
        root.goToToday()
    }
  }

  property Process cacheProcess: Process {
    command: [root.cacheTimeoutCommand, "2s", "nice", "-n", "10", root.pythonCommand, "-I", root.helperPath, "--cached", "--exclude-snapshot", "", "--range-start", root.cacheProcessRangeStartKey, "--range-end", root.cacheProcessRangeEndKey]
    stdout: SplitParser {
      onRead: data => {
        if (!root.agendaRequestCancelled && root.cacheProcessPending && root.applyAgendaPayload(data, root.cacheProcessRangeStartKey, root.cacheProcessRangeEndKey) && root.monthView.state === "ok") {
          const month = root.monthView
          root.lastAgendaAttempt = root.completedAttempt(root.agendaRangeKey, month.snapshot, month.updatedAt * 1000)
        }
      }
    }
    function settle() {
      if (!root.cacheProcessPending)
        return
      root.cacheProcessPending = false
      var cancelled = root.agendaRequestCancelled
      var zone = root.timeZoneName
      Qt.callLater(function () {
        if (!root.agendaActive)
          return
        if (cancelled || zone !== root.timeZoneName || root.cacheProcessRangeStartKey !== root.agendaRangeStartKey || root.cacheProcessRangeEndKey !== root.agendaRangeEndKey)
          root.requestAgendaDate()
        else
          root.refreshAgenda(false)
      })
    }
    onExited: settle()
    // Without exited() before it (missing or non-executable command),
    // Quickshell only flips running -> false.
    onRunningChanged: if (!running)
      settle()
  }

  property Process agendaProcess: Process {
    // `timeout` keeps the helper in a process group of its own. If the shell
    // dies without stopping it (a crash), setpriv's parent-death signal makes
    // timeout pass SIGTERM on to the bridge and its worker. A reload or an
    // exit stops only `timeout`: the second setpriv gives the bridge its own
    // parent-death signal before Python starts, so a stop that lands while
    // the bridge is still starting reaches it too (the helper sets the
    // signal again in main(), and for its worker).
    command: [root.agendaSetprivCommand, "--pdeathsig", "TERM", "timeout",
      // One month worker has a 45-second deadline; also bound the bridge.
      "55s", "setpriv", "--pdeathsig", "TERM", "nice", "-n", "10", root.pythonCommand, "-I", root.helperPath, "--range-start", root.agendaProcessRangeStartKey, "--range-end", root.agendaProcessRangeEndKey, "--exclude-snapshot", root.agendaExcludedSnapshot, "--max-age", String(root.agendaForceRefresh ? 0 : root.agendaRefreshIntervalMs / 1000)].concat(root.agendaPrefetch ? ["--cache-only"] : [])
    stdout: SplitParser {
      onRead: data => {
        if (root.agendaRequestCancelled || !root.agendaProcessPending)
          return
        if (root.agendaPrefetch) {
          // A disk hit carries its saved wall timestamp after the digest.
          const fields = /^([0-9a-f]{64})(?: ([0-9]{1,12}))?$/.exec(data)
          if (fields && (fields[2] === undefined || Number(fields[2]) <= 253402300799)) {
            root.agendaResultReceipt = {
              snapshot: fields[1],
              diskUpdatedMs: fields[2] === undefined ? undefined : Number(fields[2]) * 1000
            }
          }
          return
        }
        if (root.applyAgendaPayload(data, root.agendaProcessRangeStartKey, root.agendaProcessRangeEndKey))
          root.agendaPayloadApplied = true
      }
    }
    function settle(ok) {
      if (!root.agendaProcessPending)
        return
      root.agendaProcessPending = false
      if (root.agendaPrefetch) {
        if (root.agendaActive || root.backgroundActive)
          root.finishPrefetch(ok && root.agendaResultReceipt !== null)
        else {
          root.agendaRequestCancelled = false
          root.agendaPrefetch = false
        }
        return
      }
      root.pendingMonth = null
      if (!root.agendaActive) {
        root.agendaRequestCancelled = false
        return
      }
      var completedRangeKey = root.agendaProcessRangeStartKey + ":" + root.agendaProcessRangeEndKey
      if (root.agendaRequestCancelled || completedRangeKey !== root.agendaRangeKey) {
        root.agendaRequestCancelled = false
        Qt.callLater(root.requestAgendaDate)
        return
      }
      const month = root.monthIsCurrent() ? root.monthView : null
      const reused = ok && root.agendaPayloadApplied && month?.cached
      root.lastAgendaAttempt = root.completedAttempt(completedRangeKey, month?.snapshot || root.agendaExcludedSnapshot, reused ? month.updatedAt * 1000 : undefined)
      if (!ok || !root.agendaPayloadApplied)
        root.agendaState = root.lastAgendaRefreshMs > 0 ? "partial" : "error"
      Qt.callLater(root.schedulePrefetch)
    }
    onExited: function (exitCode, exitStatus) {
      settle(exitStatus === 0 && exitCode === 0)
    }
    onRunningChanged: if (!running)
      settle(false)
  }

  // The refresh timer runs only while a popup is open (reopening refreshes
  // anyway); the prefetch timer also runs closed for background updates.
  property Timer prefetchTimer: Timer {
    // Check due times cheaply; event fetching still uses the configured
    // refresh interval and only one bounded month worker at a time. In the
    // background the first check is a minute after the shell starts, and
    // one month is fetched per check.
    interval: 60000
    repeat: true
    running: (root.agendaActive && root.demanded) || root.backgroundActive
    onTriggered: root.schedulePrefetch()
  }

  property Timer refreshTimer: Timer {
    interval: root.agendaRefreshIntervalMs
    repeat: true
    running: root.agendaActive && root.demanded
    // Only explicit user refreshes interrupt prefetch. A periodic tick waits
    // for the active worker, then finishPrefetch checks visible freshness.
    onTriggered: root.refreshAgenda(false)
  }
}
