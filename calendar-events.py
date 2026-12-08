#!/usr/bin/env python3
"""Bounded Evolution agenda worker, cache and JSON-lines bridge for the shell.

Python on purpose (foamy-kit DESIGN.md, "Native helpers"): libecal through
GObject introspection does the recurrence and time-zone expansion. The
Evolution D-Bus API is private, versioned, and returns master events only.
"""

from __future__ import annotations

import argparse
import contextlib
from concurrent.futures import ThreadPoolExecutor
import ctypes
from datetime import date, datetime, time, timedelta
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import selectors
import signal
import subprocess
import sys
import tempfile
import time as monotonic_time
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

DEFAULT_COLOR = ""
UNTITLED_EVENT = "Untitled event"
CACHE_VERSION = 3
MAX_QUERY_DAYS = 42
MAX_EVENTS = 100
MAX_SOURCES = 32
MAX_OCCURRENCES = 2048
# The lookups of moved occurrences have a bound of their own, so that
# MAX_OCCURRENCES still counts the expansion only. It bounds their work: the
# components read per calendar, each lookup counting one more. EDS hands a
# lookup's components over whole, so the worker's memory limit and deadline,
# not this bound, limit the transfer.
MAX_LOOKUP_COMPONENTS = 4096
MAX_RESPONSE_BYTES = 256 * 1024
MAX_MONTH_EVENTS = 1000
MAX_MONTH_BYTES = 2 * 1024 * 1024
MAX_CACHE_BYTES = 8 * 1024 * 1024
MAX_CACHE_ENTRIES = 8
CACHE_LOCK_SECONDS = 2.0
WORKER_MEMORY_BYTES = 512 * 1024 * 1024
WORKER_SECONDS = 45
PR_SET_PDEATHSIG = 1
TEXT_LIMITS = {"title": 256, "location": 128, "calendar": 80}
TEXT_CONTROLS = str.maketrans({chr(code): " " for code in range(32)})


def normalize_color(value: object) -> str:
    text = str(value or "")[:64].strip()
    if re.fullmatch(r"#[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?", text):
        return text.lower()
    match = re.fullmatch(r"rgb\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})\s*\)", text)
    return "#" + "".join(f"{min(255, int(c)):02x}" for c in match.groups()) if match else DEFAULT_COLOR


def clean_text(value: object, fallback: str = "", limit: int = 256) -> str:
    raw = str(value or "")
    # Slice before split: whitespace-heavy remote fields must not allocate a list
    # proportional to their original length. GI allocations have a process cap.
    # Control bytes would otherwise expand to six-byte JSON escapes and can
    # also render invisibly. Normalize them within the already bounded slice.
    text = " ".join(raw[:limit].translate(TEXT_CONTROLS).split())
    if len(raw) > limit:
        text = text[: limit - 1] + "…"
    return text or fallback


def stable_id(value: str) -> str:
    digest = hashlib.sha256()
    for offset in range(0, len(value), 4096):
        digest.update(value[offset : offset + 4096].encode("utf-8"))
    return digest.hexdigest()[:32]


def ical_date(value: Any) -> date:
    return date(value.get_year(), value.get_month(), value.get_day())


def unix_timestamp(value: Any, fallback_timezone: Any) -> int:
    return int(value.as_timet_with_zone(value.get_timezone() or fallback_timezone))


def zone_from_file(path: Path) -> Any:
    """A zone from a TZif file, keyed by its IANA name when it lives under zoneinfo/."""
    resolved = path.resolve()
    match = re.search(r"/zoneinfo/(.+)$", str(resolved))
    with open(resolved, "rb") as handle:
        return ZoneInfo.from_file(handle, key=match.group(1) if match else str(resolved))


def local_timezone() -> Any:
    """The session's zone: TZ (IANA name, ':name' or an absolute TZif path), else /etc/localtime.

    Never raises: an unusable TZ falls back to /etc/localtime, and an unreadable
    /etc/localtime to UTC, so the bridge can always answer the shell.
    """
    value = os.environ.get("TZ", "").removeprefix(":")
    if value:
        try:
            return zone_from_file(Path(value)) if value.startswith("/") else ZoneInfo(value)
        except (OSError, ValueError, ZoneInfoNotFoundError):
            pass
    try:
        return zone_from_file(Path("/etc/localtime"))
    except (OSError, ValueError):
        return ZoneInfo("UTC")


