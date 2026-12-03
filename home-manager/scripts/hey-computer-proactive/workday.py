import json
import logging
import os
import re
import sys
import tempfile
import time
from datetime import date, datetime, timedelta
from urllib.parse import quote
from zoneinfo import ZoneInfo

import requests

logging.getLogger("auth").setLevel(logging.CRITICAL)

HOLIDAY_CALENDAR_ID = "de.german#holiday@group.v.calendar.google.com"
DAY_PLAN_TAG = "[hey-computer:day-plan:"

ARBEIT_RE = re.compile(r"^arbeit(?:\b|[\s:–—-]|$)", re.IGNORECASE)
HEIMATBUERO_RE = re.compile(
    r"(?:heimatb[uü]ro|home\s*-?\s*office|remote|\bwfh\b)",
    re.IGNORECASE,
)
STANDUP_RE = re.compile(r"\b(?:stand[\s-]?up|daily)\b", re.IGNORECASE)
FOCUS_RE = re.compile(r"^focus:", re.IGNORECASE)
ABSENCE_RE = re.compile(
    r"(?i)(?:^frei$|\b(?:"
    r"urlaub|vacation|pto|time\s+off|day\s+off|freier?\s+tag|"
    r"gleittag|flex\s+day|sonderurlaub|überstundenabbau|elternzeit|"
    r"out\s+of\s+office|ooo|abwesend|krank|krankmeldung|"
    r"sick(?:\s+day|\s+leave)?|feiertag|public\s+holiday|bank\s+holiday"
    r")\b)"
)


def get_local_tz():
    tz_name = os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin"
    try:
        return ZoneInfo(tz_name)
    except Exception:
        return datetime.now().astimezone().tzinfo


def write_json_atomic(path: str, payload: dict) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=parent, prefix=".tmp-workday-")
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(payload, fh, ensure_ascii=False)
            fh.write("\n")
        os.replace(tmp_path, path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def _parse_iso_dt(raw: str, tz) -> datetime:
    dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        return dt.replace(tzinfo=tz)
    return dt.astimezone(tz)


def _self_response_status(event: dict) -> str | None:
    for att in event.get("attendees") or []:
        if isinstance(att, dict) and att.get("self") is True:
            status = att.get("responseStatus")
            if isinstance(status, str) and status:
                return status
    return None


def _is_declined_by_self(event: dict) -> bool:
    return _self_response_status(event) == "declined"


def _is_transparent(event: dict) -> bool:
    return (event.get("transparency") or "opaque").strip().lower() == "transparent"


def _event_span_for_day(
    event: dict,
    today: date,
    day_start: datetime,
    day_end: datetime,
    tz,
) -> tuple[bool, datetime, datetime] | None:
    start = event.get("start") or {}
    end = event.get("end") or {}
    is_all_day = "date" in start and "dateTime" not in start
    if is_all_day:
        try:
            start_date = date.fromisoformat(start["date"])
            end_date = (
                date.fromisoformat(end["date"])
                if "date" in end
                else start_date + timedelta(days=1)
            )
        except (TypeError, ValueError):
            return None
        if not (start_date <= today < end_date):
            return None
        return True, day_start, day_end

    if "dateTime" in start:
        try:
            ev_start = _parse_iso_dt(start["dateTime"], tz)
            ev_end = (
                _parse_iso_dt(end["dateTime"], tz)
                if "dateTime" in end
                else ev_start
            )
        except (TypeError, ValueError):
            return None
        if ev_end == ev_start:
            if not (day_start <= ev_start < day_end):
                return None
        elif not (ev_end > day_start and ev_start < day_end):
            return None
        return False, ev_start, ev_end

    return None


def _merge_windows(
    windows: list[tuple[datetime, datetime]],
    day_start: datetime,
    day_end: datetime,
) -> list[tuple[datetime, datetime]]:
    clamped: list[tuple[datetime, datetime]] = []
    for s, e in windows:
        cs = max(s, day_start)
        ce = min(e, day_end)
        if ce > cs:
            clamped.append((cs, ce))
    if not clamped:
        return []
    clamped.sort(key=lambda w: (w[0], w[1]))
    merged = [clamped[0]]
    for s, e in clamped[1:]:
        prev_s, prev_e = merged[-1]
        if s <= prev_e:
            merged[-1] = (prev_s, max(prev_e, e))
        else:
            merged.append((s, e))
    return merged


def _fmt_window(start: datetime, end: datetime) -> str:
    return f"{start.strftime('%H:%M')}–{end.strftime('%H:%M')}"


def is_hamburg_legal_holiday(
    event: dict,
    today: date,
    tz=None,
) -> bool:
    if not isinstance(event, dict) or event.get("status") == "cancelled":
        return False
    if tz is None:
        tz = get_local_tz()
    day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
    next_day = today + timedelta(days=1)
    day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)
    if _event_span_for_day(event, today, day_start, day_end, tz) is None:
        return False

    desc = (event.get("description") or "").strip().lower()
    if not desc:
        return False
    if "halbtägiger feiertag" in desc or "halbtaegiger feiertag" in desc:
        return False
    if "gesetzlicher feiertag" in desc:
        return True
    if "feiertag in" in desc and "hamburg" in desc:
        return True
    return False


