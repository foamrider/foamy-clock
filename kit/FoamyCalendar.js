.pragma library
// foamy-kit 0.20.0 7a1e58052d25d14c82aa3b4faa831865932d6cdaf209d925e42d230725aeb0f1 — do not edit; change foamy-kit and run sync

// Day keys and month grids for calendars (FoamyCalendarGrid, a plugin's
// own date math). Locale- and Qt-free, so node tests load it through
// kit/node-loader.cjs; names of months and weekdays come from Qt.locale().
//
//   import "kit/FoamyCalendar.js" as Calendar
//   Calendar.dateKey(2026, 11, 18)          // "2026-12-18" (month 0-based, as Date)
//   Calendar.parseKey("2026-12-18")         // {year: 2026, month: 11, day: 18}, null if not a real day
//   Calendar.addDays("2026-12-31", 1)       // "2027-01-01"
//   Calendar.monthGrid(2026, 11, 1, today)  // six weeks of seven days from Monday
//
// A key is "yyyy-MM-dd" for a day in the local calendar: compare and sort
// keys as strings. Weekdays are 0 (Sunday) … 6 (Saturday), as Date.getDay()
// and QML's Locale.Sunday … Locale.Saturday, so a locale's firstDayOfWeek
// passes straight in. A week start or month out of range throws: parse a
// setting before it gets here.

var MS_PER_DAY = 86400000

function pad2(value) {
  return (value < 10 ? "0" : "") + value
}

function dateKey(year, month, day) {
  var date = new Date(year, month, day)
  return date.getFullYear() + "-" + pad2(date.getMonth() + 1) + "-" + pad2(date.getDate())
}

function keyForDate(date) {
  return dateKey(date.getFullYear(), date.getMonth(), date.getDate())
}

// {year, month (0-based), day} of a key, or null when it isn't one or names
// no real day ("2026-02-30").
function parseKey(key) {
  var match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(typeof key === "string" ? key : "")
  if (!match)
    return null
  var year = Number(match[1]), month = Number(match[2]) - 1, day = Number(match[3])
  var date = new Date(year, month, day)
  if (date.getFullYear() !== year || date.getMonth() !== month || date.getDate() !== day)
    return null
  return {
    year: year,
    month: month,
    day: day
  }
}

function checkedKey(key) {
  var parts = parseKey(key)
  if (!parts)
    throw new Error("FoamyCalendar: not a day key: " + JSON.stringify(key))
  return parts
}

function addDays(key, days) {
  var parts = checkedKey(key)
  return dateKey(parts.year, parts.month, parts.day + days)
}

function checkedWeekStart(weekStart) {
  if (!(weekStart >= 0 && weekStart <= 6 && Math.floor(weekStart) === weekStart))
    throw new Error("FoamyCalendar: week start must be 0 (Sunday) to 6, not " + JSON.stringify(weekStart))
  return weekStart
}

// The seven weekdays in the order a week starting on `weekStart` shows them.
function weekdayOrder(weekStart) {
  var start = checkedWeekStart(weekStart)
  var out = []
  for (var i = 0; i < 7; i++)
    out.push((start + i) % 7)
  return out
}

// ISO-8601 week number: the week owning the Thursday of the date's
// Monday-based week.
function isoWeek(year, month, day) {
  var date = new Date(Date.UTC(year, month, day))
  var weekday = date.getUTCDay() || 7
  date.setUTCDate(date.getUTCDate() + 4 - weekday)
  var yearStart = new Date(Date.UTC(date.getUTCFullYear(), 0, 1))
  return Math.ceil(((date.getTime() - yearStart.getTime()) / MS_PER_DAY + 1) / 7)
}

function stepMonth(year, month, delta) {
  var target = new Date(year, month + delta, 1)
  return {
    year: target.getFullYear(),
    month: target.getMonth()
  }
}

function weekOf(start) {
  var days = []
  var thursday = null
  var cursor = new Date(start.getFullYear(), start.getMonth(), start.getDate())
  for (var d = 0; d < 7; d++) {
    var weekday = cursor.getDay()
    var day = {
      key: keyForDate(cursor),
      year: cursor.getFullYear(),
      month: cursor.getMonth(),
      day: cursor.getDate(),
      weekday: weekday,
      weekend: weekday === 0 || weekday === 6
    }
    if (weekday === 4)
      thursday = day
    days.push(day)
    cursor.setDate(cursor.getDate() + 1)
  }
  return {
    days: days,
    thursday: thursday
  }
}

// Always six weeks of seven days, so a calendar keeps one height in every
// month. Each week: {week (ISO number of its Thursday, the only number that
// holds for every week start), days}; each day: {key, year, month, day,
// weekday, weekend, inMonth, today}.
function monthGrid(year, month, weekStart, todayKey) {
  if (!(month >= 0 && month <= 11 && Math.floor(month) === month) || Math.floor(year) !== year)
    throw new Error("FoamyCalendar: no month " + JSON.stringify([year, month]))
  var start = checkedWeekStart(weekStart)
  var leading = (new Date(year, month, 1).getDay() - start + 7) % 7
  var first = new Date(year, month, 1 - leading)
  var weeks = []
  for (var w = 0; w < 6; w++) {
    var week = weekOf(new Date(first.getFullYear(), first.getMonth(), first.getDate() + w * 7))
    for (var i = 0; i < 7; i++) {
      var day = week.days[i]
      day.inMonth = day.month === month && day.year === year
      day.today = day.key === todayKey
    }
    weeks.push({
      week: isoWeek(week.thursday.year, week.thursday.month, week.thursday.day),
      days: week.days
    })
  }
  return weeks
}

if (typeof module !== "undefined")
  module.exports = {
    dateKey: dateKey,
    keyForDate: keyForDate,
    parseKey: parseKey,
    addDays: addDays,
    weekdayOrder: weekdayOrder,
    isoWeek: isoWeek,
    stepMonth: stepMonth,
    monthGrid: monthGrid
  }