def ical_timezone(ical: Any, zone: Any) -> Any:
    """libical's built-in zone for an IANA key, or None (EDS then keeps its own default)."""
    key = getattr(zone, "key", None) or ""
    if not key or key.startswith("/"):
        return None
    try:
        return ical.Timezone.get_builtin_timezone(key)
    except Exception:
        return None


def overlaps(event: dict[str, Any], day: date, timezone: Any) -> bool:
    if event["allDay"]:
        return event["startDate"] <= day.isoformat() < event["endDate"]
    start = datetime.combine(day, time.min, timezone).timestamp()
    end = datetime.combine(day + timedelta(days=1), time.min, timezone).timestamp()
    return event["start"] < end and max(event["start"] + 1, event["end"]) > start


def event_order(event: dict[str, Any]) -> tuple:
    return (
        not event["allDay"],
        event["startDate"] if event["allDay"] else event["start"],
        event["title"].casefold(),
        event["id"],
    )


def base_payload(start: date, end: date, state: str = "missing") -> dict[str, Any]:
    """A month view: every event once, and per date the indices of its events."""
    return {
        "kind": "month",
        "date": start.isoformat(),
        "rangeEnd": end.isoformat(),
        "state": state,
        "events": [],
        "selectedCalendars": 0,
        "updatedAt": 0,
        "cached": state == "missing",
        "complete": state == "ok",
        "dates": {
            (start + timedelta(days=i)).isoformat(): {
                "events": [],
                "state": state,
                "complete": state == "ok",
                "updatedAt": 0,
                "cached": state == "missing",
            }
            for i in range((end - start).days)
        },
    }


class MonthBuilder:
    """Store each occurrence once, with bounded per-day references and bytes."""

    def __init__(self, start: date, end: date):
        self.payload = base_payload(start, end, "ok")
        self.indices: dict[bytes, int] = {}
        self.event_bytes = 0

    def incomplete(self, keys, state="partial"):
        for key in keys:
            self.payload["dates"][key].update(state=state, complete=False)

    def add(self, event, keys, shortened=False):
        available = []
        encoded = encode(event)
        # A partial refresh may retain an older revision on one date while
        # another date has fresh fields for the same spanning occurrence.
        identity = hashlib.sha256(encoded).digest()
        index = self.indices.get(identity)
        for key in keys:
            day = self.payload["dates"][key]
            if index is not None and index in day["events"]:
                continue
            if len(day["events"]) >= MAX_EVENTS:
                self.incomplete([key])
            else:
                available.append(key)
        if not available:
            return
        if index is None:
            size = len(encoded) + 1
            # Reserve space for all 42 date records and their index arrays.
            if len(self.indices) >= MAX_MONTH_EVENTS or self.event_bytes + size > MAX_MONTH_BYTES - 65536:
                self.incomplete(available)
                return
            index = len(self.payload["events"])
            self.indices[identity] = index
            self.payload["events"].append(event)
            self.event_bytes += size
        for key in available:
            self.payload["dates"][key]["events"].append(index)
        if shortened:
            self.incomplete(keys)

    def finish(self):
        events = self.payload["events"]
        for day in self.payload["dates"].values():
            day["events"].sort(key=lambda index: event_order(events[index]))
        states = [day["state"] for day in self.payload["dates"].values()]
        self.payload["state"] = (
            "ok"
            if all(state == "ok" for state in states)
            else "error"
            if all(state == "error" for state in states)
            else "partial"
        )
        self.payload["complete"] = all(day["complete"] for day in self.payload["dates"].values())
        return self.payload


def master_occurrence(component: Any, start: int | str, ecal: Any) -> bool:
    """Whether libecal yielded `component` (starting at `start`, an instant or
    an ISO date) as one of a recurring master's occurrences: the only kind an
    occurrence moved elsewhere leaves behind.

    libecal gives each of them its start as RECURRENCE-ID, in UTC (an all-day
    one: its date). A detached instance keeps its own: one placed here from
    another time is never dropped, also when it still carries the rule.
    """
    if not ecal.util_component_has_recurrences(component):
        return False
    recurrence = component.get_recurrenceid()
    if recurrence.is_date():
        return ical_date(recurrence).isoformat() == start
    return recurrence.is_utc() and unix_timestamp(recurrence, None) == start


