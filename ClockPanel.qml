pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import "kit"
import "kit/FoamyPrefs.js" as Prefs
import "Preferences.js" as Schema

// The calendar popup host for one bar (one per monitor). Light by design:
// the popup content (ClockView) is built on first open, and the calendar and
// agenda state come from ClockService, shared by every monitor.
//
// BarWidget.qml owns the bar label and hands this panel the button to
// anchor against.
Panel {
  id: root
  moduleName: "foamy.clock"
  ipcTarget: "foamy.clock"
  manageIpc: false

  property var anchorItem: null
  // Settings page state: show() opens the popup if needed; resets on close only.
  FoamySettingsState {
    id: settingsState
    panel: root
  }
  readonly property alias editingSettings: settingsState.editing
  property string launchError: ""
  readonly property alias popup: popup

  // The bar tracks the widget mounted in its slot (BarWidget.qml), not this
  // nested panel. Everything the bar identifies a panel by has to be that
  // widget: the popout coordinator (and with it the open-panel dot under the
  // pill) compares against `slot.activeItem`, and switchPanelFrom looks the
  // slot up the same way.
  property var hostWidget: null
  readonly property var barIdentity: hostWidget || root

  function preference(key) {
    return Prefs.value(Schema.fields, root.settings, key)
  }

  function openSettings() {
    settingsState.show()
    Qt.callLater(function () {
      if (popup.bodyItem)
        popup.bodyItem.settingsOpened()
    })
  }
  function closeSettings() {
    settingsState.hide()
  }
  onOpenedChanged: if (!opened)
    launchError = ""

  function open() {
    ClockService.refresh()
    root.controller.show()
    // Set after showing, not before: showing hands the popout coordinator
    // over, which closes whichever panel was open, and that close clears the
    // shared flag. Deferring means the panel taking over always wins, while
    // a handoff to a panel that does not manage the flag still leaves it
    // cleared rather than stuck on.
    Qt.callLater(function () {
      if (root.opened)
        setCenterHoverRevealSuppressed(true)
    })
  }

  function close() {
    setCenterHoverRevealSuppressed(false)
    root.controller.hide()
  }

  function toggle() {
    if (root.opened)
      root.close()
    else
      root.open()
  }

  function switchPanel(direction) {
    if (root.bar && typeof root.bar.switchPanelFrom === "function")
      return root.bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }

  // Summoning by hotkey moves no pointer, so a hover the bar was still
  // holding must not keep the center indicators revealed behind the panel.
  function setCenterHoverRevealSuppressed(value) {
    if (root.bar && typeof root.bar.setCenterHoverRevealSuppressed === "function")
      root.bar.setCenterHoverRevealSuppressed(value)
    else if (root.bar && "centerHoverRevealSuppressed" in root.bar)
      root.bar.centerHoverRevealSuppressed = value
  }

  readonly property alias calendarLaunchProcess: calendarLaunch

  function openCalendar() {
    if (calendarLaunch.inFlight || calendarLaunch.running)
      return
    var cmd = String(root.preference("calendarApp"))
    calendarLaunch.checkedApp = cmd
    calendarLaunch.inFlight = true
    calendarLaunch.command = [calendarLaunch.timeoutCommand, "--kill-after=1s", calendarLaunch.launchTimeout, "omarchy-cmd-present", cmd]
    calendarLaunch.running = true
  }

  Process {
    id: calendarLaunch
    property string timeoutCommand: "timeout"
    property string launchTimeout: "5s"
    property string checkedApp: ""
    property bool inFlight: false
    // Check PATH first (Omarchy's `command -v` check, the name as an
    // argument); detach the app so its lifetime is independent of this
    // popup. The name is a bare command (Preferences.js pattern): it reaches
    // an `eval` inside omarchy-launch-or-focus.
    function settle(ok) {
      if (!inFlight)
        return
      var app = checkedApp
      checkedApp = ""
      inFlight = false
      root.launchError = ok ? "" : FoamyI18n.t("Calendar app could not be started.")
      if (ok && app !== "") {
        Quickshell.execDetached(["omarchy-launch-or-focus", app])
        root.close()
      }
    }
    // exitStatus 0 is QProcess::NormalExit (Process does not expose the enum).
    onExited: function (exitCode, exitStatus) {
      settle(exitStatus === 0 && exitCode === 0)
    }
    onRunningChanged: if (!running)
      settle(false)
  }

  FoamyPopup {
    id: popup
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    centerOnBar: true
    // The calendar is the one foamy popup taller than popupMaxHeight: it
    // compacts itself by screen height instead (ClockView.compactHeight), so
    // it may use the whole card height the host allows.
    maxHeight: 0
    focusTarget: bodyItem ? (root.editingSettings ? bodyItem.settingsBackTarget : bodyItem) : null
    body: Component {
      ClockView {
        settings: root.settings
        availableHeight: popup.availableCardHeight
        verticalInset: popup.verticalContentInset
        opened: root.opened
        editingSettings: root.editingSettings
        saving: root.hostWidget ? root.hostWidget.saving : false
        settingsError: root.hostWidget ? root.hostWidget.settingsError : ""
        retryable: root.hostWidget ? root.hostWidget.canRetry : false
        queue: root.hostWidget ? root.hostWidget.queue : null
        launchError: root.launchError
        onCloseRequestedByView: root.editingSettings ? root.closeSettings() : root.close()
        onSettingsRequested: root.openSettings()
        onSettingsClosed: root.closeSettings()
        onSwitchPanelRequested: function (direction) {
          root.switchPanel(direction)
        }
        onCalendarRequested: root.openCalendar()
        onSaveRequested: function (key, value) {
          if (root.hostWidget)
            root.hostWidget.save(key, value)
        }
        onRetryRequested: if (root.hostWidget)
          root.hostWidget.retrySave()
        onWeekStartToggleRequested: if (root.hostWidget)
          root.hostWidget.toggleWeekStart()
      }
    }
  }
}