def _build_result(
    *,
    today_str: str,
    checked_at: int,
    status: str,
    is_workday: bool,
    reason: str,
    arbeit_event: str | None = None,
    override_event: str | None = None,
    work_windows: str | None = None,
    work_minutes: int = 0,
    work_mode: str | None = None,
    standup_status: str = "none",
    standup_window: str | None = None,
) -> dict:
    return {
        "date": today_str,
        "checked_at": checked_at,
        "status": status,
        "is_workday": is_workday,
        "workday": is_workday,
        "reason": reason,
        "arbeit_event": arbeit_event,
        "override_event": override_event,
        "work_windows": work_windows,
        "work_minutes": work_minutes,
        "work_mode": work_mode,
        "standup_status": standup_status,
        "standup_window": standup_window,
    }


def evaluate_calendars(
    personal_events: list[dict],
    work_events: list[dict],
    holiday_events: list[dict],
    today: date,
    tz=None,
    checked_at: int | None = None,
    work_enabled: bool = True,
    work_calendar_ok: bool = True,
) -> dict:
    if tz is None:
        tz = get_local_tz()
    if checked_at is None:
        checked_at = int(time.time())

    today_str = today.isoformat()
    if not work_enabled:
        return _build_result(
            today_str=today_str,
            checked_at=checked_at,
            status="day_off",
            is_workday=False,
            reason="work_disabled",
            standup_status="none",
        )

    if today.isoweekday() in (6, 7):
        return _build_result(
            today_str=today_str,
            checked_at=checked_at,
            status="day_off",
            is_workday=False,
            reason="weekend",
            standup_status="none",
        )

    day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
    next_day = today + timedelta(days=1)
    day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)

    arbeit_summary: str | None = None
    arbeit_raw_windows: list[tuple[datetime, datetime]] = []
    is_heimatbuero = False
    ooo_candidates: list[tuple[str, datetime, datetime]] = []
    all_day_override: str | None = None
    personal_timed_other: list[tuple[datetime, datetime]] = []

    for ev in personal_events or []:
        if not isinstance(ev, dict) or ev.get("status") == "cancelled":
            continue
        if _is_declined_by_self(ev):
            continue

        span = _event_span_for_day(ev, today, day_start, day_end, tz)
        if span is None:
            continue
        is_all_day, ev_start, ev_end = span
        summary = (ev.get("summary") or "").strip()
        location = (ev.get("location") or "").strip()
        desc = ev.get("description") or ""
        event_type = ev.get("eventType") or "default"

        if is_all_day:
            label = summary or "Out of office"
        else:
            time_span = _fmt_window(ev_start, ev_end)
            label = f"{summary} ({time_span})" if summary else f"Out of office ({time_span})"

        if event_type == "outOfOffice":
            ooo_candidates.append((label, ev_start, ev_end))

        if is_all_day and not _is_transparent(ev) and summary and ABSENCE_RE.search(summary):
            if all_day_override is None:
                all_day_override = summary

        if not is_all_day and summary and ARBEIT_RE.match(summary):
            if arbeit_summary is None:
                arbeit_summary = summary
            arbeit_raw_windows.append((ev_start, ev_end))
            if HEIMATBUERO_RE.search(summary) or HEIMATBUERO_RE.search(location):
                is_heimatbuero = True
        elif (
            not is_all_day
            and event_type not in ("outOfOffice", "workingLocation", "focusTime", "birthday")
            and not FOCUS_RE.match(summary)
            and DAY_PLAN_TAG not in desc
        ):
            personal_timed_other.append((ev_start, ev_end))

    merged_arbeit = _merge_windows(arbeit_raw_windows, day_start, day_end)
    work_windows = (
        ", ".join(_fmt_window(s, e) for s, e in merged_arbeit)
        if merged_arbeit
        else None
    )
    work_minutes = int(
        round(sum((e - s).total_seconds() for s, e in merged_arbeit) / 60.0)
    )
    work_mode = (
        ("heimatbuero" if is_heimatbuero else "office")
        if merged_arbeit
        else None
    )
    arbeit_event = (
        f"{arbeit_summary or 'Arbeit'} ({work_windows})"
        if merged_arbeit and work_windows
        else None
    )

    # Inspect work primary calendar for StandUp, OOO/absence, and other meetings.
    standup_candidates: list[tuple[str, datetime, datetime, str]] = []
    other_work_meetings: list[str] = []

    for ev in work_events or []:
        if not isinstance(ev, dict) or ev.get("status") == "cancelled":
            continue

        span = _event_span_for_day(ev, today, day_start, day_end, tz)
        if span is None:
            continue
        is_all_day, ev_start, ev_end = span
        summary = (ev.get("summary") or "").strip()
        desc = ev.get("description") or ""
        event_type = ev.get("eventType") or "default"
        self_status = _self_response_status(ev)

        if not is_all_day and summary and STANDUP_RE.search(summary):
            st = self_status or "accepted"
            label = f"{summary} ({_fmt_window(ev_start, ev_end)})"
            standup_candidates.append((st, ev_start, ev_end, label))
            continue

        if self_status == "declined":
            continue

        if is_all_day:
            label = summary or "Out of office"
        else:
            time_span = _fmt_window(ev_start, ev_end)
            label = f"{summary} ({time_span})" if summary else f"Out of office ({time_span})"

        if event_type == "outOfOffice":
            ooo_candidates.append((label, ev_start, ev_end))
            continue

        if is_all_day and not _is_transparent(ev) and summary and ABSENCE_RE.search(summary):
            if all_day_override is None:
                all_day_override = summary
            continue

        if (
            not is_all_day
            and event_type not in ("workingLocation", "focusTime", "birthday")
            and not FOCUS_RE.match(summary)
            and DAY_PLAN_TAG not in desc
        ):
            attendees = [a for a in (ev.get("attendees") or []) if isinstance(a, dict)]
            if len(attendees) > 1 or self_status == "accepted":
                other_work_meetings.append(label)

    standup_status = "none" if work_calendar_ok else "unknown"
    standup_window: str | None = None
    standup_span: tuple[datetime, datetime] | None = None
    standup_label: str | None = None
    if standup_candidates:
        chosen = next(
            (c for c in standup_candidates if c[0] != "declined"),
            standup_candidates[0],
        )
        standup_status, s_start, s_end, standup_label = chosen
        standup_span = (s_start, s_end)
        standup_window = _fmt_window(s_start, s_end)

    common = dict(
        today_str=today_str,
        checked_at=checked_at,
        arbeit_event=arbeit_event,
        work_windows=work_windows,
        work_minutes=work_minutes,
        work_mode=work_mode,
        standup_status=standup_status,
        standup_window=standup_window,
    )

    # Signal 2: Official Hamburg legal holiday.
    for ev in holiday_events or []:
        if is_hamburg_legal_holiday(ev, today, tz=tz):
            holiday_name = (ev.get("summary") or "Public holiday").strip()
            return _build_result(
                status="day_off",
                is_workday=False,
                reason="public_holiday",
                override_event=holiday_name,
                **common,
            )

    # Signal 3: OOO or non-transparent all-day absence override on either calendar.
    override_label: str | None = None
    for label, ooo_start, ooo_end in ooo_candidates:
        clamped_secs = (min(ooo_end, day_end) - max(ooo_start, day_start)).total_seconds()
        overlaps_arbeit = any(
            ooo_end > a_start and ooo_start < a_end
            for a_start, a_end in merged_arbeit
        )
        overlaps_standup = (
            standup_span is not None
            and ooo_end > standup_span[0]
            and ooo_start < standup_span[1]
        )
        if clamped_secs >= 3 * 3600 or overlaps_arbeit or overlaps_standup:
            override_label = label
            break

    if override_label is None and all_day_override is not None:
        override_label = all_day_override

    if override_label is not None:
        return _build_result(
            status="day_off",
            is_workday=False,
            reason="vacation_override",
            override_event=override_label,
            **common,
        )

    # Signal 4: No timed Arbeit event on personal calendar.
    if not merged_arbeit:
        return _build_result(
            status="day_off",
            is_workday=False,
            reason="no_arbeit_event",
            override_event=None,
            **common,
        )

    # Signal 5: Declined recurring StandUp with zero other work meetings
    # and zero overlapping non-Arbeit timed personal events.
    if standup_status == "declined" and standup_span is not None:
        has_overlapping_personal = any(
            p_end > standup_span[0] and p_start < standup_span[1]
            for p_start, p_end in personal_timed_other
        )
        if not other_work_meetings and not has_overlapping_personal:
            return _build_result(
                status="day_off",
                is_workday=False,
                reason="standup_declined",
                override_event=standup_label,
                **common,
            )

    return _build_result(
        status="workday",
        is_workday=True,
        reason="arbeit_scheduled",
        override_event=None,
        **common,
    )


