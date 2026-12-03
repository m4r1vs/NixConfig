import json
import logging
import os
import re
import sys
import tempfile
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

logging.getLogger("auth").setLevel(logging.CRITICAL)

DAY_PLAN_TAG = "[hey-computer:day-plan:"
ARBEIT_RE = re.compile(r"^arbeit(?:\b|[\s:–—-]|$)", re.IGNORECASE)
FOCUS_RE = re.compile(r"^focus:", re.IGNORECASE)
UNTICKED_RE = re.compile(r"^\s*[-*]\s+\[\s\]\s+(.+?)\s*$")
CHECKBOX_PREFIX_RE = re.compile(r"^\s*[-*]\s+\[[ xX]\]\s+")


def get_local_tz():
    tz_name = os.environ.get("WORKDAY_TZ") or os.environ.get("TZ") or "Europe/Berlin"
    try:
        return ZoneInfo(tz_name)
    except Exception:
        return datetime.now().astimezone().tzinfo


def _parse_iso_dt(raw: str, tz) -> datetime:
    dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        return dt.replace(tzinfo=tz)
    return dt.astimezone(tz)


def _is_declined_by_self(event: dict) -> bool:
    for att in event.get("attendees") or []:
        if isinstance(att, dict) and att.get("self") is True and att.get("responseStatus") == "declined":
            return True
    return False


def _write_json_atomic(path: str, payload: dict) -> None:
    parent = os.path.dirname(path) or "."
    os.makedirs(parent, mode=0o700, exist_ok=True)
    fd, tmp_path = tempfile.mkstemp(dir=parent, prefix=".tmp-checkin-")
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


def extract_excluded_event_ids(plan_data: dict) -> set[str]:
    raw = plan_data.get("calendar_event_ids") if isinstance(plan_data, dict) else None
    ids: set[str] = set()
    if isinstance(raw, list):
        for entry in raw:
            if isinstance(entry, str) and entry.strip():
                ids.add(entry.strip())
            elif isinstance(entry, dict):
                for key in ("event_id", "id"):
                    val = entry.get(key)
                    if isinstance(val, str) and val.strip():
                        ids.add(val.strip())
    elif isinstance(raw, dict):
        for val in raw.values():
            if isinstance(val, str) and val.strip():
                ids.add(val.strip())
            elif isinstance(val, dict):
                for key in ("event_id", "id"):
                    nested = val.get(key)
                    if isinstance(nested, str) and nested.strip():
                        ids.add(nested.strip())
    return ids


def is_live_meeting_event(
    event: dict,
    now: datetime,
    tz,
    excluded_event_ids: set[str],
) -> str | None:
    if not isinstance(event, dict):
        return None
    if event.get("status") == "cancelled":
        return None
    if _is_declined_by_self(event):
        return None
    if (event.get("transparency") or "opaque").strip().lower() == "transparent":
        return None
    if (event.get("eventType") or "default") == "workingLocation":
        return None

    start = event.get("start") or {}
    end = event.get("end") or {}
    if "dateTime" not in start:
        return None

    try:
        ev_start = _parse_iso_dt(start["dateTime"], tz)
        ev_end = (
            _parse_iso_dt(end["dateTime"], tz)
            if "dateTime" in end
            else ev_start
        )
    except (TypeError, ValueError):
        return None

    if not (ev_start <= now < ev_end):
        return None

    ev_id = event.get("id")
    if isinstance(ev_id, str) and ev_id.strip() in excluded_event_ids:
        return None

    summary = (event.get("summary") or "").strip()
    desc = event.get("description") or ""
    if summary and ARBEIT_RE.match(summary):
        return None
    if summary and FOCUS_RE.match(summary):
        return None
    if DAY_PLAN_TAG in desc:
        return None

    return summary or "Meeting"


def find_live_meeting(
    personal_events: list[dict],
    work_events: list[dict],
    now: datetime,
    tz,
    excluded_event_ids: set[str] | None = None,
) -> str | None:
    excluded = excluded_event_ids or set()
    for ev in list(work_events or []) + list(personal_events or []):
        matched = is_live_meeting_event(ev, now, tz, excluded)
        if matched is not None:
            return matched
    return None


def _normalize_task_text(text: str) -> str:
    stripped = CHECKBOX_PREFIX_RE.sub("", text).strip()
    return re.sub(r"\s+", " ", stripped).lower()


def _clean_task_display(item) -> str:
    if isinstance(item, str):
        raw = item
    elif isinstance(item, dict):
        raw = item.get("text") or item.get("title") or ""
    else:
        raw = ""
    return CHECKBOX_PREFIX_RE.sub("", str(raw)).strip()