def component_time(when: Any, client: Any, default_timezone: Any, ecal: Any) -> int | str:
    """An ECalComponentDateTime as an instant, a DATE as its ISO date, read as
    libecal's expansion reads the occurrences it is compared with.

    libecal leaves a value written with a TZID without a zone (libical knows
    only its built-in zones), so the TZID goes through the resolver the
    expansion uses (ECal.Client.tzlookup_cb: the calendar's zones, then the
    built-in ones). Like a floating time, a TZID it cannot resolve is read in
    the default zone, as the expansion reads it.
    """
    value = when.get_value()
    if value.is_date():
        return ical_date(value).isoformat()
    zone = value.get_timezone()
    if zone is None and when.get_tzid():
        zone = ecal.Client.tzlookup_cb(when.get_tzid(), client, None)
    return unix_timestamp(value, zone or default_timezone or client.get_default_timezone())


def detached_recurrences(client: Any, uid: str, budget: int, default_timezone: Any, ecal: Any) -> tuple[set, int, bool]:
    """The RECURRENCE-IDs of a recurring event's moved occurrences, as instants
    (all-day ones as ISO dates); the components spent, the lookup counting
    one; and whether the whole series was checked within `budget`.

    A detached instance whose own start is its RECURRENCE-ID was edited in
    place (renamed), and one without a start the expansion does not place:
    neither moved its occurrence.
    """
    if budget < 1:
        return set(), 0, False
    spent = 1
    recurrences = set()
    try:
        ok, components = client.get_objects_for_uid_sync(uid, None)
        if not ok:
            return recurrences, spent, False
        for component in components:
            if spent == budget:
                return recurrences, spent, False
            spent += 1
            recurid, start = component.get_recurid(), component.get_dtstart()
            if recurid is None or start is None:
                continue
            recurrence = component_time(recurid.get_datetime(), client, default_timezone, ecal)
            if component_time(start, client, default_timezone, ecal) != recurrence:
                recurrences.add(recurrence)
    except Exception:
        # GI can fail during the lookup or while resolving a component's time.
        return recurrences, spent, False
    return recurrences, spent, True


def moved_occurrences(client: Any, found: list, default_timezone: Any, ecal: Any) -> tuple[set, list]:
    """(UID, start) of each master occurrence in `found` that was moved
    elsewhere, and the dates of the events left unchecked.

    libecal matches a detached instance to its master's occurrence only when
    the instance's own time lies in the asked range, so an occurrence moved
    out of the range still shows on its old date. One lookup per recurring
    event, after the expansion, finds the detached instances wherever they
    lie. When a lookup fails or the source exhausts MAX_LOOKUP_COMPONENTS,
    keep confirmed moves and mark the dates of unchecked series incomplete.
    """
    moved = set()
    budget = MAX_LOOKUP_COMPONENTS
    unchecked = set()
    for uid in dict.fromkeys(uid for *_, uid, _ in found if uid):
        recurrences, spent, complete = detached_recurrences(client, uid, budget, default_timezone, ecal)
        budget -= spent
        moved.update((uid, recurrence) for recurrence in recurrences)
        if not complete:
            unchecked.add(uid)
    return moved, [key for _, keys, _, series, _ in found if series in unchecked for key in keys]


