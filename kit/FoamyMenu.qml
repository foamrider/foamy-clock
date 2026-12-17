pragma ComponentBehavior: Bound
// foamy-kit 0.20.0 94b50b59418233c04eb75cc96f9edfc7df60323334fefb91c22a34bcded33d96 — do not edit; change foamy-kit and run sync
import QtQuick
import qs.Commons as Commons

// A small menu that drops from a button inside the popup card: the foamy
// overflow menu (FoamyHeader/FoamyHeroBand build one for `menuItems`), also
// usable on its own for a row's ⋯ button.
//
//   FoamyAction { id: more; iconName: "ellipsis"; tooltipText: FoamyI18n.t("More options"); onClicked: menu.toggle(false) }
//   FoamyMenu {
//     id: menu
//     anchorItem: more
//     FoamyMenuItem { text: FoamyI18n.t("Mark as read"); iconName: "check"; onTriggered: … }
//     FoamyMenuItem { separator: true }
//     FoamyMenuItem { text: FoamyI18n.t("Delete"); iconName: "trash"; destructive: true; onTriggered: … }
//   }
//
// Placement: an overlay inside the popup card (never a separate window), its
// top just under `anchorItem` and its trailing edge on the button's trailing
// edge (right in LTR, left in RTL), kept inside the card; when the card has
// no room below it opens above the button, and a long menu scrolls. Not
// clipped by the hero band and drawn over the body. In a FoamyPopup or
// FoamyPopupCard, when the menu fits neither below nor above its button,
// the card grows while it is open (by at most `maxGrowHeight` of menu, as
// far as the screen allows; a longer menu scrolls) and shrinks back after.
// With `keepWhole`, a menu that still fits the card, though not beside its
// button, slides up over the button instead of scrolling. With
// `beyondCard` (a popover such as FoamyDatePicker) it lives in the popup's
// window instead of its card and may hang past the card's edge; the card
// never grows for it.
//
// Keyboard (single cursor): open(true) from the keyboard selects the
// checked entry (the current choice; else the first), so Enter at once
// keeps what is chosen; open(false) from a click selects nothing until the
// pointer or a key moves. Up/Down/j/k/Home/End move; a long menu then scrolls the least
// that shows the entry (the wheel and hover scroll and highlight freely).
// Enter/Space/Right/l activate (Right opens a submenu), Left/h/Backspace
// leave a submenu, Esc leaves a submenu or closes, Tab closes. While open the menu has the keys and the pointer
// (hover outside does nothing, a press outside closes it), so the panel's own
// cursor stays put: add `menu.opened` to your PanelKeyCatcher's `blocked`.
// Focus returns to whatever had it when the menu opened.
//
// It closes when the anchor is hidden (popup closed, settings opened).
//
// `raised: true` (off by default) draws it on a clearer surface
// (FoamyPalette.raisedMenuFill) over a soft shadow (FoamyShadow), for a
// menu that hangs over busy content; off, it looks as it always did.
//
// `header` and `footer` (Items, null by default) sit above and below the
// entries across the menu's full width (FoamyDatePicker: a text field, a
// month); a menu with them that is taller than its room scrolls whole,
// and revealItem(item) scrolls the least that shows `item` (a field, a
// day the keys moved to). They draw their own
// padding and dividers. ↑ on the first entry emits leftTop() and ↓ on the
// last leftBottom(), with no entry highlighted, so the owner can give the
// keys to its header or footer; focusEntries(edge) takes them back (the
// first entry for -1, the last for 1). While the header or footer has the
// keys, the menu acts only on Esc and Tab (close) and swallows the rest.
QtObject {
  id: root

  property Item anchorItem: null
  default property list<QtObject> items
  property real menuWidth: FoamyStyle.menuWidth
  // A raised menu (off by default): a clearer surface
  // (FoamyPalette.raisedMenuFill) with a soft shadow under it (FoamyShadow),
  // for a menu that hangs over busy content.
  property bool raised: false
  readonly property color fill: raised ? FoamyPalette.raisedMenuFill : FoamyPalette.menuFill
  // The most menu a card grows for; past it the menu scrolls.
  property real maxGrowHeight: FoamyStyle.rowHeight * 9
  // A menu that fits the card but neither below nor above its button (the
  // card can't grow enough) slides up over the button instead of scrolling.
  property bool keepWhole: false
  // A popover: the menu lives in the popup's window, not its card, and may
  // hang past the card's edge (a FoamyPopup's window covers the screen), so
  // the card never grows for it. keepWhole then works within the window.
  property bool beyondCard: false
  // Where the overlay lives; found from anchorItem (the popup card, else the
  // window's root item) when null.
  property Item host: null
  property bool mirrored: FoamyI18n.rightToLeft
  property Item header: null
  property Item footer: null
  readonly property bool opened: _opened
  // The highlighted entry of the shown level (-1: none).
  readonly property int currentIndex: _index
  // The shown level's entries (FoamyMenuItem; a submenu adds a Back entry first).
  readonly property var entries: _entries
  readonly property bool inSubmenu: _parentEntry !== null
  readonly property Item panel: menuPanel
  readonly property Item overlayItem: _overlay

  signal aboutToOpen
  signal closed
  signal leftTop
  signal leftBottom

  property bool _opened: false
  property int _index: -1
  property var _parentEntry: null
  property Item _hostItem: null
  property Item _reserveHolder: null
  // A popover's FoamyPopup body (foamyPopupOpen, foamyPopoverInsets), or null.
  property var _popup: null
  // Whether the card grows for this open: decided when it opens and again
  // when a submenu or another level shows (entries laid out first), and
  // never taken back while open, so the card doesn't jump down and up.
  property bool _grow: false
  property real _reserved: 0
  property Item _restoreFocus: null

  readonly property var _entries: {
    var level = _parentEntry ? _parentEntry.items : items
    var out = []
    if (_parentEntry)
      out.push(_back)
    var lastSeparator = true
    for (var i = 0; i < level.length; i++) {
      var entry = level[i]
      if (!entry || entry.visible === false)
        continue
      if (entry.separator) {
        if (lastSeparator)
          continue
        lastSeparator = true
      } else {
        lastSeparator = false
      }
      out.push(entry)
    }
    while (out.length && out[out.length - 1].separator)
      out.pop()
    return out
  }

  function selectable(i) {
    var entry = _entries[i]
    return !!entry && !entry.separator && entry.enabled !== false
  }

  function open(keyboard) {
    if (!anchorItem)
      return
    var host = root.host || (beyondCard ? _windowRoot() : _findHost())
    if (!host)
      return
    aboutToOpen()
    _hostItem = host
    _parentEntry = null
    var window = anchorItem.Window.window
    _restoreFocus = window ? window.activeFocusItem : null
    _index = -1
    _opened = true
    _reserveHolder = null
    _popup = null
    // The popup, through a popover this one hangs from (its overlay
    // forwards it).
    for (let item = beyondCard ? anchorItem : null; item && !_popup; item = item.parent)
      if ("foamyPopupOpen" in item)
        _popup = _popupOf(item)
    for (let item = beyondCard ? null : anchorItem; item; item = item.parent)
      if ("foamyMenuReserve" in item) {
        _reserveHolder = item
        break
      }
    _grow = false
    _reserved = 0
    overlay.decideGrowth()
    if (keyboard)
      _startOnChoice()
    _overlay.place()
    // Each open starts at the top (the overlay outlives a close).
    overlay.scrollTop()
    overlay.reveal()
    overlay.focusEntryKeys()
  }
  // A FoamyPopup's body, or a popover's overlay that forwards its popup.
  function _popupOf(found) {
    return found.foamyPopupOwner !== undefined ? found.foamyPopupOwner : found
  }
  // The least scroll that shows `item` (inside the menu: its header, an
  // entry, its footer, or something in them).
  function revealItem(item) {
    if (_opened && item)
      overlay.revealSpan(item.mapToItem(overlay.content, 0, 0).y, item.height)
  }

  // From the keys: the current choice (the one checked entry of a set),
  // else the first entry. With several checked (toggles, labels) Enter
  // would turn one off, so then the first.
  function _startOnChoice() {
    const checked = []
    for (let i = 0; i < _entries.length; i++)
      if (_entries[i].checked === true && selectable(i))
        checked.push(i)
    if (checked.length === 1)
      _index = checked[0]
    else {
      _index = -1
      move(1)
    }
  }

  function close() {
    if (!_opened)
      return
    _opened = false
    _parentEntry = null
    _index = -1
    if (_reserveHolder)
      _reserveHolder.foamyMenuReserve = 0
    _reserveHolder = null
    _popup = null
    _grow = false
    _reserved = 0
    var restore = _restoreFocus
    _restoreFocus = null
    if (restore && restore.visible)
      restore.forceActiveFocus()
    closed()
  }

  function toggle(keyboard) {
    if (_opened)
      close()
    else
      open(keyboard)
  }

  // The highlight by one selectable entry; false when there is none that way.
  function move(delta) {
    var n = _entries.length
    if (n === 0) {
      _index = -1
      return false
    }
    var i = _index
    for (var step = 0; step < n; step++) {
      i = i < 0 ? (delta > 0 ? 0 : n - 1) : Math.max(0, Math.min(n - 1, i + (delta > 0 ? 1 : -1)))
      if (i === _index)
        return false
      if (selectable(i)) {
        _index = i
        overlay.reveal()
        return true
      }
      if ((delta > 0 && i === n - 1) || (delta < 0 && i === 0))
        return false
    }
    return false
  }
  // Past the first or last entry: to the header or footer, if the owner
  // takes it (leftTop/leftBottom).
  function _leave(delta) {
    if (delta < 0 ? !header : !footer)
      return
    _index = -1
    if (delta < 0)
      leftTop()
    else
      leftBottom()
  }
  // The keys back to the entries: the first (edge -1) or the last (1).
  function focusEntries(edge) {
    if (!_opened)
      return
    overlay.focusEntryKeys()
    moveTo(edge)
  }

  function moveTo(edge) {
    _index = -1
    if (edge > 0) {
      _index = _entries.length
      if (!move(-1))
        _index = -1
    } else
      move(1)
  }

  function hover(i) {
    if (selectable(i))
      _index = i
  }
  // Where the pointer last was, in the menu panel's coordinates. Rows
  // that scroll under a resting pointer (a keyboard move revealing its
  // entry, the wheel) send hover events too; only a pointer that moved
  // takes the highlight, so Enter keeps the entry the keys chose.
  property point _pointer: Qt.point(-1, -1)
  function _pointerHover(area, i) {
    var at = area.mapToItem(menuPanel, area.mouseX, area.mouseY)
    if (Math.abs(at.x - _pointer.x) < 0.5 && Math.abs(at.y - _pointer.y) < 0.5)
      return
    _pointer = at
    hover(i)
  }

  // Activate entry i (the highlighted one by default).
  function activate(i) {
    if (i === undefined)
      i = _index
    if (!selectable(i))
      return
    var entry = _entries[i]
    if (entry === _back) {
      leaveSubmenu()
      return
    }
    // A submenu opens in place on its first item (after the Back row).
    if (entry.hasSubmenu) {
      _parentEntry = entry
      overlay.decideGrowth()
      _startOnChoice()
      // Not the Back row: the submenu's own first entry or its choice.
      if (_index === 0)
        move(1)
      _overlay.place()
      overlay.reveal()
      return
    }
    close()
    entry.triggered()
  }

  function leaveSubmenu() {
    if (!_parentEntry)
      return false
    var from = _parentEntry
    // No highlight while the level changes (else the old index lights a
    // row of the new level for a frame).
    _index = -1
    _parentEntry = null
    _index = _entries.indexOf(from)
    overlay.decideGrowth()
    _overlay.place()
    overlay.reveal()
    return true
  }

  // The card: the first bordered surface (a host BorderSurface) above the
  // popup's body (the item that holds foamyMenuReserve), so a row's or a
  // button's own surface between the anchor and the body is never taken
  // for it. Outside a FoamyPopup or FoamyPopupCard: the first bordered
  // surface above the anchor, else the window's root item.
  function _findHost() {
    var inPopup = false
    for (let at = anchorItem; at && !inPopup; at = at.parent)
      inPopup = "foamyMenuReserve" in at
    var passedBody = !inPopup
    var top = null
    for (var item = anchorItem; item; item = item.parent) {
      if ("foamyMenuReserve" in item)
        passedBody = true
      if (passedBody && "borderSpec" in item && "contentBottomInset" in item)
        return item
      top = item
    }
    return top
  }

  // The popup window's root item: the top of the anchor's parents.
  function _windowRoot() {
    var top = anchorItem
    while (top && top.parent)
      top = top.parent
    return top
  }

  property FoamyMenuItem _back: FoamyMenuItem {
    text: root._parentEntry ? root._parentEntry.text : FoamyI18n.t("Back")
    iconName: "chevron-left"
  }

  property Item _overlay: FocusScope {
    id: overlay
    objectName: "foamyMenuOverlay"
    parent: root._opened ? root._hostItem : null
    visible: root._opened
    width: parent ? parent.width : 0
    height: parent ? parent.height : 0
    z: 1000
    LayoutMirroring.enabled: root.mirrored
    LayoutMirroring.childrenInherit: true

    readonly property real margin: FoamyStyle.gap
    readonly property real headerHeight: root.header ? root.header.implicitHeight : 0
    readonly property real footerHeight: root.footer ? root.footer.implicitHeight : 0
    readonly property bool framed: root.header !== null || root.footer !== null
    // A popover hanging from an item in this one finds the popup here.
    readonly property var foamyPopupOwner: root._popup
    readonly property bool foamyPopupOpen: !root._popup || root._popup.foamyPopupOpen
    readonly property real naturalHeight: headerHeight + footerHeight + list.implicitHeight + FoamyStyle.menuPadding * 2 + 2
    property real menuX: 0
    property real menuW: 0
    property real menuY: 0
    property real menuHeight: 0

    // Grow the card when the shown level, laid out now (its entries may
    // have just changed), fits neither below nor above its button in the
    // card as it is, and growing helps: the most it would grow for is more
    // than the larger room. Once grown, it stays grown while open.
    function decideGrowth() {
      var host = root._hostItem
      if (!root._reserveHolder || !host || !root.anchorItem || root._grow)
        return
      list.forceLayout()
      var b = root.anchorItem.mapToItem(host, 0, 0)
      var below = host.height - (b.y + root.anchorItem.height + FoamyStyle.gapSmall) - margin
      var above = b.y - FoamyStyle.gapSmall - margin
      root._grow = Math.min(naturalHeight, root.maxGrowHeight) > Math.max(below, above)
    }
    function place() {
      if (!root._opened || !root.anchorItem || !parent)
        return
      // In a FoamyPopup/FoamyPopupCard the card grows for the menu below its
      // button when decideGrowth() said so (by at most maxGrowHeight, up to
      // the screen); otherwise, and elsewhere, a long menu scrolls.
      // The card may still be shrinking from an earlier open: decide again
      // as it changes (only ever towards growing).
      decideGrowth()
      var holder = root._reserveHolder
      if (holder && root._grow) {
        var h0 = root.anchorItem.mapToItem(holder, 0, 0)
        // Never less than this open asked for: a shorter level doesn't
        // shrink the card under the menu.
        root._reserved = Math.max(root._reserved, h0.y + root.anchorItem.height + FoamyStyle.gapSmall + Math.min(naturalHeight, root.maxGrowHeight) + margin)
        holder.foamyMenuReserve = root._reserved
      }
      // A popover keeps off the bar's strip (FoamyPopup's insets).
      var inset = root._popup ? root._popup.foamyPopoverInsets : null
      var left = margin + (inset ? inset.left : 0)
      var right = width - margin - (inset ? inset.right : 0)
      var top = margin + (inset ? inset.top : 0)
      var bottom = height - margin - (inset ? inset.bottom : 0)
      var b = root.anchorItem.mapToItem(overlay, 0, 0)
      var w = Math.max(0, Math.min(root.menuWidth, right - left))
      var x = root.mirrored ? b.x : b.x + root.anchorItem.width - w
      menuW = w
      menuX = Math.max(left, Math.min(right - w, x))
      var below = bottom - (b.y + root.anchorItem.height + FoamyStyle.gapSmall)
      var above = b.y - FoamyStyle.gapSmall - top
      var h = naturalHeight
      if (h <= below || below >= above) {
        menuHeight = Math.max(0, Math.min(h, below))
        menuY = b.y + root.anchorItem.height + FoamyStyle.gapSmall
      } else {
        menuHeight = Math.max(0, Math.min(h, above))
        menuY = b.y - FoamyStyle.gapSmall - menuHeight
      }
      // Whole when it fits the room at all, else as much as fits, the rest
      // scrolling.
      if (root.keepWhole && menuHeight < h) {
        menuHeight = Math.max(0, Math.min(h, bottom - top))
        menuY = bottom - menuHeight
      }
    }
    // Keyboard moves keep the highlighted entry in view: the least scroll
    // that shows it, at once (Enter must never pick a hidden entry). The
    // wheel and hover don't call it, so they scroll and highlight freely.
    readonly property Item content: scroller.contentItem
    // Both stop a wheel glide too: it would write over the new place.
    function scrollTop() {
      menuWheel.scrollTo(0, false)
    }
    function reveal() {
      if (!root._opened || root._index < 0)
        return
      // A new level's rows are laid out on the next polish; place them now.
      list.forceLayout()
      var row = rows.itemAt(root._index)
      if (row)
        revealSpan(list.y + row.y, row.height)
    }
    function revealSpan(top, height) {
      var bottom = top + height
      var gliding = !isNaN(menuWheel.destination)
      var y = gliding ? menuWheel.destination : scroller.contentY
      if (top < y)
        y = top
      else if (bottom > y + scroller.height)
        y = bottom - scroller.height
      if (gliding || Math.abs(menuWheel.clamp(y) - scroller.contentY) > 0.5)
        menuWheel.scrollTo(y, false)
    }
    onWidthChanged: place()
    // The card grows after a keyboard open: keep the entry in view (only
    // while it grows for this menu, so a wheel scroll otherwise stays).
    onHeightChanged: {
      place()
      if (root._grow)
        reveal()
    }
    onNaturalHeightChanged: place()

    Connections {
      target: root.anchorItem
      ignoreUnknownSignals: true
      function onVisibleChanged() {
        if (root.anchorItem && !root.anchorItem.visible)
          root.close()
      }
    }
    Connections {
      target: root._hostItem
      ignoreUnknownSignals: true
      function onVisibleChanged() {
        if (root._hostItem && !root._hostItem.visible)
          root.close()
      }
    }
    // Beyond the card, the card's fading out doesn't hide the menu: it
    // closes as its popup closes.
    Connections {
      target: root._popup
      ignoreUnknownSignals: true
      function onFoamyPopupOpenChanged() {
        if (root._popup && !root._popup.foamyPopupOpen)
          root.close()
      }
    }

    // The entries' keys. The header or footer, when it has the keys, sends
    // what it leaves (Esc, Tab) past this to the overlay.
    Item {
      id: entryKeys
      objectName: "foamyMenuKeys"
      focus: true
      Keys.onPressed: function (event) {
        var forward = root.mirrored ? Qt.Key_Left : Qt.Key_Right
        var backward = root.mirrored ? Qt.Key_Right : Qt.Key_Left
        event.accepted = true
        switch (event.key) {
        case Qt.Key_Down:
        case Qt.Key_J:
          if (!root.move(1))
            root._leave(1)
          break
        case Qt.Key_Up:
        case Qt.Key_K:
          if (!root.move(-1))
            root._leave(-1)
          break
        case Qt.Key_Home:
          root.moveTo(-1)
          break
        case Qt.Key_End:
          root.moveTo(1)
          break
        case Qt.Key_Return:
        case Qt.Key_Enter:
        case Qt.Key_Space:
          root.activate()
          break
        case Qt.Key_L:
        case forward:
          if (root.selectable(root._index) && root._entries[root._index].hasSubmenu)
            root.activate()
          break
        case Qt.Key_H:
        case Qt.Key_Backspace:
        case backward:
          root.leaveSubmenu()
          break
        case Qt.Key_Escape:
          if (!root.leaveSubmenu())
            root.close()
          break
        default:
          event.accepted = false
        }
      }
    }
    function focusEntryKeys() {
      entryKeys.forceActiveFocus()
    }
    Keys.onPressed: function (event) {
      if (event.key === Qt.Key_Escape || event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab)
        root.close()
      // The menu has the keys while it is open.
      event.accepted = true
    }

    // Outside the menu: a press closes it, hover reaches nothing below.
    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: Qt.AllButtons
      onPressed: function (mouse) {
        mouse.accepted = true
        root.close()
      }
      onWheel: function (wheel) {
        wheel.accepted = true
      }
    }

    FoamyShadow {
      objectName: "foamyMenuShadow"
      visible: root.raised
      LayoutMirroring.enabled: false
      x: menuPanel.x
      y: menuPanel.y
      width: menuPanel.width
      height: menuPanel.height
      radius: menuPanel.radius
    }
    Rectangle {
      id: menuPanel
      objectName: "foamyMenuPanel"
      // Place with x even under mirroring: menuX is already resolved.
      LayoutMirroring.enabled: false
      x: overlay.menuX
      y: overlay.menuY
      width: overlay.menuW
      height: overlay.menuHeight
      radius: FoamyStyle.radius
      color: root.fill
      border.width: FoamyStyle.borderWidth
      border.color: FoamyPalette.menuBorder
      clip: true
      Accessible.role: Accessible.PopupMenu
      Accessible.name: root._parentEntry ? root._parentEntry.text : ""

      // Swallow presses between rows so they don't close the menu.
      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onWheel: function (wheel) {
          wheel.accepted = false
        }
      }

      Flickable {
        id: scroller
        objectName: "foamyMenuScroller"
        anchors.fill: parent
        // With a header or footer, they scroll with the entries, edge to
        // edge: a menu taller than its room (a short screen) still reaches
        // all of it.
        anchors.margins: overlay.framed ? FoamyStyle.borderWidth : FoamyStyle.menuPadding + FoamyStyle.borderWidth
        // Scrolled, the content stays inside the panel's border.
        clip: overlay.framed
        contentWidth: width
        contentHeight: overlay.framed ? footerHolder.y + footerHolder.height : list.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        LayoutMirroring.enabled: root.mirrored
        LayoutMirroring.childrenInherit: true

        Column {
          id: list
          x: overlay.framed ? FoamyStyle.menuPadding : 0
          y: overlay.framed ? overlay.headerHeight + FoamyStyle.menuPadding : 0
          width: scroller.width - x * 2
          Repeater {
            id: rows
            model: root._entries
            Item {
              id: row
              required property var modelData
              required property int index
              readonly property bool separator: !!modelData.separator
              readonly property bool current: root._index === index
              readonly property bool usable: !separator && modelData.enabled !== false
              readonly property bool isBack: modelData === root._back
              width: list.width
              height: separator ? FoamyStyle.gap + 1 : FoamyStyle.rowHeight
              objectName: "foamyMenuRow"
              Accessible.role: separator ? Accessible.Separator : Accessible.MenuItem
              Accessible.name: separator ? "" : String(modelData.text || "") + (modelData.detail ? ", " + modelData.detail : "")
              Accessible.onPressAction: root.activate(index)

              Rectangle {
                visible: row.separator
                anchors.verticalCenter: parent.verticalCenter
                x: FoamyStyle.gapSmall
                width: parent.width - FoamyStyle.gapSmall * 2
                height: 1
                color: FoamyPalette.divider
              }
              Rectangle {
                visible: !row.separator
                anchors.fill: parent
                radius: FoamyStyle.innerRadius(FoamyStyle.radius, FoamyStyle.menuPadding / 2)
                color: row.current && row.usable ? (row.modelData.destructive ? Qt.alpha(Commons.Color.urgent, 0.14) : FoamyPalette.hoverFill) : "transparent"
                Behavior on color {
                  ColorAnimation {
                    duration: FoamyMotion.hover
                  }
                }
              }
              Row {
                visible: !row.separator
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: FoamyStyle.rowPadding
                anchors.rightMargin: FoamyStyle.rowPadding
                anchors.verticalCenter: parent.verticalCenter
                spacing: FoamyStyle.rowPadding
                opacity: row.usable || row.separator ? 1 : FoamyStyle.disabledOpacity
                readonly property color tone: row.modelData.destructive && row.current ? FoamyPalette.onSurface(Commons.Color.urgent, Qt.tint(root.fill, Qt.alpha(Commons.Color.urgent, 0.14))) : FoamyPalette.text
                FoamyIcon {
                  name: row.modelData.iconName || "settings"
                  visible: !!row.modelData.iconName
                  width: FoamyStyle.iconSize
                  height: width
                  anchors.verticalCenter: parent.verticalCenter
                  color: row.modelData.iconColor && row.modelData.iconColor.a > 0 ? row.modelData.iconColor : parent.tone
                  Accessible.ignored: true
                }
                Text {
                  width: parent.width - FoamyStyle.iconSize - parent.spacing - (detailText.visible ? detailText.width + parent.spacing : 0) - (trailingIcon.visible ? trailingIcon.width + parent.spacing : 0)
                  anchors.verticalCenter: parent.verticalCenter
                  text: String(row.modelData.text || "")
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  horizontalAlignment: Text.AlignLeft
                  color: parent.tone
                  font.family: FoamyStyle.fontFamily
                  font.pixelSize: FoamyStyle.font.body
                  font.weight: row.isBack ? Font.DemiBold : Font.Normal
                }
                Text {
                  id: detailText
                  visible: text !== ""
                  width: Math.min(implicitWidth, parent.width / 2)
                  anchors.verticalCenter: parent.verticalCenter
                  text: String(row.modelData.detail || "")
                  textFormat: Text.PlainText
                  elide: Text.ElideRight
                  color: FoamyPalette.secondaryText
                  font.family: FoamyStyle.fontFamily
                  font.pixelSize: FoamyStyle.font.bodySmall
                  Accessible.ignored: true
                }
                FoamyIcon {
                  id: trailingIcon
                  visible: !row.isBack && (row.modelData.hasSubmenu || row.modelData.checked === true)
                  name: row.modelData.hasSubmenu ? "chevron-right" : "check"
                  width: FoamyStyle.iconSize
                  height: width
                  anchors.verticalCenter: parent.verticalCenter
                  color: row.modelData.hasSubmenu ? FoamyPalette.secondaryText : Commons.Color.accent
                  Accessible.ignored: true
                }
              }
              MouseArea {
                anchors.fill: parent
                enabled: !row.separator
                hoverEnabled: true
                cursorShape: row.usable ? Qt.PointingHandCursor : Qt.ArrowCursor
                onEntered: root._pointerHover(this, row.index)
                onPositionChanged: root._pointerHover(this, row.index)
                onClicked: root.activate(row.index)
              }
            }
          }
        }
        Item {
          id: headerHolder
          objectName: "foamyMenuHeader"
          LayoutMirroring.enabled: root.mirrored
          LayoutMirroring.childrenInherit: true
          width: scroller.width
          height: overlay.headerHeight
          children: root.header ? [root.header] : []
          onWidthChanged: if (root.header)
            root.header.width = width
          onChildrenChanged: if (root.header)
            root.header.width = width
        }
        Item {
          id: footerHolder
          objectName: "foamyMenuFooter"
          LayoutMirroring.enabled: root.mirrored
          LayoutMirroring.childrenInherit: true
          y: list.y + list.implicitHeight + FoamyStyle.menuPadding
          width: scroller.width
          height: overlay.footerHeight
          children: root.footer ? [root.footer] : []
          onWidthChanged: if (root.footer)
            root.footer.width = width
          onChildrenChanged: if (root.footer)
            root.footer.width = width
        }
      }
      FoamyWheelScroll {
        id: menuWheel
        target: scroller
      }
    }
  }
}
