pragma ComponentBehavior: Bound
import QtQuick
import "kit"
import "kit/FoamyPrefs.js" as Prefs
import "Model.js" as Model
import "kit/FoamyCalendar.js" as Calendar
import "Preferences.js" as Schema

// The clock's settings, on the shared foamy settings page. Every change
// saves at once through save(key, value) (BarWidget queues the writes).
FoamySettingsPage {
  id: root

  property var settings: ({})
  property bool formatsOpen: false
  // The FoamyPrefsQueue behind save(): each dropdown is linked to it with its
  // key, so a pick the queue refuses gives way to the saved value at once.
  property FoamyPrefsQueue queue: null
  signal save(string key, var value)

  function current(key) {
    return Prefs.value(Schema.fields, root.settings, key)
  }
  function label(key) {
    return FoamyI18n.t(Schema.field(key).label)
  }
  function releaseFieldFocus(safeField) {
    // A FocusScope hands active focus straight back to its focused child
    // unless the editor drops focus first (same as FoamyClickAway.releaseKeys).
    safeField.editorItem.focus = false
    root.forceActiveFocus()
  }
  // "" follows the Omarchy language's date locale.
  readonly property string followLabel: FoamyI18n.t("Omarchy language")
  readonly property var dateLocale: Qt.locale(Schema.localeName(root.current("locale"), FoamyI18n.formatLocale))

  function formatOptions(key) {
    var vertical = key.indexOf("vertical") === 0
    var formats = Model.clockFormatRing(Schema.field(key).defaultValue, "", Model.clockFormats(vertical))
    var example = new Date(2030, 8, 25, 14, 35, 42)
    return formats.map(function (format) {
      var preview = root.dateLocale.toString(example, format.replace(/ww/g, Model.isoWeekLiteral(Calendar.isoWeek(2030, 8, 25))))
      return {
        value: format,
        label: preview.replace(/\n/g, " · ")
      }
    })
  }

  // A preset dropdown with a "Custom" editor mode (never a stored value).
  component PresetField: Column {
    id: field
    required property string key
    property var presets: []
    property bool glyphLabels: false
    property string placeholder: ""
    property string hint: ""
    property bool customSelected: false
    // Short presets (locales) are a row; format previews stay full width.
    property bool compact: false
    property bool dirty: false
    // Why the schema refused the last draft ("" when it did not). A refused
    // draft never reaches the save queue, which would only report it at the
    // top of the page while the editor went on showing it as if in use.
    property string problem: ""
    readonly property var value: root.current(key)
    readonly property bool customMode: customSelected || !presets.some(function (o) {
      return o.value === field.value
    })
    width: parent ? parent.width : 0
    spacing: FoamyStyle.gapSmall

    // The editor shows the saved value again, and follows it as before.
    function showSaved() {
      dirty = false
      editor.text = Qt.binding(function () {
        return Schema.displayValue(field.key, field.value)
      })
    }

    function saveFailed() {
      if (!dirty)
        showSaved()
    }

    Connections {
      target: root.queue
      function onFailed(failedKey) {
        if (failedKey === field.key)
          field.saveFailed()
      }
    }

    FoamyDropdown {
      width: parent.width
      compact: field.compact
      label: root.label(field.key)
      labelDelegate: field.glyphLabels ? glyphLabel : null
      value: field.customMode ? "__custom" : String(field.value)
      queue: root.queue
      queueKey: field.key
      options: field.presets.concat([
        {
          value: "__custom",
          label: FoamyI18n.t("Custom")
        }
      ])
      onChanged: function (next) {
        field.customSelected = next === "__custom"
        if (field.customSelected)
          Qt.callLater(function () {
            editor.focusInput()
            editor.selectAll()
          })
        else if (next !== field.value)
          root.save(field.key, next)
      }
    }
    SafeTextField {
      id: editor
      visible: field.customMode
      width: parent.width
      text: Schema.displayValue(field.key, field.value)
      placeholderText: field.placeholder
      translate: FoamyI18n.t
      Accessible.name: root.label(field.key)
      onTextEdited: {
        field.dirty = true
        field.problem = ""
      }
      onKeyPressed: function (event) {
        if (event.key === Qt.Key_Escape) {
          field.dirty = false
          field.problem = ""
          editor.pasteError = ""
          field.customSelected = false
          field.showSaved()
          root.releaseFieldFocus(editor)
          event.accepted = true
        }
      }
      onEditingFinished: {
        if (!visible || !field.dirty)
          return
        var next = Schema.parseValue(field.key, text)
        // The rules of the field and the save queue, as FoamyTextSettingField
        // has them: Enter keeps a refused draft to fix, a focus move shows the
        // saved value again; the error stays until the next edit.
        field.problem = Prefs.problem(Schema.fields, field.key, next)
        if (field.problem !== "") {
          if (!inputActiveFocus)
            field.showSaved()
          return
        }
        field.dirty = false
        if (next !== field.value)
          root.save(field.key, next)
      }
      // Hidden (a preset picked, the page left), the editor drops its draft
      // unsaved: shown again, it has the saved value and no error.
      onVisibleChanged: if (!visible) {
        field.problem = ""
        field.showSaved()
      }
    }
    Text {
      // A refused draft, else a refused paste (too large, timed out, not
      // plain text): SafeTextField sets pasteError but draws nothing itself.
      readonly property string message: field.problem !== "" ? FoamyI18n.t(field.problem) : (editor.pasteError !== "" ? FoamyI18n.t(editor.pasteError) : "")
      visible: message !== ""
      width: parent.width
      text: message
      textFormat: Text.PlainText
      horizontalAlignment: Text.AlignLeft
      wrapMode: Text.WordWrap
      color: FoamyPalette.onSurface(FoamyPalette.error)
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.caption
      Accessible.role: Accessible.AlertMessage
      Accessible.name: message
    }
    Text {
      visible: field.customMode && field.hint !== ""
      width: parent.width
      text: field.hint
      textFormat: Text.PlainText
      horizontalAlignment: Text.AlignLeft
      wrapMode: Text.WordWrap
      color: FoamyPalette.mutedText
      font.family: FoamyStyle.fontFamily
      font.pixelSize: FoamyStyle.font.caption
    }
  }

  Component {
    id: glyphLabel
    ClockFormatLabel {}
  }

  FoamySettingsSection {
    width: parent.width
    title: FoamyI18n.t("Display")
    enabled: !root.saving

    PresetField {
      key: "locale"
      compact: true
      presets: [
        {
          value: "",
          label: root.followLabel
        },
        {
          value: "nb_NO",
          label: "Norsk bokmål"
        },
        {
          value: "nn_NO",
          label: "Norsk nynorsk"
        },
        {
          value: "en_GB",
          label: "English (UK)"
        },
        {
          value: "en_US",
          label: "English (US)"
        }
      ]
      placeholder: FoamyI18n.t("Locale code, e.g. de_DE")
    }
    FoamyDropdown {
      width: parent.width
      compact: true
      label: root.label("weekStartDay")
      value: String(root.current("weekStartDay"))
      queue: root.queue
      queueKey: "weekStartDay"
      // Options are locale, monday … sunday; index % 7 is Locale.Monday … Locale.Sunday (0).
      options: Schema.field("weekStartDay").options.map(function (day, index) {
        if (day === "locale")
          return {
            value: day,
            label: FoamyI18n.t("Date locale default")
          }
        return {
          value: day,
          label: root.dateLocale.standaloneDayName(index % 7, Locale.LongFormat)
        }
      })
      onChanged: function (next) {
        root.save("weekStartDay", next)
      }
    }
    FoamyDropdown {
      width: parent.width
      compact: true
      label: root.label("timeFormat")
      value: String(root.current("timeFormat"))
      queue: root.queue
      queueKey: "timeFormat"
      options: [
        {
          value: "24-hour",
          label: FoamyI18n.t("24-hour")
        },
        {
          value: "12-hour",
          label: FoamyI18n.t("12-hour")
        }
      ]
      onChanged: function (next) {
        root.save("timeFormat", next)
      }
    }
    FoamyToggle {
      width: parent.width
      label: root.label("showSeconds")
      description: FoamyI18n.t("The bar shows seconds when its format has them")
      checked: root.current("showSeconds") === true
      onClicked: root.save("showSeconds", !checked)
    }
    FoamyToggle {
      width: parent.width
      label: root.label("showTimeZone")
      checked: root.current("showTimeZone") === true
      onClicked: root.save("showTimeZone", !checked)
    }
  }

  // Opening the bar formats scrolls them into view.
  onFormatsOpenChanged: if (formatsOpen)
    root.ensureVisible(formatsSection)

  FoamySettingsSection {
    id: formatsSection
    width: parent.width
    enabled: !root.saving

    FoamyAction {
      iconName: root.formatsOpen ? "chevron-down" : "chevron-right"
      label: FoamyI18n.t("Bar formats")
      foreground: FoamyPalette.secondaryText
      focusable: true
      onClicked: root.formatsOpen = !root.formatsOpen
    }
    Repeater {
      model: root.formatsOpen ? ["format", "formatAlt", "verticalFormat", "verticalFormatAlt"] : []
      PresetField {
        required property string modelData
        key: modelData
        presets: root.formatOptions(modelData)
        glyphLabels: modelData === "format" || modelData === "formatAlt"
        hint: modelData.indexOf("vertical") === 0 ? FoamyI18n.t("Use \\n for a line break") : ""
      }
    }
  }

  FoamySettingsSection {
    width: parent.width
    title: FoamyI18n.t("Agenda")
    enabled: !root.saving

    FoamyToggle {
      width: parent.width
      label: root.label("agendaEnabled")
      checked: root.current("agendaEnabled") === true
      onClicked: root.save("agendaEnabled", !checked)
    }
    FoamyDropdown {
      visible: root.current("agendaEnabled") === true
      width: parent.width
      compact: true
      label: root.label("agendaRefreshMinutes")
      value: String(root.current("agendaRefreshMinutes"))
      queue: root.queue
      queueKey: "agendaRefreshMinutes"
      options: Schema.refreshOptions(root.current("agendaRefreshMinutes")).map(function (minutes) {
        return {
          value: String(minutes),
          label: minutes % 60 === 0 ? FoamyI18n.tn("%1 hours", minutes / 60) : FoamyI18n.tn("%1 minutes", minutes)
        }
      })
      onChanged: function (next) {
        root.save("agendaRefreshMinutes", Number(next))
      }
    }
    FoamyDropdown {
      visible: root.current("agendaEnabled") === true
      width: parent.width
      compact: true
      label: root.label("agendaMonthsAhead")
      value: String(root.current("agendaMonthsAhead"))
      queue: root.queue
      queueKey: "agendaMonthsAhead"
      options: [0, 1, 2, 3, 4, 5, 6].map(function (months) {
        return {
          value: String(months),
          label: months === 0 ? FoamyI18n.t("None") : FoamyI18n.tn("%1 months", months)
        }
      })
      onChanged: function (next) {
        root.save("agendaMonthsAhead", Number(next))
      }
    }
    FoamyToggle {
      visible: root.current("agendaEnabled") === true
      width: parent.width
      label: root.label("agendaBackgroundRefresh")
      checked: root.current("agendaBackgroundRefresh") === true
      onClicked: root.save("agendaBackgroundRefresh", !checked)
    }
    FoamyTextSettingField {
      id: calendarAppField
      width: parent.width
      label: root.label("calendarApp")
      value: String(root.current("calendarApp"))
      placeholderText: "gnome-calendar"
      // The schema's check: a refused name stays a draft with its error here,
      // instead of reaching the save queue and staying on screen unsaved.
      validate: function (text) {
        return Prefs.valid(Schema.fields, "calendarApp", text)
      }
      onCommitted: function (next) {
        root.save("calendarApp", next)
      }
      Connections {
        target: root.queue
        function onFailed(failedKey) {
          if (failedKey === "calendarApp")
            calendarAppField.saveFailed()
        }
      }
      Connections {
        target: calendarAppField.field
        function onKeyPressed(event) {
          if (event.key === Qt.Key_Escape) {
            calendarAppField.cancelEdit()
            calendarAppField.field.pasteError = ""
            root.releaseFieldFocus(calendarAppField.field)
            event.accepted = true
          }
        }
      }
    }
    FoamyToggle {
      visible: root.current("agendaEnabled") === true
      width: parent.width
      label: root.label("showEventLocations")
      checked: root.current("showEventLocations") === true
      onClicked: root.save("showEventLocations", !checked)
    }
  }
}