def fetch_source_events(
    source: Any,
    source_name: str,
    source_color: str,
    range_start: datetime,
    range_end: datetime,
    ecal: Any,
    ical: Any,
    default_timezone: Any = None,
) -> tuple[dict[str, Any], str]:
    month = MonthBuilder(range_start.date(), range_end.date())
    visited = 0
    callback_failed = False
    # The occurrences to show, in libecal's order: (event, dates, shortened,
    # the UID when it is one of a recurring master's occurrences, else None,
    # and its start as an instant or ISO date).
    found = []
    # (UID, instant or date) of each master occurrence that was moved elsewhere.
    moved = set()
    try:
        client = ecal.Client.connect_sync(source, ecal.ClientSourceType.EVENTS, 2, None)
        # Floating DATE-TIMEs (no TZID, no Z) resolve with the client's default
        # zone, which is UTC until set. Set it before any fetch (ECal docs).
        if default_timezone is not None:
            client.set_default_timezone(default_timezone)
        source_id = stable_id(source.get_uid() or "")
        days = [range_start.date() + timedelta(days=i) for i in range((range_end.date() - range_start.date()).days)]

        def collect_instance(component, instance_start, instance_end, _data, _cancellable):
            nonlocal visited
            visited += 1
            if visited > MAX_OCCURRENCES:
                month.incomplete(month.payload["dates"])
                return False
            if component.get_status() == ical.PropertyStatus.CANCELLED:
                return True
            if instance_start.is_date():
                start = ical_date(instance_start)
                end = max(start + timedelta(days=1), ical_date(instance_end))
                event = {
                    "allDay": True,
                    "start": 0,
                    "end": 0,
                    "startDate": start.isoformat(),
                    "endDate": end.isoformat(),
                }
            else:
                fallback_zone = default_timezone or client.get_default_timezone()
                start = unix_timestamp(instance_start, fallback_zone)
                end = max(start, unix_timestamp(instance_end, fallback_zone))
                event = {"allDay": False, "start": start, "end": end, "startDate": "", "endDate": ""}
            matching = [day.isoformat() for day in days if overlaps(event, day, range_start.tzinfo)]
            if not matching:
                return True
            raw_title = component.get_summary() or ""
            raw_location = component.get_location() or ""
            shortened = (
                len(raw_title) > TEXT_LIMITS["title"]
                or len(raw_location) > TEXT_LIMITS["location"]
                or len(source_name) > TEXT_LIMITS["calendar"]
            )
            event.update(
                {
                    "id": source_id + ":" + stable_id(component.get_uid() or "") + ":" + str(start),
                    "title": clean_text(raw_title, UNTITLED_EVENT, TEXT_LIMITS["title"]),
                    "location": clean_text(raw_location, limit=TEXT_LIMITS["location"]),
                    "calendar": clean_text(source_name, "Calendar", TEXT_LIMITS["calendar"]),
                    "color": source_color,
                }
            )
            uid = component.get_uid()
            key = start.isoformat() if event["allDay"] else start
            series = uid if uid and master_occurrence(component, key, ecal) else None
            found.append((event, matching, shortened, series, key))
            return True

        def add_instance(*args):
            nonlocal callback_failed
            try:
                return collect_instance(*args)
            except Exception:
                # GI otherwise logs callback exceptions and may return success.
                callback_failed = True
                return False

        client.generate_instances_sync(
            int(range_start.timestamp()), int(range_end.timestamp()), None, add_instance, None
        )
        # After the expansion, not inside its callback.
        moved, unchecked = moved_occurrences(client, found, default_timezone, ecal)
        month.incomplete(unchecked)
    except Exception:
        callback_failed = True
    for event, keys, shortened, series, recurrence in found:
        if (series, recurrence) not in moved:
            month.add(event, keys, shortened)
    if callback_failed:
        month.incomplete(month.payload["dates"])
    return month.finish(), "unavailable" if callback_failed else ""


