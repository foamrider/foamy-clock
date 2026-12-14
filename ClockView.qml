pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls as Controls
import qs.Commons
import qs.Commons as Commons
import QtQuick.Layouts
import qs.Ui
import "kit"
import "kit/FoamyPrefs.js" as Prefs
import "Model.js" as Model
import "kit/FoamyCalendar.js" as Calendar
import "Preferences.js" as Schema

// The calendar popup body (built on first open): clock hero, month grid,
// the selected day's agenda, footer, and the settings page.
//
// Keyboard: one cursor over the days. Arrows/hjkl move it (a day, or a week
// up/down), Enter/Space select the day under it (or go back to today when
// there is no cursor), [ ] and { } step months/years, t is today, w flips
// the week start, s opens Settings, r refreshes, PgUp/PgDn scroll the
// agenda, Tab/Shift-Tab switch to the neighbouring bar panel, Esc closes.
// Hovering a day moves the same cursor; hovering an action clears it.
PanelKeyCatcher {
  id: root

  property var settings: ({})
  property real availableHeight: 0
  property real verticalInset: 0
  property bool opened: false
  property bool editingSettings: false
  property bool saving: false
  property string settingsError: ""
  property bool retryable: false
  // The queue the settings save through (SettingsPane.queue).
  property FoamyPrefsQueue queue: null
  property string launchError: ""
  readonly property alias settingsBackTarget: settingsPage.backTarget

  signal closeRequestedByView
  signal settingsRequested
  signal settingsClosed
  signal switchPanelRequested(int direction)
  signal calendarRequested
  signal saveRequested(string key, var value)
  signal retryRequested
  signal weekStartToggleRequested

  function preference(key) {
    return Prefs.value(Schema.fields, root.settings, key)
  }
  function settingsOpened() {
    settingsPage.resetScroll()
    settingsPage.focusBack()
  }

  readonly property var service: ClockService
  readonly property string localeName: Schema.localeName(preference("locale"), FoamyI18n.formatLocale)
  readonly property var displayLocale: Qt.locale(localeName)
  readonly property bool twelveHour: preference("timeFormat") === "12-hour"
  readonly property string timeFormat: twelveHour ? "h:mm AP" : "HH:mm"
  // The catalog pattern speaks for the Omarchy language's own date locale;
  // for a chosen date locale use that locale's long format without the year.
  readonly property bool catalogDates: preference("locale") === ""
  function datePattern(catalogKey) {
    return catalogDates ? FoamyI18n.t(catalogKey) : Model.dateWithoutYear(displayLocale.dateFormat(Locale.LongFormat))
  }
  readonly property string heroDateText: displayLocale.toString(service.today, datePattern("dddd, MMMM d"))
  // Band meta: week · year, then the zone when shown.
  readonly property string heroMetaText: {
    var week = FoamyI18n.t("Week %1 · %2", [Calendar.isoWeek(service.today.getFullYear(), service.today.getMonth(), service.today.getDate()), service.today.getFullYear()])
    var zone = root.preference("showTimeZone") ? (service.timeZoneName || Qt.formatDateTime(service.now, "t")) : ""
    return zone !== "" ? week + " · " + zone : week
  }
  readonly property string agendaDateLabel: service.selectedDateIsToday ? FoamyI18n.t("Today") : displayLocale.toString(service.selectedDate, catalogDates ? FoamyI18n.t("ddd, MMM d") : Model.abbreviatedDate(Model.dateWithoutYear(displayLocale.dateFormat(Locale.LongFormat))))
  readonly property string nextWeekStartLabel: displayLocale.dayName(Model.toggledWeekStart(service.weekStart), Locale.LongFormat)

  // Leave room for the agenda on short displays without scrolling the calendar.
  readonly property bool compactHeight: availableHeight > 0 && availableHeight < Style.space(760)
  readonly property bool veryShortHeight: availableHeight > 0 && availableHeight < Style.space(600)
  readonly property int cellHeight: Style.space(veryShortHeight ? 24 : compactHeight ? 28 : 38)

  // The day cursor (keys and pointer) is the grid's, separate from the
  // selection.
  FoamyCursor {
    id: keys
  }
  readonly property alias cursorKey: calendarHeader.cursorKey
  readonly property alias cursorByKeys: calendarHeader.cursorByKeys
  function clearCursor() {
    calendarHeader.clearCursor()
  }
  function activateCursor() {
    if (!calendarHeader.activateCursor())
      service.goToToday()
  }
  onOpenedChanged: if (!opened)
    clearCursor()

  function updatedAgoText() {
    if (service.agendaState === "error")
      return FoamyI18n.t("Calendar unavailable")
    if (service.agendaState === "partial")
      return FoamyI18n.t("Partial update · open calendar")
    // The saved copy shows at once on open; while Evolution is asked for a
    // fresh one, say so rather than the saved copy's age.
    if (service.agendaState === "loading" || service.agendaRefreshing)
      return FoamyI18n.t("Updating…")
    return FoamyI18n.updatedAgo(service.lastAgendaRefreshMs, service.now.getTime())
  }

  function agendaMessageText() {
    if (service.agendaState === "error")
      return FoamyI18n.t("Calendar data is unavailable")
    if (service.agendaState === "partial")
      return FoamyI18n.t("Some events may be missing. Open calendar for the full view.")
    return ""
  }

  function agendaCountText() {
    if (service.agendaState === "loading" || service.agendaState === "error")
      return ""
    if (service.agendaState === "partial")
      return FoamyI18n.t("%1 shown", service.agendaEvents.length)
    return FoamyI18n.tn("%1 events", service.agendaEvents.length)
  }

  function heroTimeText() {
    if (!root.twelveHour)
      return root.displayLocale.toString(service.now, "HH:mm")
    // Qt chooses 12-hour h only when the same format contains an AM/PM token.
    var full = root.displayLocale.toString(service.now, "h:mm AP")
    var period = root.displayLocale.toString(service.now, "AP")
    return period ? full.slice(0, -period.length).trim() : full
  }

  function eventState(event) {
    if (!event || event.allDay === true)
      return "all-day"
    var current = service.now.getTime() / 1000
    if (current < Number(event.start || 0))
      return "upcoming"
    if (current < Number(event.end || event.start || 0))
      return "ongoing"
    return "past"
  }

  function eventTimeText(event) {
    if (!event || event.allDay === true)
      return FoamyI18n.t("All day")
    var start = root.displayLocale.toString(new Date(Number(event.start) * 1000), root.timeFormat)
    var end = root.displayLocale.toString(new Date(Number(event.end) * 1000), root.timeFormat)
    return start + "–" + end
  }

  function eventDetails(event) {
    var calendar = String(event && event.calendar ? event.calendar : FoamyI18n.t("Calendar"))
    var location = root.preference("showEventLocations") ? String(event && event.location ? event.location : "") : ""
    return location === "" ? calendar : calendar + "  ·  " + location
  }

  implicitWidth: FoamyStyle.popupWidth
  implicitHeight: editingSettings ? settingsPage.implicitHeight : calendarColumn.implicitHeight
  blocked: editingSettings

  onMoveRequested: function (dx, dy) {
    calendarHeader.moveCursor(dx !== 0 ? dx : dy * 7)
  }
  onActivateRequested: root.activateCursor()
  onCloseRequested: root.closeRequestedByView()
  onTabRequested: function (direction) {
    root.switchPanelRequested(direction)
  }
  onTextKey: function (t, modifiers) {
    if (!keys.plain(modifiers))
      return
    if (t === "[")
      calendarHeader.stepMonth(-1)
    else if (t === "]")
      calendarHeader.stepMonth(1)
    else if (t === "{")
      calendarHeader.stepMonth(-12)
    else if (t === "}")
      calendarHeader.stepMonth(12)
    else if (t === "t" || t === "T") {
      root.clearCursor()
      service.goToToday()
    } else if (t === "w" || t === "W")
      root.weekStartToggleRequested()
    else if (t === "s" || t === "S")
      root.settingsRequested()
    else if ((t === "r" || t === "R") && service.agendaEnabled)
      service.refreshAgenda(true)
  }
  Keys.onReleased: function (event) {
    if (root.editingSettings || !agendaScroll.interactive)
      return
    var direction = event.key === Qt.Key_PageDown ? 1 : event.key === Qt.Key_PageUp ? -1 : 0
    if (direction === 0)
      return
    agendaScroll.cancelFlick()
    agendaScroll.contentY = Math.max(0, Math.min(agendaScroll.contentHeight - agendaScroll.height, agendaScroll.contentY + direction * agendaScroll.height))
    event.accepted = true
  }

  Connections {
    target: ClockService
    function onAgendaReset() {
      agendaScroll.contentY = 0
    }
  }
  // A wheel notch scrolls the agenda a normal amount (high-resolution wheels too).
  FoamyWheelScroll {
    target: agendaScroll
  }

  // A day's event dots (one per calendar, at most five, packed closer as
  // they grow) and why to select it.
  Component {
    id: dayDots
    FoamyCalendarDayOverlay {
      id: dayOverlay
      readonly property var dots: day ? root.service.dotsForDate(day.key) : []
      readonly property int dotCount: dots.length
      Row {
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(4)
        height: Style.space(4)
        spacing: dayOverlay.dotCount <= 2 ? Style.space(3) : dayOverlay.dotCount === 3 ? Style.space(1) : dayOverlay.dotCount === 4 ? -Style.space(1) : -Style.space(2)
        Repeater {
          model: dayOverlay.dots
          Rectangle {
            id: dotMark
            required property var modelData
            width: Style.space(4)
            height: width
            radius: width / 2
            color: dotMark.modelData.color || Commons.Color.accent
          }
        }
      }
      HoverHandler {
        id: dotsHover
      }
      PanelToolTip {
        readonly property bool incomplete: !!dayOverlay.day && root.service.dateIsIncomplete(dayOverlay.day.key)
        visible: dotsHover.hovered && (dayOverlay.dotCount > 0 || incomplete)
        text: !incomplete ? FoamyI18n.t("Select this date to see events") : FoamyI18n.t("Calendar overview may be incomplete")
        fontFamily: FoamyStyle.fontFamily
      }
    }
  }

  component ClockLabel: Text {
    textFormat: Text.PlainText
    color: FoamyPalette.text
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.subtitle
  }

  Item {
    anchors.fill: parent
    visible: !root.editingSettings
    clip: true

    Column {
      id: calendarColumn
      width: parent.width

      // The foamy hero band, centred: the clock face first, the date and
      // week under it; Settings stays in the trailing top corner. Clicking
      // the face goes back to today.
      FoamyHeroBand {
        id: hero
        width: parent.width
        centered: true
        title: root.heroDateText
        meta: root.heroMetaText
        onSettingsClicked: root.settingsRequested()
        onSettingsHovered: function (hovered) {
          if (hovered)
            root.clearCursor()
        }

        Item {
          Layout.alignment: Qt.AlignHCenter
          implicitWidth: faceRow.implicitWidth
          implicitHeight: faceRow.implicitHeight

          Row {
            id: faceRow
            spacing: Style.space(5)
            height: heroClock.implicitHeight
            // Times read left to right in every language.
            LayoutMirroring.enabled: false

            // The clock face: the kit's hero numeral (56), compact (40) on
            // short screens, and a local 32 on very short screens where the
            // agenda would otherwise lose its rows.
            ClockLabel {
              id: heroClock
              text: root.heroTimeText()
              font.pixelSize: root.veryShortHeight ? Style.space(32) : root.compactHeight ? FoamyStyle.font.numeralCompact : FoamyStyle.font.numeral
              font.features: ({
                  "tnum": 1
                })
            }
            ClockLabel {
              visible: root.preference("showSeconds")
              anchors.baseline: heroClock.baseline
              text: root.displayLocale.toString(service.now, ":ss")
              font.pixelSize: root.compactHeight ? FoamyStyle.font.iconLarge : Style.space(25)
              font.features: ({
                  "tnum": 1
                })
              color: FoamyPalette.secondaryText
            }
            ClockLabel {
              visible: root.twelveHour
              anchors.baseline: heroClock.baseline
              text: root.displayLocale.toString(service.now, "AP")
              font.pixelSize: root.compactHeight ? FoamyStyle.font.iconLarge : Style.space(25)
              color: FoamyPalette.secondaryText
            }
          }

          MouseArea {
            id: heroMouse
            anchors.fill: faceRow
            enabled: !service.viewingCurrentMonth || !service.selectedDateIsToday
            hoverEnabled: enabled
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              root.clearCursor()
              service.goToToday()
            }
            PanelToolTip {
              visible: heroMouse.containsMouse
              text: FoamyI18n.t("Back to today")
              fontFamily: FoamyStyle.fontFamily
            }
          }
        }
      }

      Item {
        id: heroBoundary
        width: parent.width
        height: FoamyStyle.sectionGap
      }

      Column {
        id: body
        width: parent.width - Style.space(36)
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: root.veryShortHeight ? FoamyStyle.gap : FoamyStyle.gapLarge

        // Measure only fixed sections: including the viewport here would
        // create a feedback loop between the popup cap and list height.
        readonly property real fixedHeight: hero.height + heroBoundary.height + calendarHeader.implicitHeight + (service.agendaEnabled ? agendaHeading.height + agendaBlock.spacing : 0) + footerBlock.implicitHeight + body.spacing * 2

        FoamyCalendarGrid {
          id: calendarHeader
          width: parent.width
          headerGap: body.spacing
          year: root.service.viewYear
          month: root.service.viewMonth
          weekStart: root.service.weekStart
          todayKey: root.service.todayKey
          selectedKey: root.service.selectedDateKey
          locale: root.displayLocale
          showWeekNumbers: true
          weekHeaderTooltip: FoamyI18n.t("Start weeks on %1", root.nextWeekStartLabel)
          cellHeight: root.cellHeight
          dayTextOffset: -Style.space(2)
          dayOverlay: dayDots
          onMonthRequested: function (year, month) {
            root.service.viewYear = year
            root.service.viewMonth = month
          }
          onDayActivated: function (key) {
            var day = Calendar.parseKey(key)
            root.service.selectDate(day.year, day.month, day.day)
          }
          onWeekHeaderClicked: root.weekStartToggleRequested()
        }

        Column {
          id: agendaBlock
          visible: service.agendaEnabled
          width: parent.width
          spacing: Style.space(7)
          Item {
            id: agendaHeading
            width: parent.width
            height: Style.space(root.veryShortHeight ? 28 : 36)
            ClockLabel {
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: root.agendaDateLabel
            }
            ClockLabel {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: root.agendaCountText()
              color: FoamyPalette.secondaryText
              font.pixelSize: FoamyStyle.font.bodySmall
            }
          }
          ListView {
            id: agendaScroll
            width: parent.width
            height: Math.min(contentHeight, Math.max(0, (root.availableHeight > 0 ? root.availableHeight : body.fixedHeight + contentHeight) - root.verticalInset - body.fixedHeight))
            contentWidth: width
            model: service.agendaEvents
            spacing: agendaBlock.spacing
            reuseItems: true
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            interactive: contentHeight > height

            // Refreshes and resizes can shorten the list while it is scrolled.
            onContentHeightChanged: contentY = Math.max(0, Math.min(contentY, contentHeight - height))
            onHeightChanged: contentY = Math.max(0, Math.min(contentY, contentHeight - height))

            Controls.ScrollBar.vertical: Controls.ScrollBar {
              visible: agendaScroll.interactive
              width: Style.space(4)
              padding: 0
              minimumSize: 0.08
              policy: Controls.ScrollBar.AsNeeded
              active: agendaScroll.interactive
              contentItem: Rectangle {
                implicitWidth: Style.space(4)
                radius: width / 2
                color: FoamyPalette.mutedText
              }
              background: Item {}
            }

            header: ClockLabel {
              visible: service.agendaEvents.length === 0
              height: visible ? implicitHeight : 0
              width: agendaScroll.width
              topPadding: FoamyStyle.gapLarge
              bottomPadding: FoamyStyle.gapLarge
              wrapMode: Text.WordWrap
              horizontalAlignment: Text.AlignLeft
              text: service.agendaState === "loading" ? FoamyI18n.t("Loading events…") : service.agendaState === "error" || service.agendaState === "partial" ? root.agendaMessageText() : service.selectedCalendars > 0 ? FoamyI18n.t("No events on this date") : FoamyI18n.t("No calendars selected")
              color: service.agendaState === "error" ? FoamyPalette.onSurface(FoamyPalette.error) : FoamyPalette.mutedText
              font.pixelSize: FoamyStyle.font.bodySmall
              Accessible.role: service.agendaState === "error" ? Accessible.AlertMessage : Accessible.StaticText
            }
            delegate: Rectangle {
              id: eventRow
              required property var modelData
              readonly property string agendaStatus: root.eventState(modelData)
              width: agendaScroll.width - (agendaScroll.interactive ? Style.space(10) : 0)
              height: Style.space(60)
              radius: FoamyStyle.radius
              color: eventMouse.containsMouse || agendaStatus === "ongoing" ? FoamyPalette.selectedFill : FoamyPalette.fieldFill
              Rectangle {
                anchors.left: parent.left
                anchors.leftMargin: Style.space(11)
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(3)
                height: parent.height - Style.space(22)
                radius: width / 2
                color: eventRow.modelData.color || Commons.Color.accent
              }
              ClockLabel {
                id: eventTime
                anchors.left: parent.left
                anchors.leftMargin: Style.space(24)
                anchors.top: parent.top
                anchors.topMargin: FoamyStyle.gapLarge
                width: Style.space(root.twelveHour ? 72 : 58)
                horizontalAlignment: Text.AlignLeft
                text: eventRow.modelData.allDay ? FoamyI18n.t("All day") : root.displayLocale.toString(new Date(Number(eventRow.modelData.start) * 1000), root.timeFormat)
                color: FoamyPalette.secondaryText
                font.pixelSize: FoamyStyle.font.bodySmall
                elide: Text.ElideRight
              }
              Column {
                anchors.left: eventTime.right
                anchors.leftMargin: FoamyStyle.gap
                anchors.right: parent.right
                anchors.rightMargin: Style.space(11)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(3)
                ClockLabel {
                  width: parent.width
                  elide: Text.ElideRight
                  horizontalAlignment: Text.AlignLeft
                  text: eventRow.modelData.title || FoamyI18n.t("Untitled event")
                  color: eventRow.agendaStatus === "past" ? FoamyPalette.secondaryText : FoamyPalette.text
                }
                ClockLabel {
                  width: parent.width
                  elide: Text.ElideRight
                  horizontalAlignment: Text.AlignLeft
                  text: eventRow.agendaStatus === "ongoing" ? FoamyI18n.t("Now · %1", root.eventTimeText(eventRow.modelData) + " · " + root.eventDetails(eventRow.modelData)) : root.eventTimeText(eventRow.modelData) + " · " + root.eventDetails(eventRow.modelData)
                  color: FoamyPalette.secondaryText
                  font.pixelSize: FoamyStyle.font.bodySmall
                }
              }
              MouseArea {
                id: eventMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onContainsMouseChanged: if (containsMouse)
                  root.clearCursor()
                onClicked: root.calendarRequested()
              }
              PanelToolTip {
                id: eventTip
                visible: eventMouse.containsMouse
                // The host's tooltip is as wide as its text and wraps only
                // under a cap, and the panel's window spans the screen, so
                // a long title or location would spread far past the popup.
                // Capped as the kit caps its own tooltips.
                implicitWidth: Math.min(implicitContentWidth + leftPadding + rightPadding, Style.space(320))
                text: (eventRow.modelData.title || FoamyI18n.t("Untitled event")) + "\n" + root.eventTimeText(eventRow.modelData) + " · " + root.eventDetails(eventRow.modelData)
                fontFamily: FoamyStyle.fontFamily

                // The host's text wraps at word boundaries only, so a word
                // longer than the cap (a meeting link as the location) would
                // run past it.
                Binding {
                  target: eventTip.contentItem
                  property: "wrapMode"
                  value: Text.Wrap
                }
              }
            }
          }
        }

        FoamyPanelFooter {
          id: footerBlock
          width: parent.width
          spacing: body.spacing
          status: root.launchError || (service.agendaEnabled ? root.updatedAgoText() : "")
          statusError: root.launchError !== ""
          statusClickable: service.agendaState === "partial"
          statusTooltip: service.agendaState === "partial" ? FoamyI18n.t("Some events may be missing. Open calendar for the full view.") : ""
          showRefresh: service.agendaEnabled
          refreshing: root.opened && !root.editingSettings && service.agendaLoading
          refreshEnabled: !service.agendaLoading
          refreshTooltip: service.agendaLoading ? FoamyI18n.t("Refreshing calendars") : FoamyI18n.t("Refresh calendars")
          onStatusClicked: root.calendarRequested()
          onRefreshClicked: service.refreshAgenda(true)
          onRefreshHovered: function (hovered) {
            if (hovered)
              root.clearCursor()
          }

          FoamyAction {
            id: openCalendarButton
            iconName: "calendar"
            label: FoamyI18n.t("Calendar")
            foreground: FoamyPalette.secondaryText
            tooltipText: FoamyI18n.t("Open calendar")
            onClicked: root.calendarRequested()
            onHoveredChanged: if (hovered)
              root.clearCursor()
          }
        }
      }
    }
  }

  SettingsPane {
    id: settingsPage
    visible: root.editingSettings
    width: parent.width
    height: parent.height
    settings: root.settings
    saving: root.saving
    error: root.settingsError
    retryable: root.retryable && root.settingsError !== ""
    queue: root.queue
    onBack: root.settingsClosed()
    onRetry: root.retryRequested()
    onSave: function (key, value) {
      root.saveRequested(key, value)
    }
  }
}