def evaluate_events(
    events: list[dict],
    today: date,
    tz=None,
    checked_at: int | None = None,
) -> dict:
    return evaluate_calendars(
        personal_events=events,
        work_events=[],
        holiday_events=[],
        today=today,
        tz=tz,
        checked_at=checked_at,
        work_enabled=True,
        work_calendar_ok=False,
    )


def _unknown_result(today_str: str, checked_at: int, reason: str) -> dict:
    return _build_result(
        today_str=today_str,
        checked_at=checked_at,
        status="unknown",
        is_workday=True,
        reason=reason,
        standup_status="unknown",
    )


# @loadValidCreds@

def _fetch_calendar_events(creds, calendar_id: str, day_start: datetime, day_end: datetime) -> list[dict] | None:
    encoded_id = quote(calendar_id, safe="")
    try:
        resp = requests.get(
            f"https://www.googleapis.com/calendar/v3/calendars/{encoded_id}/events",
            headers={"Authorization": f"Bearer {creds.token}"},
            params={
                "singleEvents": "true",
                "timeMin": day_start.isoformat(),
                "timeMax": day_end.isoformat(),
                "maxResults": "100",
                "orderBy": "startTime",
            },
            timeout=5,
        )
        resp.raise_for_status()
        payload = resp.json()
        items = payload.get("items") or []
        if not isinstance(items, list):
            return None
        return items
    except Exception:
        return None


