pragma ComponentBehavior: Bound
// foamy-kit 0.20.0 1d037d9899e880ca9077f5de8025db3a17fb647619dfb163e21ed22bae84df3a — do not edit; change foamy-kit and run sync
import QtQuick
import QtQuick.Shapes
import qs.Commons as Commons
import qs.Ui
import "FoamyCalendar.js" as Calendar

// A month of days: the month's name with ‹ › to step months, the weekday
// names, then six weeks (the same height in every month), optionally with
// ISO week numbers in a column at the reading start. The calendar panel
// (foamy-clock) and FoamyDatePicker use it.
//
//   FoamyCalendarGrid {
//     width: parent.width
//     year: root.viewYear; month: root.viewMonth       // shown month (month 0-based)
//     todayKey: root.todayKey                          // FoamyCalendar keys, "yyyy-MM-dd"
//     selectedKey: root.selectedKey
//     onMonthRequested: function (year, month) { root.viewYear = year; root.viewMonth = month }
//     onDayActivated: function (key) { root.select(key) }
//   }
//
// It never assigns `year`, `month` or `selectedKey`: ‹ ›, the wheel and a
// cursor that leaves the shown weeks ask with monthRequested(), a click or
// Enter with dayActivated(). weekStart is 0 (Sunday) … 6 (the locale's
// first day by default); parse a setting before it gets here.
//
// Look: today and the selected day have an accent outline, the selected
// day an accent fill too; days of the neighbouring months are muted. Days
// in `ringedKeys` (an object of keys; a repeating date's next ones) have a
// dashed outline.
// `dayOverlay` is drawn over each day cell (the clock's event dots and
// tooltip): a Component whose root is a FoamyCalendarDayOverlay (an Item
// filling the cell; `day` is the day of FoamyCalendar.monthGrid).
// `dayTextOffset` lifts the number to leave room for it.
//
// The cursor: one day (cursorKey) that the pointer and the keys move, drawn
// as a hover fill, with the accent outline when the keys moved it last
// (cursorByKeys). A panel that keeps the keys itself (a PanelKeyCatcher)
// calls moveCursor(days), stepMonth(delta), cursorToToday() and
// activateCursor(). With `keyNavigation`, the grid takes the keys while it
// has the focus (enter() gives it the focus and a cursor): ←/→ (h/l,
// mirrored with the layout it inherits) a day, ↑/↓ (k/j) a week, PgUp/PgDn
// and [ ] a month, t today, Enter/Space activate. With `exitAtTop`, ↑ that
// would leave the shown month emits leftTop() instead (to the control
// above); with `exitAtBottom`, ↓ that would leave it emits leftBottom().
// Other keys go to the parent. A month step keeps the keys' cursor on the same day
// there and drops a pointer's.
FocusScope {
  id: root

  property int year: new Date().getFullYear()
  property int month: new Date().getMonth()
  property int weekStart: Qt.locale(FoamyI18n.formatLocale).firstDayOfWeek
  property string todayKey: ""
  property string selectedKey: ""
  property var ringedKeys: ({})
  property var locale: Qt.locale(FoamyI18n.formatLocale)
  property bool showWeekNumbers: false
  // The week column's heading tooltip (it is then a button: weekHeaderClicked).
  property string weekHeaderTooltip: ""
  property real cellHeight: FoamyStyle.controlHeight
  property real cellSpacing: FoamyStyle.gapTiny
  // Between the month's name and the weekday names.
  property real headerGap: FoamyStyle.gap
  property real dayTextOffset: 0
  property Component dayOverlay: null
  property bool keyNavigation: false
  property bool exitAtTop: false
  property bool exitAtBottom: false

  readonly property var weeks: Calendar.monthGrid(year, month, weekStart, todayKey)
  readonly property var weekdays: Calendar.weekdayOrder(weekStart)
  readonly property string title: FoamyI18n.t("{month} {year}", {
    month: locale.standaloneMonthName(month, Locale.LongFormat),
    year: FoamyI18n.number(year)
  })
  readonly property string cursorKey: _cursorKey
  readonly property bool cursorByKeys: _byKeys
  readonly property real cellWidth: Math.max(1, (width - (showWeekNumbers ? weekColumnWidth + gutterWidth : 0) - cellSpacing * 6) / 7)
  readonly property int weekColumnPadding: FoamyStyle.gap
  readonly property int weekColumnWidth: Math.max(Commons.Style.space(32), Math.ceil(Math.max(weekLabelMetrics.advanceWidth, weekNumberMetrics.advanceWidth)) + weekColumnPadding * 2)
  readonly property int gutterWidth: Commons.Style.space(5)

  signal monthRequested(int year, int month)
  signal dayActivated(string key)
  signal weekHeaderClicked
  signal leftTop
  signal leftBottom

  property string _cursorKey: ""
  property bool _byKeys: false

  function shown(key, inMonthOnly) {
    return weeks.some(w => w.days.some(d => d.key === key && (!inMonthOnly || d.inMonth)))
  }
  function show(key) {
    var parts = Calendar.parseKey(key)
    if (parts && !shown(key, true))
      monthRequested(parts.year, parts.month)
  }
  function clearCursor() {
    _cursorKey = ""
    _byKeys = false
  }
  // Where the pointer last was, in scene coordinates. After a key moved the
  // cursor, a day takes it only from a pointer that moved: a month step
  // rebuilds the days, and the one under a resting pointer reports hover.
  property point _pointer: Qt.point(-1, -1)
  function _pointerHover(key, at) {
    var moved = Math.abs(at.x - _pointer.x) > 0.5 || Math.abs(at.y - _pointer.y) > 0.5
    _pointer = at
    if (moved || !_byKeys)
      hoverDay(key)
  }
  function hoverDay(key) {
    _cursorKey = key
    _byKeys = false
  }
  // The keys' cursor on `key`, its month shown.
  function putCursor(key) {
    if (!Calendar.parseKey(key))
      return
    _cursorKey = key
    _byKeys = true
    show(key)
  }
  // From the cursor, else the selected day while it is shown; with neither,
  // the first press lands on the shown month (today in it, else its 1st).
  function moveCursor(days) {
    var base = _cursorKey !== "" && shown(_cursorKey, false) ? _cursorKey : shown(selectedKey, false) ? selectedKey : ""
    if (base === "")
      putCursor(shown(todayKey, true) ? todayKey : Calendar.dateKey(year, month, 1))
    else
      putCursor(Calendar.addDays(base, days))
  }
  // The shown month by `delta`: the keys' cursor to the same day there, a
  // pointer's cursor gone (the days move under the pointer).
  function stepMonth(delta) {
    var next = Calendar.stepMonth(year, month, delta)
    var at = _byKeys ? Calendar.parseKey(_cursorKey) : null
    if (!at)
      clearCursor()
    else {
      const last = new Date(next.year, next.month + 1, 0).getDate()
      _cursorKey = Calendar.dateKey(next.year, next.month, Math.min(at.day, last))
    }
    monthRequested(next.year, next.month)
  }
  function cursorToToday() {
    putCursor(todayKey)
  }
  // The day cell under the cursor (null without one, or before it is built).
  function cursorCell() {
    var found = null
    var walk = function (item) {
      for (let i = 0; i < item.children.length && !found; i++) {
        const child = item.children[i]
        if (child.objectName === "foamyCalendarDay" && child.modelData.key === _cursorKey)
          found = child
        else
          walk(child)
      }
    }
    if (_cursorKey !== "")
      walk(root)
    return found
  }
  // dayActivated(cursor); false when there is no cursor.
  function activateCursor() {
    if (_cursorKey === "")
      return false
    dayActivated(_cursorKey)
    return true
  }
  // The keys (keyNavigation): the focus, the cursor on the selected day,
  // else today, else the shown month's first day.
  function enter() {
    forceActiveFocus()
    putCursor(Calendar.parseKey(selectedKey) ? selectedKey : todayKey !== "" ? todayKey : Calendar.dateKey(year, month, 1))
  }
  // Whether a week from the cursor leaves the shown month (no cursor: yes).
  function weekLeaves(days) {
    var next = Calendar.parseKey(_cursorKey) ? Calendar.parseKey(Calendar.addDays(_cursorKey, days)) : null
    return !next || next.year !== year || next.month !== month
  }

  implicitWidth: (showWeekNumbers ? weekColumnWidth + gutterWidth : 0) + FoamyStyle.controlHeight * 7 + cellSpacing * 6
  implicitHeight: column.implicitHeight
  LayoutMirroring.childrenInherit: true
  Accessible.role: Accessible.Table
  Accessible.name: title

  // The keys gone elsewhere (the field, a pick): their cursor goes too.
  onActiveFocusChanged: if (!activeFocus && keyNavigation && _byKeys)
    clearCursor()
  else if (!activeFocus)
    _byKeys = false

  Keys.enabled: keyNavigation
  Keys.onPressed: function (event) {
    // Mirrored with the layout it sits in (RTL).
    var mirroredKeys = LayoutMirroring.enabled
    var forward = mirroredKeys ? Qt.Key_Left : Qt.Key_Right
    var backward = mirroredKeys ? Qt.Key_Right : Qt.Key_Left
    var forwardLetter = mirroredKeys ? Qt.Key_H : Qt.Key_L
    var backwardLetter = mirroredKeys ? Qt.Key_L : Qt.Key_H
    if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
      return
    event.accepted = true
    if (event.key === forward || event.key === forwardLetter)
      moveCursor(1)
    else if (event.key === backward || event.key === backwardLetter)
      moveCursor(-1)
    else if (event.key === Qt.Key_Down || event.key === Qt.Key_J) {
      if (exitAtBottom && weekLeaves(7))
        leftBottom()
      else
        moveCursor(7)
    } else if (event.key === Qt.Key_Up || event.key === Qt.Key_K) {
      if (exitAtTop && weekLeaves(-7))
        leftTop()
      else
        moveCursor(-7)
    } else if (event.key === Qt.Key_PageUp || event.key === Qt.Key_BracketLeft)
      stepMonth(-1)
    else if (event.key === Qt.Key_PageDown || event.key === Qt.Key_BracketRight)
      stepMonth(1)
    else if (event.key === Qt.Key_T)
      cursorToToday()
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space)
      activateCursor()
    else
      event.accepted = false
  }

  TextMetrics {
    id: weekLabelMetrics
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.bodySmall
    text: FoamyI18n.t("Week")
  }
  TextMetrics {
    id: weekNumberMetrics
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.bodySmall
    text: FoamyI18n.number(52)
  }

  component GridLabel: Text {
    textFormat: Text.PlainText
    color: FoamyPalette.text
    font.family: FoamyStyle.fontFamily
    font.pixelSize: FoamyStyle.font.subtitle
    Accessible.ignored: true
  }

  Column {
    id: column
    width: parent.width
    spacing: root.headerGap

    Item {
      objectName: "foamyCalendarHeader"
      width: parent.width
      height: FoamyStyle.actionSize
      GridLabel {
        objectName: "foamyCalendarTitle"
        anchors.left: parent.left
        anchors.right: monthActions.left
        anchors.verticalCenter: parent.verticalCenter
        horizontalAlignment: Text.AlignLeft
        text: root.title
        elide: Text.ElideRight
      }
      Row {
        id: monthActions
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: FoamyStyle.gapSmall
        FoamyAction {
          objectName: "foamyCalendarPrevious"
          iconName: "chevron-left"
          foreground: FoamyPalette.secondaryText
          tooltipText: FoamyI18n.t("Previous month")
          onClicked: root.stepMonth(-1)
          onHoveredChanged: if (hovered)
            root.clearCursor()
        }
        FoamyAction {
          objectName: "foamyCalendarNext"
          iconName: "chevron-right"
          foreground: FoamyPalette.secondaryText
          tooltipText: FoamyI18n.t("Next month")
          onClicked: root.stepMonth(1)
          onHoveredChanged: if (hovered)
            root.clearCursor()
        }
      }
    }

    Item {
      id: pane
      width: parent.width
      height: days.implicitHeight
      WheelHandler {
        onWheel: function (event) {
          if (event.angleDelta.y !== 0)
            root.stepMonth(event.angleDelta.y > 0 ? -1 : 1)
        }
      }
      // One muted surface behind the week numbers; anchored so mirroring
      // moves it with the column.
      Rectangle {
        objectName: "weekColumnBackground"
        visible: root.showWeekNumbers
        anchors.left: parent.left
        width: root.weekColumnWidth
        height: parent.height
        radius: FoamyStyle.radius
        color: Qt.tint(FoamyPalette.background, Qt.alpha(FoamyPalette.text, 0.035))
      }
      Column {
        id: days
        width: parent.width
        spacing: root.cellSpacing
        Row {
          height: Commons.Style.space(28)
          Rectangle {
            visible: root.showWeekNumbers
            width: root.weekColumnWidth
            height: parent.height
            radius: FoamyStyle.radius
            color: weekMouse.containsMouse && root.weekHeaderTooltip !== "" ? FoamyPalette.hoverFill : "transparent"
            GridLabel {
              anchors.centerIn: parent
              width: Math.min(implicitWidth, parent.width - root.weekColumnPadding * 2)
              elide: Text.ElideRight
              text: FoamyI18n.t("Week")
              color: FoamyPalette.mutedText
              font.pixelSize: FoamyStyle.font.bodySmall
            }
            MouseArea {
              id: weekMouse
              anchors.fill: parent
              enabled: root.weekHeaderTooltip !== ""
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onContainsMouseChanged: if (containsMouse)
                root.clearCursor()
              onClicked: root.weekHeaderClicked()
              PanelToolTip {
                visible: weekMouse.containsMouse
                text: root.weekHeaderTooltip
                fontFamily: FoamyStyle.fontFamily
              }
            }
          }
          Item {
            visible: root.showWeekNumbers
            width: root.gutterWidth
            height: 1
          }
          Row {
            spacing: root.cellSpacing
            Repeater {
              model: root.weekdays
              GridLabel {
                required property int modelData
                width: root.cellWidth
                height: Commons.Style.space(28)
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                // Narrow names keep seven columns readable in a small width.
                text: root.locale.dayName(modelData, Locale.NarrowFormat)
                color: FoamyPalette.secondaryText
                font.pixelSize: FoamyStyle.font.bodySmall
              }
            }
          }
        }
        Repeater {
          model: root.weeks
          Row {
            id: weekRow
            required property var modelData
            GridLabel {
              visible: root.showWeekNumbers
              width: root.weekColumnWidth
              height: root.cellHeight
              leftPadding: root.weekColumnPadding
              rightPadding: root.weekColumnPadding
              horizontalAlignment: Text.AlignHCenter
              verticalAlignment: Text.AlignVCenter
              text: FoamyI18n.number(weekRow.modelData.week)
              color: FoamyPalette.mutedText
              font.pixelSize: FoamyStyle.font.bodySmall
            }
            Item {
              visible: root.showWeekNumbers
              width: root.gutterWidth
              height: 1
            }
            Row {
              spacing: root.cellSpacing
              Repeater {
                model: weekRow.modelData.days
                Rectangle {
                  id: dayCell
                  required property var modelData
                  readonly property bool selected: modelData.key === root.selectedKey
                  readonly property bool hasCursor: modelData.key === root._cursorKey
                  objectName: "foamyCalendarDay"
                  width: root.cellWidth
                  height: root.cellHeight
                  radius: FoamyStyle.radius
                  color: selected ? (hasCursor ? Qt.alpha(FoamyPalette.selectedFill, Math.min(1, FoamyPalette.selectedFill.a + FoamyPalette.hoverFill.a)) : FoamyPalette.selectedFill) : hasCursor ? FoamyPalette.hoverFill : "transparent"
                  border.width: (hasCursor && root._byKeys) || modelData.today || selected ? FoamyStyle.borderWidth : 0
                  border.color: Commons.Color.accent
                  Accessible.role: Accessible.Button
                  Accessible.name: root.locale.toString(new Date(modelData.year, modelData.month, modelData.day), Locale.LongFormat)
                  // A dashed outline: a date the selected one repeats on
                  // (built only for those).
                  Loader {
                    anchors.fill: parent
                    active: !dayCell.selected && !dayCell.modelData.today && Object.prototype.hasOwnProperty.call(root.ringedKeys, dayCell.modelData.key)
                    sourceComponent: Shape {
                      objectName: "foamyCalendarRing"
                      ShapePath {
                        strokeColor: FoamyPalette.secondaryText
                        strokeWidth: FoamyStyle.borderWidth
                        strokeStyle: ShapePath.DashLine
                        dashPattern: [2, 2]
                        fillColor: "transparent"
                        PathRectangle {
                          x: FoamyStyle.borderWidth / 2
                          y: FoamyStyle.borderWidth / 2
                          width: dayCell.width - FoamyStyle.borderWidth
                          height: dayCell.height - FoamyStyle.borderWidth
                          radius: FoamyStyle.radius
                        }
                      }
                    }
                  }
                  Accessible.checkable: true
                  Accessible.checked: selected
                  Accessible.onPressAction: root.dayActivated(modelData.key)

                  GridLabel {
                    anchors.centerIn: parent
                    anchors.verticalCenterOffset: root.dayTextOffset
                    text: FoamyI18n.number(dayCell.modelData.day)
                    color: dayCell.modelData.inMonth ? FoamyPalette.text : FoamyPalette.mutedText
                    font.pixelSize: FoamyStyle.font.body
                  }
                  Loader {
                    anchors.fill: parent
                    active: root.dayOverlay !== null
                    sourceComponent: root.dayOverlay
                    onLoaded: (item as FoamyCalendarDayOverlay).day = Qt.binding(() => dayCell.modelData)
                  }
                  HoverHandler {
                    id: dayHover
                    cursorShape: Qt.PointingHandCursor
                    onHoveredChanged: if (hovered)
                      root._pointerHover(dayCell.modelData.key, point.scenePosition)
                    onPointChanged: if (hovered)
                      root._pointerHover(dayCell.modelData.key, point.scenePosition)
                  }
                  TapHandler {
                    onTapped: root.dayActivated(dayCell.modelData.key)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