def find_remaining_planned_items(
    planned_items: list,
    daily_note_text: str | None,
) -> list[str]:
    cleaned: list[str] = []
    for item in planned_items or []:
        text = _clean_task_display(item)
        if text:
            cleaned.append(text)
    if not cleaned:
        return []
    if daily_note_text is None:
        return cleaned

    unticked_norms: list[str] = []
    for line in daily_note_text.splitlines():
        m = UNTICKED_RE.match(line)
        if m:
            norm = _normalize_task_text(m.group(1))
            if norm:
                unticked_norms.append(norm)

    unticked_set = set(unticked_norms)
    remaining: list[str] = []
    for item in cleaned:
        norm_item = _normalize_task_text(item)
        if not norm_item:
            continue
        if norm_item in unticked_set or any(norm_item in u for u in unticked_norms):
            remaining.append(item)
    return remaining


def evaluate_checkin_gate(
    plan_data: dict,
    daily_note_text: str | None,
    personal_events: list[dict],
    work_events: list[dict],
    now: datetime,
    tz=None,
    skip_meeting_check: bool = False,
) -> dict:
    if tz is None:
        tz = get_local_tz()
    if not skip_meeting_check:
        excluded = extract_excluded_event_ids(plan_data)
        meeting = find_live_meeting(personal_events, work_events, now, tz, excluded)
        if meeting is not None:
            return {
                "action": "defer",
                "reason": "in_meeting",
                "meeting": meeting,
                "remaining_planned_items": [],
            }

    remaining = find_remaining_planned_items(
        plan_data.get("planned_items") or [],
        daily_note_text,
    )
    if not remaining:
        return {
            "action": "skip",
            "reason": "all_planned_done",
            "meeting": None,
            "remaining_planned_items": [],
        }
    return {
        "action": "run",
        "reason": "remaining_items",
        "meeting": None,
        "remaining_planned_items": remaining,
    }


# @loadValidCreds@

def _fetch_primary_events(creds, day_start: datetime, day_end: datetime) -> list[dict]:
    if creds is None:
        return []
    try:
        import requests

        resp = requests.get(
            "https://www.googleapis.com/calendar/v3/calendars/primary/events",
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
        items = resp.json().get("items") or []
        return items if isinstance(items, list) else []
    except Exception:
        return []


def main() -> int:
    if len(sys.argv) != 7:
        sys.stderr.write(
            "Usage: hey-computer-checkin-gate.py <personal_email> <work_email> <creds_dir> <plan_file> <daily_note_path> <skip_meeting_check>\n"
        )
        return 2

    personal_email, work_email, creds_dir, plan_file, daily_note_path, skip_flag = sys.argv[1:7]
    skip_meeting_check = skip_flag == "1"
    tz = get_local_tz()
    now_override = os.environ.get("CHECKIN_NOW_ISO", "").strip()
    now = _parse_iso_dt(now_override, tz) if now_override else datetime.now(tz)

    try:
        with open(plan_file, "r", encoding="utf-8") as fh:
            plan_data = json.load(fh)
        if not isinstance(plan_data, dict):
            plan_data = {}
    except Exception:
        sys.stdout.write(
            json.dumps(
                {
                    "action": "skip",
                    "reason": "missing_plan",
                    "meeting": None,
                    "remaining_planned_items": [],
                }
            )
            + "\n"
        )
        return 0

    daily_note_text: str | None = None
    if daily_note_path and os.path.isfile(daily_note_path):
        try:
            with open(daily_note_path, "r", encoding="utf-8") as fh:
                daily_note_text = fh.read()
        except Exception:
            daily_note_text = None

    personal_events: list[dict] = []
    work_events: list[dict] = []
    if not skip_meeting_check and creds_dir and os.path.isdir(creds_dir):
        try:
            from auth.credential_store import LocalDirectoryCredentialStore

            store = LocalDirectoryCredentialStore(creds_dir)
            day_start = datetime(now.year, now.month, now.day, 0, 0, 0, tzinfo=tz)
            day_end = day_start + timedelta(days=1)
            if work_email:
                work_events = _fetch_primary_events(
                    _load_valid_creds(store, work_email)[0], day_start, day_end
                )
            if personal_email:
                personal_events = _fetch_primary_events(
                    _load_valid_creds(store, personal_email)[0], day_start, day_end
                )
        except Exception:
            pass

    result = evaluate_checkin_gate(
        plan_data=plan_data,
        daily_note_text=daily_note_text,
        personal_events=personal_events,
        work_events=work_events,
        now=now,
        tz=tz,
        skip_meeting_check=skip_meeting_check,
    )
    sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