def check_calendar_workday(
    personal_email: str,
    work_email: str,
    creds_dir: str,
    today: date,
    cache_path: str,
    work_enabled: bool = True,
) -> dict:
    tz = get_local_tz()
    now = int(time.time())
    today_str = today.isoformat()

    if not work_enabled or today.isoweekday() in (6, 7):
        result = evaluate_calendars(
            [], [], [], today, tz=tz, checked_at=now, work_enabled=work_enabled
        )
        write_json_atomic(cache_path, result)
        return result

    if not creds_dir or not os.path.isdir(creds_dir):
        result = _unknown_result(today_str, now, "missing_credentials")
        write_json_atomic(cache_path, result)
        return result

    try:
        from auth.credential_store import LocalDirectoryCredentialStore

        store = LocalDirectoryCredentialStore(creds_dir)
    except Exception:
        result = _unknown_result(today_str, now, "missing_credentials")
        write_json_atomic(cache_path, result)
        return result

    personal_creds, personal_err = _load_valid_creds(store, personal_email)
    if personal_creds is None:
        result = _unknown_result(today_str, now, personal_err or "missing_credentials")
        write_json_atomic(cache_path, result)
        return result

    day_start = datetime(today.year, today.month, today.day, 0, 0, 0, tzinfo=tz)
    next_day = today + timedelta(days=1)
    day_end = datetime(next_day.year, next_day.month, next_day.day, 0, 0, 0, tzinfo=tz)

    personal_items = _fetch_calendar_events(personal_creds, "primary", day_start, day_end)
    if personal_items is None:
        result = _unknown_result(today_str, now, "api_error")
        write_json_atomic(cache_path, result)
        return result

    work_items: list[dict] = []
    work_calendar_ok = False
    work_creds = None
    if work_email:
        work_creds, _ = _load_valid_creds(store, work_email)
        if work_creds is not None:
            fetched_work = _fetch_calendar_events(work_creds, "primary", day_start, day_end)
            if fetched_work is not None:
                work_items = fetched_work
                work_calendar_ok = True

    holiday_items: list[dict] = []
    if work_creds is not None:
        fetched_holidays = _fetch_calendar_events(
            work_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
        )
        if fetched_holidays is not None:
            holiday_items = fetched_holidays
        else:
            fetched_holidays = _fetch_calendar_events(
                personal_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
            )
            if fetched_holidays is not None:
                holiday_items = fetched_holidays
    else:
        fetched_holidays = _fetch_calendar_events(
            personal_creds, HOLIDAY_CALENDAR_ID, day_start, day_end
        )
        if fetched_holidays is not None:
            holiday_items = fetched_holidays

    result = evaluate_calendars(
        personal_events=personal_items,
        work_events=work_items,
        holiday_events=holiday_items,
        today=today,
        tz=tz,
        checked_at=now,
        work_enabled=work_enabled,
        work_calendar_ok=work_calendar_ok,
    )
    write_json_atomic(cache_path, result)
    return result


def main() -> int:
    if len(sys.argv) == 5:
        personal_email, creds_dir, today_str, cache_path = sys.argv[1:5]
        work_email = ""
    elif len(sys.argv) == 6:
        personal_email, work_email, creds_dir, today_str, cache_path = sys.argv[1:6]
    else:
        sys.stderr.write(
            "Usage: hey-computer-workday.py <personal_email> [work_email] <creds_dir> <YYYY-MM-DD> <cache_path>\n"
        )
        return 2
    today = date.fromisoformat(today_str)
    result = check_calendar_workday(
        personal_email=personal_email,
        work_email=work_email,
        creds_dir=creds_dir,
        today=today,
        cache_path=cache_path,
        work_enabled=True,
    )
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
