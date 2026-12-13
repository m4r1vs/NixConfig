import argparse
import datetime as dt
import json
import math
import os
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from zoneinfo import ZoneInfo

API_BASE = os.environ.get("BRIGHTSKY_API", "https://api.brightsky.dev").rstrip("/")
GEOCODE_URL = "https://geocoding-api.open-meteo.com/v1/search"
USER_AGENT = "hey-computer-brightsky/0.1 (DWD local weather CLI; https://github.com/m4r1vs/hey-computer)"
DEFAULT_TIMEOUT = 10.0

COMPASS_POINTS = ("N", "NE", "E", "SE", "S", "SW", "W", "NW")
SEVERITY_RANK = {"extreme": 4, "severe": 3, "moderate": 2, "minor": 1, "unknown": 0}


def get_tz() -> ZoneInfo:
    return ZoneInfo(os.environ.get("BRIGHTSKY_TZ", "Europe/Berlin"))


def cache_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME")
    if base:
        return Path(base) / "brightsky-weather"
    return Path.home() / ".cache" / "brightsky-weather"


def _parse_float(value: Optional[str]) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except ValueError:
        return None


def _num(value: Any) -> Optional[float]:
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        return float(value)
    return None


def read_json(path: Path) -> Optional[Any]:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def write_json_atomic(path: Path, payload: Any) -> None:
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(payload, fh, ensure_ascii=False)
            os.replace(tmp_name, path)
        except Exception:
            try:
                os.unlink(tmp_name)
            except OSError:
                pass
            raise
    except OSError:
        pass


