"""Drive the real bridge CLI with a synthetic worker and the scheduler test's wall clock."""

from datetime import datetime
import importlib.util
import json
import os
from pathlib import Path
import sys

helper_path = Path(__file__).resolve().parents[1] / "calendar-events.py"
spec = importlib.util.spec_from_file_location("calendar_events", helper_path)
assert spec and spec.loader
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
case = json.loads(os.environ["CLOCK_TEST_CASE"])


class FixedDateTime(datetime):
    @classmethod
    def now(cls, tz=None):
        return cls.fromtimestamp(case["nowMs"] / 1000, tz)


def worker(command, **_):
    start, end = (
        bridge.date.fromisoformat(command[command.index(key) + 1]) for key in ("--range-start", "--range-end")
    )
    month = bridge.MonthBuilder(start, end)
    event = {
        "id": "test:1",
        "title": case["title"],
        "calendar": "Test",
        "color": "#aabbcc",
        "location": "",
        "allDay": True,
        "start": 0,
        "end": 0,
        "startDate": str(start),
        "endDate": str(end),
    }
    month.add(event, [str(start)])
    month.payload["updatedAt"] = case["nowMs"] // 1000
    for day in month.payload["dates"].values():
        day["updatedAt"] = month.payload["updatedAt"]
    print("worker", file=sys.stderr)
    return month.finish()


bridge.datetime = FixedDateTime
bridge.run_bounded_worker = worker
raise SystemExit(bridge.main())