def load_view(start: date, end: date, expected_zone: str | None = None) -> dict[str, Any]:
    if not 0 < (end - start).days <= MAX_QUERY_DAYS:
        raise ValueError("invalid calendar range")
    import gi

    gi.require_version("ECal", "2.0")
    gi.require_version("EDataServer", "1.2")
    gi.require_version("ICalGLib", "4.0")
    from gi.repository import ECal, EDataServer, ICalGLib

    zone = local_timezone()
    # Use the same zone object for this check and the whole expansion.
    if expected_zone is not None and str(zone) != expected_zone:
        raise ValueError("calendar timezone changed before worker start")
    default_timezone = ical_timezone(ICalGLib, zone)
    start_time, end_time = (datetime.combine(day, time.min, zone) for day in (start, end))
    registry = EDataServer.SourceRegistry.new_sync(None)
    sources = []
    limited = False
    for source in registry.list_sources(EDataServer.SOURCE_EXTENSION_CALENDAR):
        extension = source.get_extension(EDataServer.SOURCE_EXTENSION_CALENDAR)
        if source.get_enabled() and extension.get_selected():
            if len(sources) == MAX_SOURCES:
                limited = True
                break
            name = source.get_display_name() or "Calendar"
            sources.append(
                (
                    source,
                    name[: TEXT_LIMITS["calendar"] + 1],
                    normalize_color(extension.get_color()),
                )
            )
    updated_at = int(datetime.now().timestamp())
    month = MonthBuilder(start, end)
    failures = 0
    # Two clients and two futures at a time keep both EDS work and retained
    # results bounded. Process limits also cover allocations inside GI/EDS.
    with ThreadPoolExecutor(max_workers=2) as pool:
        for offset in range(0, len(sources), 2):
            futures = [
                pool.submit(fetch_source_events, *source, start_time, end_time, ECal, ICalGLib, default_timezone)
                for source in sources[offset : offset + 2]
            ]
            for future in futures:
                result, error = future.result()
                failures += error == "unavailable"
                limited |= bool(error)
                for key, day in result["dates"].items():
                    for index in day["events"]:
                        month.add(result["events"][index], [key])
                    if not day["complete"]:
                        month.incomplete([key])
    if limited:
        month.incomplete(month.payload["dates"], "error" if sources and failures == len(sources) else "partial")
    for day in month.payload["dates"].values():
        day["updatedAt"] = updated_at
    month.payload["selectedCalendars"] = len(sources)
    month.payload["updatedAt"] = updated_at
    return month.finish()


