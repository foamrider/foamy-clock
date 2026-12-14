// foamy-kit 0.20.0 fd3489307ef9826dba6ff46f504d649856bb639c4864768640aabf404263516e — do not edit; change foamy-kit and run sync
import QtQuick

// The root of a FoamyCalendarGrid `dayOverlay`: an Item over one day cell,
// filling it; `day` is that day of FoamyCalendar.monthGrid ({key, year,
// month, day, weekday, weekend, inMonth, today}), set by the grid.
Item {
  property var day: null
}