def http_get_json(url: str, params: Dict[str, Any], timeout: float = DEFAULT_TIMEOUT) -> Any:
    query = urllib.parse.urlencode([(k, v) for k, v in params.items() if v is not None])
    full_url = f"{url}?{query}" if query else url
    req = urllib.request.Request(
        full_url,
        headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace").strip()[:200]
        if exc.code == 404:
            raise RuntimeError(
                f"Bright Sky has no DWD station data near these coordinates (HTTP 404): {body or exc.reason}"
            ) from exc
        raise RuntimeError(f"HTTP {exc.code} from {url}: {body or exc.reason}") from exc
    except (urllib.error.URLError, TimeoutError, OSError, ValueError) as exc:
        raise RuntimeError(f"request failed ({url}): {exc}") from exc


def wind_compass(degrees: Any) -> str:
    deg = _num(degrees)
    if deg is None:
        return ""
    idx = int(((deg % 360.0) + 22.5) // 45) % 8
    return COMPASS_POINTS[idx]


def feels_like_c(
    temp_c: Optional[float],
    wind_kmh: Optional[float],
    rh_pct: Optional[float] = None,
    dew_point_c: Optional[float] = None,
) -> Optional[float]:
    """Compute wind chill (<=10C & wind>=4.8 km/h) or Australian apparent temp / Steadman approximation."""
    if temp_c is None:
        return None
    w = max(0.0, wind_kmh or 0.0)
    if temp_c <= 10.0 and w >= 4.8:
        chill = 13.12 + 0.6215 * temp_c - 11.37 * (w ** 0.16) + 0.3965 * temp_c * (w ** 0.16)
        return round(chill, 1)
    if temp_c >= 20.0:
        rh = rh_pct
        if rh is None and dew_point_c is not None:
            # Magnus approximation for relative humidity from temp and dew point.
            es = math.exp((17.625 * temp_c) / (243.04 + temp_c))
            ea = math.exp((17.625 * dew_point_c) / (243.04 + dew_point_c))
            rh = max(0.0, min(100.0, 100.0 * ea / es))
        if rh is not None:
            e_hpa = (rh / 100.0) * 6.105 * math.exp((17.27 * temp_c) / (237.7 + temp_c))
            ws_ms = w / 3.6
            at = temp_c + 0.33 * e_hpa - 0.70 * ws_ms - 4.00
            return round(at, 1)
    return round(temp_c, 1)


def parse_iso(raw: Optional[str], tz: ZoneInfo) -> Optional[dt.datetime]:
    if not raw or not isinstance(raw, str):
        return None
    text = raw.replace("Z", "+00:00")
    try:
        parsed = dt.datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=tz)
    return parsed.astimezone(tz)


def parse_date_arg(raw: Optional[str], today: dt.date) -> dt.date:
    if not raw or raw.strip().lower() == "today":
        return today
    lowered = raw.strip().lower()
    if lowered == "tomorrow":
        return today + dt.timedelta(days=1)
    if lowered == "yesterday":
        return today - dt.timedelta(days=1)
    try:
        return dt.date.fromisoformat(lowered)
    except ValueError as exc:
        raise RuntimeError(f"invalid --date {raw!r}: expected today, tomorrow, or YYYY-MM-DD") from exc


def parse_hhmm(raw: str) -> Tuple[int, int]:
    text = raw.strip()
    parts = text.split(":")
    if len(parts) != 2:
        raise RuntimeError(f"invalid time {raw!r}: expected HH:MM")
    try:
        hour, minute = int(parts[0]), int(parts[1])
    except ValueError as exc:
        raise RuntimeError(f"invalid time {raw!r}: expected HH:MM") from exc
    if not (0 <= hour <= 23 and 0 <= minute <= 59):
        raise RuntimeError(f"time out of range {raw!r}: expected 00:00..23:59")
    return hour, minute


def parse_window_spec(raw: str) -> Tuple[int, int]:
    """Parse 'HH:MM-HH:MM' into inclusive-start, inclusive-end hour range (start_h, end_h)."""
    text = raw.strip()
    if "-" not in text:
        raise RuntimeError(f"invalid window {raw!r}: expected HH:MM-HH:MM")
    start_s, end_s = text.split("-", 1)
    sh, sm = parse_hhmm(start_s)
    eh, em = parse_hhmm(end_s)
    start_mins = sh * 60 + sm
    end_mins = eh * 60 + em
    if end_mins < start_mins:
        raise RuntimeError(f"invalid window {raw!r}: end time must not precede start time")
    return sh, eh


def _format_display_name(result: Dict[str, Any], fallback: str) -> str:
    parts: List[str] = []
    for key in ("name", "admin1", "country"):
        val = result.get(key)
        if isinstance(val, str) and val.strip():
            cleaned = val.strip()
            if cleaned.lower() in [p.lower() for p in parts]:
                continue
            if key == "admin1" and parts and parts[0].lower() in cleaned.lower():
                continue
            parts.append(cleaned)
    return ", ".join(parts) if parts else fallback


def resolve_location(
    location: Optional[str],
    lat: Optional[float],
    lon: Optional[float],
    timeout: float = DEFAULT_TIMEOUT,
    cdir: Optional[Path] = None,
) -> Tuple[str, float, float]:
    """Returns (display_name, lat, lon)."""
    env_loc = os.environ.get("BRIGHTSKY_LOCATION", "Hamburg")
    env_lat = _parse_float(os.environ.get("BRIGHTSKY_LAT"))
    env_lon = _parse_float(os.environ.get("BRIGHTSKY_LON"))

    if lat is not None and lon is not None:
        name = (location or "").strip() or f"{lat:.4f}, {lon:.4f}"
        return name, lat, lon

    city = (location if location is not None else env_loc).strip() or "Hamburg"
    if location is None or city.lower() == env_loc.strip().lower():
        if env_lat is not None and env_lon is not None:
            return city, env_lat, env_lon
        if city.lower() == "hamburg":
            return "Hamburg", 53.5511, 9.9937

    target_dir = cache_dir() if cdir is None else cdir
    geocache_path = target_dir / "geocache.json"
    geocache = read_json(geocache_path)
    if not isinstance(geocache, dict):
        geocache = {}

    norm_key = f"city:{city.lower()}"
    entry = geocache.get(norm_key)
    if (
        isinstance(entry, dict)
        and _num(entry.get("lat")) is not None
        and _num(entry.get("lon")) is not None
    ):
        return (
            str(entry.get("display_name") or city),
            float(entry["lat"]),
            float(entry["lon"]),
        )

    resp = http_get_json(
        GEOCODE_URL,
        {"name": city, "count": 5, "language": "en", "format": "json"},
        timeout=timeout,
    )
    results = resp.get("results") if isinstance(resp, dict) else None
    if not isinstance(results, list) or not results:
        raise RuntimeError(f"geocoding found no match for {city!r}")

    # Prefer German locations since Bright Sky serves DWD data.
    picked = results[0]
    for cand in results:
        if str(cand.get("country_code") or "").upper() == "DE":
            picked = cand
            break

    res_lat = float(picked["latitude"])
    res_lon = float(picked["longitude"])
    display_name = _format_display_name(picked, city)
    geocache[norm_key] = {
        "lat": res_lat,
        "lon": res_lon,
        "display_name": display_name,
    }
    write_json_atomic(geocache_path, geocache)
    return display_name, res_lat, res_lon


def fetch_current_weather(lat: float, lon: float, tz_name: str, timeout: float = DEFAULT_TIMEOUT) -> Dict[str, Any]:
    data = http_get_json(
        f"{API_BASE}/current_weather",
        {"lat": f"{lat:.5f}", "lon": f"{lon:.5f}", "tz": tz_name, "units": "dwd"},
        timeout=timeout,
    )
    if not isinstance(data, dict) or not isinstance(data.get("weather"), dict):
        raise RuntimeError("Bright Sky returned an invalid current_weather response")
    return data


def fetch_weather(
    lat: float,
    lon: float,
    date_iso: str,
    last_date_iso: Optional[str],
    tz_name: str,
    timeout: float = DEFAULT_TIMEOUT,
) -> Dict[str, Any]:
    params: Dict[str, Any] = {
        "lat": f"{lat:.5f}",
        "lon": f"{lon:.5f}",
        "date": date_iso,
        "tz": tz_name,
        "units": "dwd",
    }
    if last_date_iso:
        params["last_date"] = last_date_iso
    data = http_get_json(f"{API_BASE}/weather", params, timeout=timeout)
    if not isinstance(data, dict) or not isinstance(data.get("weather"), list):
        raise RuntimeError("Bright Sky returned an invalid weather response")
    return data


def fetch_alerts(lat: float, lon: float, tz_name: str, timeout: float = DEFAULT_TIMEOUT) -> List[Dict[str, Any]]:
    try:
        data = http_get_json(
            f"{API_BASE}/alerts",
            {"lat": f"{lat:.5f}", "lon": f"{lon:.5f}", "tz": tz_name},
            timeout=timeout,
        )
    except RuntimeError:
        return []
    alerts = data.get("alerts") if isinstance(data, dict) else None
    if not isinstance(alerts, list):
        return []
    return [a for a in alerts if isinstance(a, dict)]


def sort_alerts(alerts: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    return sorted(
        alerts,
        key=lambda a: (
            -SEVERITY_RANK.get(str(a.get("severity") or "unknown").lower(), 0),
            str(a.get("onset") or ""),
        ),
    )


def alert_field(alert: Dict[str, Any], base: str, lang: str = "en") -> str:
    primary = f"{base}_{lang}"
    fallback = f"{base}_{'de' if lang == 'en' else 'en'}"
    val = alert.get(primary) or alert.get(fallback) or ""
    return str(val).strip()


def alerts_overlapping(
    alerts: List[Dict[str, Any]],
    start_dt: dt.datetime,
    end_dt: dt.datetime,
    tz: ZoneInfo,
) -> List[Dict[str, Any]]:
    matched: List[Dict[str, Any]] = []
    for alert in sort_alerts(alerts):
        onset = parse_iso(alert.get("onset") or alert.get("effective"), tz)
        expires = parse_iso(alert.get("expires"), tz)
        if onset and onset > end_dt:
            continue
        if expires and expires < start_dt:
            continue
        matched.append(alert)
    return matched


def normalize_hour_record(rec: Dict[str, Any], tz: ZoneInfo) -> Optional[Dict[str, Any]]:
    ts = parse_iso(rec.get("timestamp"), tz)
    if ts is None:
        return None
    temp = _num(rec.get("temperature"))
    dew = _num(rec.get("dew_point"))
    rh = _num(rec.get("relative_humidity"))
    wind = _num(rec.get("wind_speed"))
    gust = _num(rec.get("wind_gust_speed"))
    wind_dir = _num(rec.get("wind_direction"))
    gust_dir = _num(rec.get("wind_gust_direction"))
    precip = _num(rec.get("precipitation"))
    prob = _num(rec.get("precipitation_probability"))
    if prob is None:
        prob = _num(rec.get("precipitation_probability_6h"))
    cond = str(rec.get("condition") or rec.get("icon") or "unknown").strip()
    feels = feels_like_c(temp, wind, rh, dew)
    return {
        "dt": ts,
        "timestamp": ts.isoformat(),
        "time": ts.strftime("%H:%M"),
        "date": ts.date().isoformat(),
        "hour": ts.hour,
        "temperature": temp,
        "feels_like": feels,
        "dew_point": dew,
        "relative_humidity": rh,
        "precipitation": precip if precip is not None else 0.0,
        "precipitation_probability": prob,
        "wind_speed": wind,
        "wind_gust_speed": gust,
        "wind_direction": wind_dir,
        "wind_compass": wind_compass(wind_dir if wind_dir is not None else gust_dir),
        "cloud_cover": _num(rec.get("cloud_cover")),
        "visibility": _num(rec.get("visibility")),
        "condition": cond,
        "icon": str(rec.get("icon") or "").strip(),
    }


def is_ice_risk(rec: Dict[str, Any]) -> bool:
    temp = rec.get("temperature")
    if temp is None:
        return False
    cond = (rec.get("condition") or "").lower()
    if cond in ("sleet", "snow", "hail"):
        return temp <= 2.5
    precip = rec.get("precipitation") or 0.0
    if temp <= 1.0 and precip >= 0.1:
        return True
    dew = rec.get("dew_point")
    rh = rec.get("relative_humidity")
    if temp <= 0.5 and ((dew is not None and (temp - dew) <= 1.5) or (rh is not None and rh >= 90.0)):
        return True
    return False


def hour_risk_score(rec: Dict[str, Any]) -> float:
    """Lower score means better cycling conditions."""
    score = 0.0
    precip = rec.get("precipitation") or 0.0
    prob = rec.get("precipitation_probability") or 0.0
    gust = rec.get("wind_gust_speed") or rec.get("wind_speed") or 0.0
    wind = rec.get("wind_speed") or 0.0
    feels = rec.get("feels_like")
    cond = (rec.get("condition") or "").lower()

    score += precip * 18.0
    score += max(0.0, prob - 20.0) * 0.12
    score += max(0.0, gust - 25.0) * 0.65
    score += max(0.0, wind - 18.0) * 0.45
    if cond in ("thunderstorm", "hail"):
        score += 100.0
    elif cond in ("sleet", "snow"):
        score += 40.0
    if is_ice_risk(rec):
        score += 35.0
    if feels is not None and feels < 2.0:
        score += (2.0 - feels) * 1.5
    return round(score, 2)


def evaluate_commute_window(
    label: str,
    start_h: int,
    end_h: int,
    target_date: dt.date,
    all_hours: List[Dict[str, Any]],
    alerts: List[Dict[str, Any]],
    tz: ZoneInfo,
) -> Dict[str, Any]:
    window_hours = [
        h for h in all_hours if h["date"] == target_date.isoformat() and start_h <= h["hour"] <= end_h
    ]
    start_dt = dt.datetime(target_date.year, target_date.month, target_date.day, start_h, 0, tzinfo=tz)
    end_dt = dt.datetime(target_date.year, target_date.month, target_date.day, end_h, 59, tzinfo=tz)
    win_alerts = alerts_overlapping(alerts, start_dt, end_dt, tz)

    if not window_hours:
        return {
            "label": label,
            "window": f"{start_h:02d}:00-{end_h:02d}:00",
            "verdict": "UNAVAILABLE",
            "reasons": ["no hourly DWD forecast data in window"],
            "gear": [],
            "hours": [],
            "alerts": [],
            "best_hour": None,
            "dry_gap_suggestion": None,
        }

    temps = [h["temperature"] for h in window_hours if h["temperature"] is not None]
    feels_vals = [h["feels_like"] for h in window_hours if h["feels_like"] is not None]
    winds = [h["wind_speed"] for h in window_hours if h["wind_speed"] is not None]
    gusts = [h["wind_gust_speed"] for h in window_hours if h["wind_gust_speed"] is not None]
    probs = [h["precipitation_probability"] for h in window_hours if h["precipitation_probability"] is not None]
    precips = [h["precipitation"] for h in window_hours]

    min_temp = min(temps) if temps else None
    max_temp = max(temps) if temps else None
    min_feels = min(feels_vals) if feels_vals else min_temp
    max_wind = max(winds) if winds else 0.0
    max_gust = max(gusts) if gusts else max_wind
    total_precip = round(sum(precips), 1)
    max_precip = max(precips) if precips else 0.0
    max_prob = max(probs) if probs else None
    has_storm = any((h["condition"] or "").lower() in ("thunderstorm", "hail") for h in window_hours)
    has_winter = any((h["condition"] or "").lower() in ("sleet", "snow") for h in window_hours)
    ice = any(is_ice_risk(h) for h in window_hours)

    max_alert_sev = max(
        (SEVERITY_RANK.get(str(a.get("severity") or "unknown").lower(), 0) for a in win_alerts),
        default=0,
    )

    reasons: List[str] = []
    gear: List[str] = []

    if max_alert_sev >= 3:
        reasons.append("severe/extreme DWD weather warning active")
    elif max_alert_sev == 2:
        reasons.append("moderate DWD weather warning active")
    elif max_alert_sev == 1:
        reasons.append("minor DWD weather warning active")

    if has_storm:
        reasons.append("thunderstorm/hail forecast")
    if has_winter:
        reasons.append("snow/sleet forecast")
    if ice:
        reasons.append("freezing / black-ice risk")
        gear.append("watch for black ice")

    if max_precip >= 4.0:
        reasons.append(f"heavy rain (up to {max_precip:.1f} mm/h)")
        gear.append("full rain gear")
    elif max_precip >= 0.5 or (max_prob is not None and max_prob >= 60 and max_precip >= 0.1):
        prob_s = f", {round(max_prob)}% prob" if max_prob is not None else ""
        reasons.append(f"rain (up to {max_precip:.1f} mm/h, {total_precip:.1f} mm total{prob_s})")
        gear.append("rain jacket + waterproof pants")
    elif max_precip >= 0.1 or (max_prob is not None and max_prob >= 40):
        prob_s = f"{round(max_prob)}% prob" if max_prob is not None else f"{max_precip:.1f} mm/h"
        reasons.append(f"light rain / shower chance ({prob_s})")
        gear.append("pack rain shell")

    if max_gust >= 65.0:
        reasons.append(f"storm gusts up to {round(max_gust)} km/h")
    elif max_gust >= 45.0:
        reasons.append(f"strong wind gusts up to {round(max_gust)} km/h")
        gear.append("expect strong crosswinds")
    elif max_gust >= 35.0:
        reasons.append(f"gusty wind up to {round(max_gust)} km/h")

    if min_feels is not None:
        if min_feels <= 0.0:
            reasons.append(f"freezing wind chill (feels {min_feels:.1f}°C)")
            gear.append("thermal gloves + ear cover + warm layers")
        elif min_feels <= 5.0:
            gear.append("gloves + windproof warm layer")
        elif min_feels <= 10.0:
            gear.append("light windproof layer")

    if max_alert_sev >= 3 or has_storm or max_precip >= 4.0 or max_gust >= 65.0 or (ice and max_precip >= 0.2):
        verdict = "AVOID"
    elif (max_precip >= 0.5 or (max_prob is not None and max_prob >= 60 and max_precip >= 0.1)) and max_gust >= 45.0:
        verdict = "RAIN + WIND"
    elif max_precip >= 0.5 or (max_prob is not None and max_prob >= 60 and max_precip >= 0.1):
        verdict = "RAIN GEAR"
    elif max_gust >= 45.0 or max_alert_sev == 2:
        verdict = "WINDY / CAUTION"
    elif max_precip >= 0.1 or (max_prob is not None and max_prob >= 40) or max_gust >= 35.0 or ice or max_alert_sev == 1 or (min_feels is not None and min_feels <= 2.0):
        verdict = "OK / LAYER UP"
    else:
        verdict = "GOOD"

    best_in_window = min(window_hours, key=hour_risk_score)
    best_score = hour_risk_score(best_in_window)

    # If the window is wet or gusty, check +/- 1h adjacent slots for a noticeably cleaner ride gap.
    dry_gap: Optional[str] = None
    if verdict in ("AVOID", "RAIN + WIND", "RAIN GEAR", "WINDY / CAUTION") or max_precip >= 0.2:
        nearby = [
            h
            for h in all_hours
            if h["date"] == target_date.isoformat()
            and (start_h - 1) <= h["hour"] <= (end_h + 1)
            and not (start_h <= h["hour"] <= end_h)
        ]
        if nearby:
            best_nearby = min(nearby, key=hour_risk_score)
            if hour_risk_score(best_nearby) + 3.0 < best_score and best_nearby["precipitation"] <= 0.1:
                g_str = f", gusts {round(best_nearby['wind_gust_speed'])} km/h" if best_nearby["wind_gust_speed"] is not None else ""
                dry_gap = (
                    f"{best_nearby['time']} is cleaner ({best_nearby['precipitation']:.1f} mm/h{g_str})"
                )

    return {
        "label": label,
        "window": f"{start_h:02d}:00-{end_h:02d}:00",
        "verdict": verdict,
        "temp_min": min_temp,
        "temp_max": max_temp,
        "feels_min": min_feels,
        "total_precip_mm": total_precip,
        "max_precip_mm": max_precip,
        "max_precip_prob": max_prob,
        "max_wind_kmh": round(max_wind, 1),
        "max_gust_kmh": round(max_gust, 1),
        "ice_risk": ice,
        "reasons": reasons,
        "gear": gear,
        "best_hour": best_in_window["time"],
        "dry_gap_suggestion": dry_gap,
        "alerts": [
            {
                "severity": a.get("severity"),
                "headline": alert_field(a, "headline", "en"),
                "onset": a.get("onset"),
                "expires": a.get("expires"),
            }
            for a in win_alerts
        ],
        "hours": [
            {k: v for k, v in h.items() if k != "dt"}
            for h in window_hours
        ],
    }


def _fmt_temp(val: Optional[float]) -> str:
    if val is None:
        return "--°C"
    rounded = round(val, 1)
    if rounded == 0.0:
        rounded = 0.0
    return f"{rounded:.1f}°C"


def _fmt_temp_padded(val: Optional[float]) -> str:
    if val is None:
        return "   --°C"
    rounded = round(val, 1)
    if rounded == 0.0:
        rounded = 0.0
    return f"{rounded:>5.1f}°C"


def _fmt_hour_line(h: Dict[str, Any]) -> str:
    t_str = _fmt_temp_padded(h["temperature"])
    f_str = f"feels {_fmt_temp_padded(h['feels_like'])}"
    rain_s = f"{h['precipitation']:.1f} mm"
    if h["precipitation_probability"] is not None:
        rain_s += f" ({round(h['precipitation_probability']):>3d}%)"
    else:
        rain_s += "      "
    w_val = round(h["wind_speed"]) if h["wind_speed"] is not None else None
    g_val = round(h["wind_gust_speed"]) if h["wind_gust_speed"] is not None else None
    if w_val is not None and g_val is not None:
        wind_s = f"{w_val:>2d}/{g_val:<2d} km/h {h['wind_compass']:<2s}"
    elif w_val is not None:
        wind_s = f"{w_val:>2d} km/h {h['wind_compass']:<2s}   "
    else:
        wind_s = "-- km/h      "
    cond = h["condition"]
    return f"  {h['time']}  {t_str} ({f_str}) | rain {rain_s} | wind/gust {wind_s} | {cond}"


def cmd_now(args: argparse.Namespace) -> int:
    tz = get_tz()
    display_name, lat, lon = resolve_location(args.location, args.lat, args.lon, timeout=args.timeout)
    cur_data = fetch_current_weather(lat, lon, tz.key, timeout=args.timeout)
    alerts = sort_alerts(fetch_alerts(lat, lon, tz.key, timeout=args.timeout))

    w = cur_data["weather"]
    sources = cur_data.get("sources") or []
    station = sources[0] if sources and isinstance(sources[0], dict) else {}

    temp = _num(w.get("temperature"))
    dew = _num(w.get("dew_point"))
    rh = _num(w.get("relative_humidity"))
    wind = _num(w.get("wind_speed_10"))
    if wind is None:
        wind = _num(w.get("wind_speed_30"))
    gust = _num(w.get("wind_gust_speed_10"))
    if gust is None:
        gust = _num(w.get("wind_gust_speed_30"))
    wind_dir = _num(w.get("wind_direction_10"))
    if wind_dir is None:
        wind_dir = _num(w.get("wind_direction_30"))
    precip10 = _num(w.get("precipitation_10")) or 0.0
    precip60 = _num(w.get("precipitation_60")) or 0.0
    feels = feels_like_c(temp, wind, rh, dew)
    cond = str(w.get("condition") or w.get("icon") or "unknown")
    ts = parse_iso(w.get("timestamp"), tz)

    if args.json:
        print(
            json.dumps(
                {
                    "location": {"name": display_name, "lat": lat, "lon": lon},
                    "station": {
                        "name": station.get("station_name"),
                        "dwd_station_id": station.get("dwd_station_id"),
                        "distance_m": station.get("distance"),
                    },
                    "timestamp": ts.isoformat() if ts else w.get("timestamp"),
                    "temperature": temp,
                    "feels_like": feels,
                    "dew_point": dew,
                    "relative_humidity": rh,
                    "condition": cond,
                    "icon": w.get("icon"),
                    "precipitation_10m": precip10,
                    "precipitation_60m": precip60,
                    "wind_speed_kmh": wind,
                    "wind_gust_kmh": gust,
                    "wind_direction": wind_dir,
                    "wind_compass": wind_compass(wind_dir),
                    "cloud_cover": _num(w.get("cloud_cover")),
                    "visibility_m": _num(w.get("visibility")),
                    "alerts": alerts,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    station_name = station.get("station_name") or "DWD station"
    dist_km = f" ({round(station['distance'] / 1000.0, 1)} km)" if _num(station.get("distance")) is not None else ""
    time_s = ts.strftime("%Y-%m-%d %H:%M %Z") if ts else str(w.get("timestamp") or "")
    print(f"DWD Current Weather — {display_name} [{station_name}{dist_km}, {time_s}]")
    print(f"  Temperature: {_fmt_temp(temp)} (feels like {_fmt_temp(feels)}), {cond}")
    w_s = f"{round(wind)} km/h" if wind is not None else "--"
    g_s = f", gusts {round(gust)} km/h" if gust is not None else ""
    d_s = f" {wind_compass(wind_dir)}" if wind_dir is not None else ""
    print(f"  Wind:        {w_s}{d_s}{g_s}")
    print(f"  Rain:        {precip10:.1f} mm (last 10m), {precip60:.1f} mm (last 60m)")
    extras = []
    if rh is not None:
        extras.append(f"humidity {round(rh)}%")
    if dew is not None:
        extras.append(f"dew point {_fmt_temp(dew)}")
    if _num(w.get("cloud_cover")) is not None:
        extras.append(f"clouds {round(float(w['cloud_cover']))}%")
    if _num(w.get("visibility")) is not None:
        extras.append(f"visibility {round(float(w['visibility']) / 1000.0, 1)} km")
    if extras:
        print(f"  Details:     {', '.join(extras)}")
    if alerts:
        print(f"  DWD Alerts:  {len(alerts)} active")
        for a in alerts[:3]:
            sev = str(a.get("severity") or "unknown").upper()
            print(f"    - [{sev}] {alert_field(a, 'headline', 'en')}")
    else:
        print("  DWD Alerts:  none")
    return 0


def _load_hourly_span(
    lat: float,
    lon: float,
    start_date: dt.date,
    end_date: dt.date,
    tz: ZoneInfo,
    timeout: float,
) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    raw = fetch_weather(
        lat,
        lon,
        start_date.isoformat(),
        end_date.isoformat() if end_date != start_date else None,
        tz.key,
        timeout=timeout,
    )
    hours: List[Dict[str, Any]] = []
    seen = set()
    for item in raw.get("weather", []):
        if not isinstance(item, dict):
            continue
        norm = normalize_hour_record(item, tz)
        if norm is None or norm["timestamp"] in seen:
            continue
        seen.add(norm["timestamp"])
        hours.append(norm)
    hours.sort(key=lambda r: r["dt"])
    sources = [s for s in (raw.get("sources") or []) if isinstance(s, dict)]
    return hours, sources


def cmd_hourly(args: argparse.Namespace) -> int:
    tz = get_tz()
    now = dt.datetime.now(tz)
    target_date = parse_date_arg(args.date, now.date())
    display_name, lat, lon = resolve_location(args.location, args.lat, args.lon, timeout=args.timeout)

    span_end = target_date + dt.timedelta(days=1) if (args.from_time is None and args.to_time is None and target_date == now.date()) else target_date
    hours, _ = _load_hourly_span(lat, lon, target_date, span_end, tz, args.timeout)
    alerts = sort_alerts(fetch_alerts(lat, lon, tz.key, timeout=args.timeout))

    if args.from_time or args.to_time:
        sh = parse_hhmm(args.from_time)[0] if args.from_time else 0
        eh = parse_hhmm(args.to_time)[0] if args.to_time else 23
        selected = [h for h in hours if h["date"] == target_date.isoformat() and sh <= h["hour"] <= eh]
    elif target_date == now.date():
        floor_dt = now.replace(minute=0, second=0, microsecond=0)
        selected = [h for h in hours if h["dt"] >= floor_dt][: args.hours]
    else:
        selected = [h for h in hours if h["date"] == target_date.isoformat()][: args.hours]

    if selected:
        win_alerts = alerts_overlapping(alerts, selected[0]["dt"], selected[-1]["dt"] + dt.timedelta(minutes=59), tz)
    else:
        win_alerts = alerts

    if args.json:
        print(
            json.dumps(
                {
                    "location": {"name": display_name, "lat": lat, "lon": lon},
                    "date": target_date.isoformat(),
                    "hours": [{k: v for k, v in h.items() if k != "dt"} for h in selected],
                    "alerts": win_alerts,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    print(f"DWD Hourly Forecast — {display_name} ({target_date.isoformat()})")
    if not selected:
        print("  No hourly records available.")
        return 0

    temps = [h["temperature"] for h in selected if h["temperature"] is not None]
    gusts = [h["wind_gust_speed"] for h in selected if h["wind_gust_speed"] is not None]
    tot_rain = round(sum(h["precipitation"] for h in selected), 1)
    t_range = f"{min(temps):.1f}..{max(temps):.1f}°C" if temps else "--"
    g_max = f"{round(max(gusts))} km/h" if gusts else "--"
    print(f"  Summary: {t_range}, total rain {tot_rain:.1f} mm, max gust {g_max}")
    if win_alerts:
        for a in win_alerts[:3]:
            sev = str(a.get("severity") or "unknown").upper()
            print(f"  DWD ALERT [{sev}]: {alert_field(a, 'headline', 'en')}")

    cur_date = None
    for h in selected:
        if h["date"] != cur_date:
            cur_date = h["date"]
            if cur_date != target_date.isoformat():
                print(f"  -- {cur_date} --")
        print(_fmt_hour_line(h))
    return 0


def cmd_commute(args: argparse.Namespace) -> int:
    tz = get_tz()
    now = dt.datetime.now(tz)
    target_date = parse_date_arg(args.date, now.date())
    display_name, lat, lon = resolve_location(args.location, args.lat, args.lon, timeout=args.timeout)

    windows: List[Tuple[str, int, int]] = []
    if args.window:
        for idx, spec in enumerate(args.window, 1):
            sh, eh = parse_window_spec(spec)
            label = f"Ride {idx}" if len(args.window) > 1 else "Ride"
            windows.append((label, sh, eh))
    else:
        m_sh, m_eh = parse_window_spec(args.morning)
        e_sh, e_eh = parse_window_spec(args.evening)
        windows.append(("Morning commute", m_sh, m_eh))
        windows.append(("Evening commute", e_sh, e_eh))

    hours, _ = _load_hourly_span(lat, lon, target_date, target_date, tz, args.timeout)
    alerts = sort_alerts(fetch_alerts(lat, lon, tz.key, timeout=args.timeout))

    evaluated = [
        evaluate_commute_window(label, sh, eh, target_date, hours, alerts, tz)
        for label, sh, eh in windows
    ]

    if args.json:
        print(
            json.dumps(
                {
                    "location": {"name": display_name, "lat": lat, "lon": lon},
                    "date": target_date.isoformat(),
                    "windows": evaluated,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    print(f"Bike Commute Forecast (DWD / Bright Sky) — {display_name} ({target_date.isoformat()})")
    for w in evaluated:
        t_part = (
            f"{w['temp_min']:.1f}..{w['temp_max']:.1f}°C (feels min {w['feels_min']:.1f}°C)"
            if w.get("temp_min") is not None
            else "--"
        )
        prob_part = f", max prob {round(w['max_precip_prob'])}%" if w.get("max_precip_prob") is not None else ""
        print(f"\n{w['label']} ({w['window']}): {w['verdict']}")
        print(
            f"  Temp: {t_part} | Rain: {w.get('total_precip_mm', 0.0):.1f} mm "
            f"(peak {w.get('max_precip_mm', 0.0):.1f} mm/h{prob_part}) | "
            f"Wind/Gust max: {round(w.get('max_wind_kmh', 0.0))}/{round(w.get('max_gust_kmh', 0.0))} km/h"
        )
        if w["reasons"]:
            print(f"  Factors: {'; '.join(w['reasons'])}")
        if w["gear"]:
            print(f"  Gear:    {', '.join(w['gear'])}")
        if w["best_hour"]:
            hint = f"best slot {w['best_hour']}"
            if w["dry_gap_suggestion"]:
                hint += f" (shift option: {w['dry_gap_suggestion']})"
            print(f"  Timing:  {hint}")
        for a in w["alerts"]:
            sev = str(a.get("severity") or "unknown").upper()
            print(f"  ALERT [{sev}]: {a['headline']}")
        for h in w["hours"]:
            print(_fmt_hour_line(h))
    return 0


def cmd_alerts(args: argparse.Namespace) -> int:
    tz = get_tz()
    display_name, lat, lon = resolve_location(args.location, args.lat, args.lon, timeout=args.timeout)
    alerts = sort_alerts(fetch_alerts(lat, lon, tz.key, timeout=args.timeout))

    if args.json:
        print(
            json.dumps(
                {
                    "location": {"name": display_name, "lat": lat, "lon": lon},
                    "count": len(alerts),
                    "alerts": alerts,
                },
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    if not alerts:
        print(f"No active DWD weather warnings for {display_name}.")
        return 0

    print(f"Active DWD Weather Warnings — {display_name} ({len(alerts)})")
    for a in alerts:
        sev = str(a.get("severity") or "unknown").upper()
        onset = parse_iso(a.get("onset") or a.get("effective"), tz)
        expires = parse_iso(a.get("expires"), tz)
        o_s = onset.strftime("%Y-%m-%d %H:%M") if onset else "?"
        e_s = expires.strftime("%Y-%m-%d %H:%M") if expires else "?"
        headline = alert_field(a, "headline", args.lang) or alert_field(a, "event", args.lang) or "DWD Warning"
        desc = alert_field(a, "description", args.lang)
        instr = alert_field(a, "instruction", args.lang)
        print(f"\n[{sev}] {headline} ({o_s} -> {e_s})")
        if desc:
            print(f"  {desc}")
        if instr:
            print(f"  Advice: {instr}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--location", default=None, help="City/place name (default: BRIGHTSKY_LOCATION / Hamburg)")
    common.add_argument("--lat", type=float, default=None, help="Explicit latitude")
    common.add_argument("--lon", type=float, default=None, help="Explicit longitude")
    common.add_argument("--timeout", type=float, default=DEFAULT_TIMEOUT, help="HTTP timeout in seconds")
    common.add_argument("--json", action="store_true", help="Output structured JSON")

    p = argparse.ArgumentParser(
        prog="brightsky",
        description="Official DWD local weather, hourly forecast, bike-commute check, and warnings via Bright Sky",
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    p_now = sub.add_parser("now", parents=[common], help="Current DWD station weather & active alerts")
    p_now.set_defaults(func=cmd_now)

    p_hourly = sub.add_parser("hourly", parents=[common], help="Hourly DWD forecast (rain, wind gusts, temp)")
    p_hourly.add_argument("--date", default="today", help="today, tomorrow, or YYYY-MM-DD")
    p_hourly.add_argument("--hours", type=int, default=12, help="Number of hours to display (default: 12)")
    p_hourly.add_argument("--from", dest="from_time", default=None, help="Start hour HH:MM on --date")
    p_hourly.add_argument("--to", dest="to_time", default=None, help="End hour HH:MM on --date")
    p_hourly.set_defaults(func=cmd_hourly)

    p_commute = sub.add_parser("commute", parents=[common], help="Bike-commute forecast with rain/gust/ice verdict")
    p_commute.add_argument("--date", default="today", help="today, tomorrow, or YYYY-MM-DD")
    p_commute.add_argument("--morning", default="08:00-10:00", help="Morning commute window HH:MM-HH:MM")
    p_commute.add_argument("--evening", default="17:00-19:00", help="Evening commute window HH:MM-HH:MM")
    p_commute.add_argument(
        "--window",
        action="append",
        default=[],
        help="Custom ride window HH:MM-HH:MM (repeatable; replaces default morning/evening)",
    )
    p_commute.set_defaults(func=cmd_commute)

    p_alerts = sub.add_parser("alerts", parents=[common], help="Official active DWD weather warnings")
    p_alerts.add_argument("--lang", choices=("en", "de"), default="en", help="Warning text language")
    p_alerts.set_defaults(func=cmd_alerts)

    return p


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return args.func(args)
    except RuntimeError as exc:
        print(f"brightsky: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