def encode(payload: Any) -> bytes:
    return json.dumps(payload, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8")


def valid_payload(payload: Any) -> bool:
    """Validate disk/worker data before it can become a shell model."""
    if not isinstance(payload, dict) or set(payload) != {
        "kind",
        "date",
        "rangeEnd",
        "state",
        "events",
        "dates",
        "selectedCalendars",
        "updatedAt",
        "cached",
        "complete",
    }:
        return False
    try:
        start, end = date.fromisoformat(payload["date"]), date.fromisoformat(payload["rangeEnd"])
        if payload["kind"] != "month" or not 0 < (end - start).days <= MAX_QUERY_DAYS:
            return False
        if (
            payload["state"] not in ("ok", "partial", "error", "missing")
            or type(payload["cached"]) is not bool
            or type(payload["complete"]) is not bool
        ):
            return False
        if type(payload["selectedCalendars"]) is not int or not 0 <= payload["selectedCalendars"] <= MAX_SOURCES:
            return False
        if type(payload["updatedAt"]) is not int or not 0 <= payload["updatedAt"] <= 253402300799:
            return False
        events, dates = payload["events"], payload["dates"]
        if (
            not isinstance(events, list)
            or len(events) > MAX_MONTH_EVENTS
            or not isinstance(dates, dict)
            or len(dates) > MAX_QUERY_DAYS
        ):
            return False
        if set(dates) != {(start + timedelta(days=i)).isoformat() for i in range((end - start).days)}:
            return False
        for event in events:
            if not isinstance(event, dict) or set(event) != {
                "id",
                "title",
                "calendar",
                "color",
                "location",
                "allDay",
                "start",
                "end",
                "startDate",
                "endDate",
            }:
                return False
            for key, limit in {**TEXT_LIMITS, "id": 100, "color": 9, "startDate": 10, "endDate": 10}.items():
                if not isinstance(event[key], str) or len(event[key]) > limit or re.search(r"[\x00-\x1f]", event[key]):
                    return False
            if event["color"] != normalize_color(event["color"]) or type(event["allDay"]) is not bool:
                return False
            if any(
                type(event[key]) is not int or not -62135596800 <= event[key] <= 253402300799
                for key in ("start", "end")
            ):
                return False
            if event["allDay"] and date.fromisoformat(event["endDate"]) <= date.fromisoformat(event["startDate"]):
                return False
        for day in dates.values():
            if not isinstance(day, dict) or set(day) != {"events", "state", "complete", "updatedAt", "cached"}:
                return False
            if not isinstance(day["events"], list) or len(day["events"]) > MAX_EVENTS:
                return False
            if any(type(index) is not int or not 0 <= index < len(events) for index in day["events"]):
                return False
            if len(set(day["events"])) != len(day["events"]):
                return False
            if day["state"] not in ("ok", "partial", "error", "missing"):
                return False
            if type(day["complete"]) is not bool or type(day["cached"]) is not bool:
                return False
            if type(day["updatedAt"]) is not int or not 0 <= day["updatedAt"] <= 253402300799:
                return False
        return len(encode(payload)) <= MAX_MONTH_BYTES
    except (TypeError, ValueError, KeyError, OverflowError):
        return False


def default_cache_path() -> Path:
    return Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "foamy-clock" / "agenda-v3.json"


def cache_key(start: date, end: date) -> str:
    return f"month:{start}:{end}"


@contextlib.contextmanager
def cache_lock(path: Path):
    """Serialize read-modify-write of the cache across bridges (one per request).

    Yields False when the lock is not free within CACHE_LOCK_SECONDS; callers
    then skip the write rather than block the shell's request.
    """
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    descriptor = os.open(path.parent / ".agenda.lock", os.O_RDWR | os.O_CREAT | os.O_CLOEXEC, 0o600)
    try:
        deadline = monotonic_time.monotonic() + CACHE_LOCK_SECONDS
        while True:
            try:
                fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if monotonic_time.monotonic() >= deadline:
                    yield False
                    return
                monotonic_time.sleep(0.02)
        yield True
    finally:
        os.close(descriptor)


def write_cache(cache: dict[str, Any], path: Path) -> None:
    descriptor, name = tempfile.mkstemp(dir=path.parent, prefix=".agenda-")
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(encode(cache))
        os.replace(name, path)
    finally:
        Path(name).unlink(missing_ok=True)


def read_cache(path: Path | None = None, *, zone: str | None = None) -> dict[str, Any]:
    empty = {"version": CACHE_VERSION, "zone": "", "views": {}}
    try:
        empty["zone"] = zone if zone is not None else str(local_timezone())
        with (path or default_cache_path()).open("rb") as handle:
            raw = handle.read(MAX_CACHE_BYTES + 1)
        if len(raw) > MAX_CACHE_BYTES:
            return empty
        payload = json.loads(raw)
        if not isinstance(payload, dict) or set(payload) != {"version", "zone", "views"}:
            return empty
        views = payload.get("views")
        if (
            payload.get("version") != CACHE_VERSION
            or payload.get("zone") != empty["zone"]
            or not isinstance(views, dict)
            or len(views) > MAX_CACHE_ENTRIES
        ):
            return empty
        if any(
            not valid_payload(view)
            or key != cache_key(date.fromisoformat(view["date"]), date.fromisoformat(view["rangeEnd"]))
            for key, view in views.items()
        ):
            return empty
        return payload
    except (OSError, ValueError, TypeError, AttributeError, RecursionError):
        return empty


def cached_view(start: date, end: date, path: Path | None = None, *, zone: str | None = None) -> dict[str, Any]:
    payload = dict(read_cache(path, zone=zone)["views"].get(cache_key(start, end), base_payload(start, end)))
    payload["cached"] = True
    return payload


def snapshot_id(payload: dict[str, Any]) -> str:
    # cached marks transport from disk and is not part of the stored snapshot's identity.
    return hashlib.sha256(encode({**payload, "cached": True})).hexdigest()


def store_view(payload: dict[str, Any], path: Path | None = None, *, zone: str | None = None) -> bool:
    if not valid_payload(payload) or payload["state"] not in ("ok", "partial"):
        return False
    path = path or default_cache_path()
    with cache_lock(path) as locked:
        if not locked:
            return False
        cache = read_cache(path)
        # A late writer must leave a newer zone's cache intact.
        if zone is not None and cache["zone"] != zone:
            return False
        views = cache["views"]
        # merge_month has already kept complete cached dates over partial fresh ones.
        key = cache_key(date.fromisoformat(payload["date"]), date.fromisoformat(payload["rangeEnd"]))
        views.pop(key, None)
        views[key] = payload
        while len(views) > MAX_CACHE_ENTRIES or len(encode(cache)) > MAX_CACHE_BYTES:
            del views[next(iter(views))]
        write_cache(cache, path)
    return True


def touch_view(start: date, end: date, path: Path | None = None, *, zone: str | None = None) -> bool:
    """Move a cached view to the most-recently-used end, without rewriting its data.

    Only writes when the order changes, and re-reads under the lock, so a
    cached read can never put back an older snapshot over fresher data.
    """
    path = path or default_cache_path()
    key = cache_key(start, end)
    views = read_cache(path, zone=zone)["views"]
    if key not in views or next(reversed(views)) == key:
        return False
    with cache_lock(path) as locked:
        if not locked:
            return False
        cache = read_cache(path)
        views = cache["views"]
        if (zone is not None and cache["zone"] != zone) or key not in views or next(reversed(views)) == key:
            return False
        views[key] = views.pop(key)
        write_cache(cache, path)
    return True


def run_bounded_worker(
    command: list[str], timeout: float = WORKER_SECONDS, max_bytes: int = MAX_RESPONSE_BYTES
) -> dict[str, Any] | None:
    """Never hand an unbounded pipe to Qt, even if the worker malfunctions."""
    output = bytearray()
    deadline = monotonic_time.monotonic() + timeout
    # glibc's default per-thread arenas reserve large virtual ranges even for
    # small calendars. Bound arenas before exec so RLIMIT_AS reflects useful work.
    with subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env={**os.environ, "MALLOC_ARENA_MAX": "2"}
    ) as process:
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                while True:
                    remaining = deadline - monotonic_time.monotonic()
                    if remaining <= 0 or not selector.select(remaining):
                        return None
                    chunk = os.read(process.stdout.fileno(), min(8192, max_bytes + 1 - len(output)))
                    if not chunk:
                        break
                    output.extend(chunk)
                    if len(output) > max_bytes:
                        return None
            if process.wait(timeout=max(0.001, deadline - monotonic_time.monotonic())) != 0:
                return None
            payload = json.loads(output)
            return payload if valid_payload(payload) else None
        except (OSError, ValueError, RecursionError, subprocess.TimeoutExpired):
            return None
        finally:
            if process.poll() is None:
                process.kill()
            process.wait()


def merge_month(fresh, cached):
    """Retain complete cached dates individually without hiding fresh good dates."""
    builder = MonthBuilder(date.fromisoformat(fresh["date"]), date.fromisoformat(fresh["rangeEnd"]))
    # A failed worker could not read the calendar count; any other refresh
    # states it, including none selected.
    calendars = fresh["selectedCalendars"]
    if fresh["state"] == "error":
        calendars = calendars or cached["selectedCalendars"]
    builder.payload.update(selectedCalendars=calendars, updatedAt=fresh["updatedAt"])
    for key, day in fresh["dates"].items():
        old = cached["dates"][key]
        keep_old = not day["complete"] and (
            old["complete"] or day["state"] == "error" and old["state"] in ("ok", "partial")
        )
        source, chosen = (cached, old) if keep_old else (fresh, day)
        for index in chosen["events"]:
            builder.add(source["events"][index], [key])
        rebuilt = builder.payload["dates"][key]
        overflow = not rebuilt["complete"]
        rebuilt.update({field: value for field, value in chosen.items() if field != "events"})
        if keep_old:
            rebuilt.update(state="partial", cached=True)
        if overflow:
            rebuilt.update(state="partial", complete=False)
    return builder.finish()


def emit_view(payload):
    # Each line stays below the existing shell pipe limit. A month is at most
    # one header, ten 100-event chunks and a commit marker; apply it atomically.
    header = {**payload, "kind": "month-start", "events": []}
    messages = [header]
    for offset in range(0, len(payload["events"]), MAX_EVENTS):
        messages.append(
            {
                "kind": "month-events",
                "date": payload["date"],
                "rangeEnd": payload["rangeEnd"],
                "events": payload["events"][offset : offset + MAX_EVENTS],
            }
        )
    messages.append({"kind": "month-end", "date": payload["date"], "rangeEnd": payload["rangeEnd"]})
    for message in messages:
        raw = encode(message)
        if len(raw) > MAX_RESPONSE_BYTES:
            raise ValueError("calendar message exceeds byte limit")
        print(raw.decode("utf-8"), flush=True)


def refreshed_view(
    start: date, end: date, path: Path | None = None, *, zone: str | None = None
) -> tuple[dict[str, Any], bool]:
    if zone is None:
        zone = str(local_timezone())
    command = [
        sys.executable,
        *(["-I"] if sys.flags.isolated else []),
        str(Path(__file__).resolve()),
        "--worker",
        "--worker-zone",
        zone,
        "--range-start",
        start.isoformat(),
        "--range-end",
        end.isoformat(),
    ]
    fresh = run_bounded_worker(command, max_bytes=MAX_MONTH_BYTES)
    if fresh is None or fresh["date"] != start.isoformat() or fresh["rangeEnd"] != end.isoformat():
        fresh = base_payload(start, end, "error")
    fresh = merge_month(fresh, cached_view(start, end, path, zone=zone))
    try:
        saved = store_view(fresh, path, zone=zone)
    except OSError:
        saved = False
    if str(local_timezone()) != zone:
        return base_payload(start, end, "error"), False
    # A foreground request can still use the complete live events if saving failed.
    if not saved and fresh["state"] == "ok":
        fresh["state"] = "partial"
    return fresh, saved


def exit_with_parent() -> None:
    """Get SIGTERM when the parent process ends (Linux prctl PR_SET_PDEATHSIG).

    The shell runs the bridge under `timeout`, and on a reload or exit it stops
    only `timeout`. When that kill lands before timeout passes a signal on, the
    bridge would otherwise run on, and its worker until the 45 s deadline. The
    worker likewise ends with its bridge.
    """
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.prctl(PR_SET_PDEATHSIG, signal.SIGTERM, 0, 0, 0) != 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def main() -> int:
    exit_with_parent()
    parser = argparse.ArgumentParser()
    parser.add_argument("--cached", action="store_true")
    parser.add_argument(
        "--cache-only",
        action="store_true",
        help="refresh the bounded disk cache without sending event data to the shell",
    )
    parser.add_argument(
        "--exclude-snapshot", help="return a cache receipt and refresh if this snapshot is still on disk"
    )
    parser.add_argument("--max-age", type=int, default=0)
    parser.add_argument("--range-start", type=date.fromisoformat, required=True)
    parser.add_argument("--range-end", type=date.fromisoformat, required=True)
    parser.add_argument("--worker", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--worker-zone", help=argparse.SUPPRESS)
    arguments = parser.parse_args()
    excluded = arguments.exclude_snapshot
    if excluded and not re.fullmatch(r"[a-f0-9]{64}", excluded):
        parser.error("invalid snapshot receipt")
    start, end = arguments.range_start, arguments.range_end
    if not 0 < (end - start).days <= MAX_QUERY_DAYS:
        parser.error("range must contain 1-42 days")
    if arguments.worker:
        # Set this before importing GI: C allocations and recurrence expansion
        # are outside Python's collection budgets. No additional service needed.
        resource.setrlimit(resource.RLIMIT_AS, (WORKER_MEMORY_BYTES, WORKER_MEMORY_BYTES))
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
        try:
            payload = load_view(start, end, arguments.worker_zone)
        except Exception:
            payload = base_payload(start, end, "error")
        sys.stdout.buffer.write(encode(payload))
        return 0
    # The bridge never imports GI. Disk reads, the worker's month response,
    # and every shell message have independent byte limits.
    signal.signal(signal.SIGTERM, lambda signum, _: sys.exit(128 + signum))
    zone = str(local_timezone())
    cached = cached_view(start, end, zone=zone)
    age = datetime.now().timestamp() - cached["updatedAt"]
    reusable = cached["state"] == "ok" and 0 <= age < min(86400, arguments.max_age)
    receipt = snapshot_id(cached) if excluded is not None else ""
    if arguments.cached or (reusable and (not excluded or receipt != excluded)):
        payload = cached
        saved = payload["state"] in ("ok", "partial")
        if saved:
            try:
                touch_view(start, end, zone=zone)
            except OSError:
                pass  # Cache access-order maintenance does not invalidate saved data.
    else:
        payload, saved = refreshed_view(start, end, zone=zone)
        if saved and excluded is not None:
            receipt = snapshot_id(payload)
    if not valid_payload(payload) or str(local_timezone()) != zone:
        payload = base_payload(start, end, "error")
        saved = False
    if arguments.cache_only:
        if excluded is not None:
            # Only a reused snapshot carries its previous update time. A live
            # query can legitimately save identical bytes after a clock change.
            print(f"{receipt} {payload['updatedAt']}" if saved and payload["cached"] else receipt)
        return 0 if saved else 3
    emit_view({**payload, "snapshot": receipt} if excluded is not None else payload)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
