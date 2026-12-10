import argparse
import datetime
import html
import json
import os
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

FORECAST_URL = "https://api.open-meteo.com/v1/forecast"
GEOCODE_URL = "https://geocoding-api.open-meteo.com/v1/search"
USER_AGENT = "NixConfig-weather/1.0 (+https://open-meteo.com)"

DEFAULT_WAYBAR_TTL = 1200  # 20 minutes (Waybar polls every 30 min)
DEFAULT_HYPRLOCK_TTL = 1200  # Reuse Waybar's cache when fresh
DEFAULT_SUMMARY_TTL = 300  # 5 minutes for on-demand voice queries

# WMO weather interpretation codes:
# code -> (label, day_icon, night_icon, waybar_class)
WMO_CODES: Dict[int, Tuple[str, str, str, str]] = {
    0: ("Clear sky", "󰖙", "󰖔", "clear"),
    1: ("Mainly clear", "󰖙", "󰖔", "clear"),
    2: ("Partly cloudy", "󰖕", "󰼱", "partly_cloudy"),
    3: ("Overcast", "󰖐", "󰖐", "cloudy"),
    45: ("Fog", "󰖑", "󰖑", "fog"),
    48: ("Rime fog", "󰖑", "󰖑", "fog"),
    51: ("Light drizzle", "󰖗", "󰖗", "drizzle"),
    53: ("Drizzle", "󰖗", "󰖗", "drizzle"),
    55: ("Dense drizzle", "󰖗", "󰖗", "drizzle"),
    56: ("Light freezing drizzle", "󰙿", "󰙿", "freezing_rain"),
    57: ("Freezing drizzle", "󰙿", "󰙿", "freezing_rain"),
    61: ("Light rain", "󰖗", "󰖗", "rain"),
    63: ("Moderate rain", "󰖖", "󰖖", "rain"),
    65: ("Heavy rain", "󰖖", "󰖖", "heavy_rain"),
    66: ("Light freezing rain", "󰙿", "󰙿", "freezing_rain"),
    67: ("Heavy freezing rain", "󰙿", "󰙿", "freezing_rain"),
    71: ("Light snow", "󰼶", "󰼶", "snow"),
    73: ("Moderate snow", "󰖘", "󰖘", "snow"),
    75: ("Heavy snow", "󰖘", "󰖘", "snow"),
    77: ("Snow grains", "󰼶", "󰼶", "snow"),
    80: ("Light rain showers", "󰖗", "󰖗", "rain"),
    81: ("Rain showers", "󰖖", "󰖖", "rain"),
    82: ("Heavy rain showers", "󰖖", "󰖖", "heavy_rain"),
    85: ("Light snow showers", "󰼶", "󰼶", "snow"),
    86: ("Heavy snow showers", "󰖘", "󰖘", "snow"),
    95: ("Thunderstorm", "󰖓", "󰖓", "thunderstorm"),
    96: ("Thunderstorm with hail", "󰙾", "󰙾", "thunderstorm"),
    99: ("Severe thunderstorm with hail", "󰙾", "󰙾", "thunderstorm"),
}

COMPASS_POINTS = ("N", "NE", "E", "SE", "S", "SW", "W", "NW")


def cache_dir() -> Path:
    base = os.environ.get("XDG_CACHE_HOME")
    if base:
        return Path(base) / "open-meteo-weather"
    return Path.home() / ".cache" / "open-meteo-weather"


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


def http_get_json(url: str, params: Dict[str, Any], timeout: float) -> Any:
    query = urllib.parse.urlencode(params)
    req = urllib.request.Request(
        f"{url}?{query}",
        headers={"User-Agent": USER_AGENT, "Accept": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def wmo_info(code: Any, is_day: Any = 1) -> Tuple[str, str, str]:
    try:
        key = int(code)
    except (TypeError, ValueError):
        return ("Unknown", "󰖐", "unknown")
    label, day_icon, night_icon, css_class = WMO_CODES.get(
        key, ("Unknown", "󰖐", "󰖐", "unknown")
    )
    icon = day_icon if (is_day is None or int(is_day) != 0) else night_icon
    return (label, icon, css_class)


def wind_compass(degrees: Any) -> str:
    try:
        deg = float(degrees) % 360.0
    except (TypeError, ValueError):
        return ""
    idx = int((deg + 22.5) // 45) % 8
    return COMPASS_POINTS[idx]


def _parse_float(value: Optional[str]) -> Optional[float]:
    if value is None or value == "":
        return None
    try:
        return float(value)
    except ValueError:
        return None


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
    location: str,
    lat: Optional[float],
    lon: Optional[float],
    timeout: float,
    cdir: Path,
) -> Tuple[str, str, float, float]:
    """Returns (location_key, display_name, lat, lon)."""
    if lat is not None and lon is not None:
        key = f"coords:{lat:.4f},{lon:.4f}"
        name = location.strip() if location.strip() else f"{lat:.2f}, {lon:.2f}"
        return (key, name, lat, lon)

    city = location.strip() or "Hamburg"
    norm_key = f"city:{city.lower()}"
    geocache_path = cdir / "geocache.json"
    geocache = read_json(geocache_path)
    if not isinstance(geocache, dict):
        geocache = {}

    entry = geocache.get(norm_key)
    if (
        isinstance(entry, dict)
        and isinstance(entry.get("lat"), (int, float))
        and isinstance(entry.get("lon"), (int, float))
    ):
        return (
            norm_key,
            str(entry.get("display_name") or city),
            float(entry["lat"]),
            float(entry["lon"]),
        )

    resp = http_get_json(
        GEOCODE_URL,
        {"name": city, "count": 1, "language": "en", "format": "json"},
        timeout=timeout,
    )
    results = resp.get("results") if isinstance(resp, dict) else None
    if not isinstance(results, list) or not results:
        raise RuntimeError(f"Open-Meteo geocoding found no match for '{city}'")

    first = results[0]
    res_lat = float(first["latitude"])
    res_lon = float(first["longitude"])
    display_name = _format_display_name(first, city)

    geocache[norm_key] = {
        "lat": res_lat,
        "lon": res_lon,
        "display_name": display_name,
    }
    write_json_atomic(geocache_path, geocache)
    return (norm_key, display_name, res_lat, res_lon)


def fetch_forecast(lat: float, lon: float, timeout: float) -> Dict[str, Any]:
    data = http_get_json(
        FORECAST_URL,
        {
            "latitude": lat,
            "longitude": lon,
            "timezone": "auto",
            "forecast_days": 3,
            "current": ",".join(
                [
                    "temperature_2m",
                    "apparent_temperature",
                    "relative_humidity_2m",
                    "precipitation",
                    "weather_code",
                    "wind_speed_10m",
                    "wind_direction_10m",
                    "is_day",
                ]
            ),
            "hourly": ",".join(
                [
                    "temperature_2m",
                    "precipitation_probability",
                    "precipitation",
                    "weather_code",
                    "is_day",
                ]
            ),
            "daily": ",".join(
                [
                    "weather_code",
                    "temperature_2m_max",
                    "temperature_2m_min",
                    "sunrise",
                    "sunset",
                    "precipitation_probability_max",
                    "precipitation_sum",
                ]
            ),
        },
        timeout=timeout,
    )
    if not isinstance(data, dict) or not isinstance(data.get("current"), dict):
        raise RuntimeError("Open-Meteo returned an invalid forecast response")
    return data


def get_weather(
    location: str,
    lat: Optional[float],
    lon: Optional[float],
    ttl: int,
    refresh: bool,
    timeout: float,
    now: Optional[float] = None,
    cdir: Optional[Path] = None,
) -> Tuple[Optional[Dict[str, Any]], bool, Optional[str]]:
    """Returns (cached_envelope, is_stale, error_message)."""
    now_ts = time.time() if now is None else now
    target_dir = cache_dir() if cdir is None else cdir
    forecast_path = target_dir / "forecast.json"

    expected_key = (
        f"coords:{lat:.4f},{lon:.4f}"
        if (lat is not None and lon is not None)
        else f"city:{(location.strip() or 'Hamburg').lower()}"
    )

    cached = read_json(forecast_path)
    matching_cache: Optional[Dict[str, Any]] = None
    if (
        isinstance(cached, dict)
        and cached.get("location_key") == expected_key
        and isinstance(cached.get("data"), dict)
        and isinstance(cached["data"].get("current"), dict)
    ):
        matching_cache = cached
        fetched_at = float(cached.get("fetched_at") or 0)
        if not refresh and (now_ts - fetched_at) < ttl:
            return (matching_cache, False, None)

    try:
        loc_key, display_name, res_lat, res_lon = resolve_location(
            location, lat, lon, timeout=timeout, cdir=target_dir
        )
        data = fetch_forecast(res_lat, res_lon, timeout=timeout)
        envelope: Dict[str, Any] = {
            "fetched_at": now_ts,
            "location_key": loc_key,
            "display_name": display_name,
            "lat": res_lat,
            "lon": res_lon,
            "data": data,
        }
        write_json_atomic(forecast_path, envelope)
        return (envelope, False, None)
    except (urllib.error.URLError, TimeoutError, OSError, ValueError, RuntimeError) as exc:
        err = f"Open-Meteo error: {exc}"
        if matching_cache is not None:
            return (matching_cache, True, err)
        return (None, True, err)


def _format_day_heading(date_str: str, index: int) -> str:
    if index == 0:
        return f"Today, {date_str}"
    if index == 1:
        return f"Tomorrow, {date_str}"
    try:
        dt = datetime.date.fromisoformat(date_str)
        return f"{dt.strftime('%A')}, {date_str}"
    except ValueError:
        return date_str


def _time_part(iso_str: Any) -> str:
    if isinstance(iso_str, str) and "T" in iso_str:
        return iso_str.split("T", 1)[1][:5]
    return ""


def _safe_list_get(mapping: Dict[str, Any], key: str, idx: int, default: Any = None) -> Any:
    values = mapping.get(key)
    if isinstance(values, list) and 0 <= idx < len(values) and values[idx] is not None:
        return values[idx]
    return default


def format_waybar_payload(envelope: Dict[str, Any], stale: bool = False) -> Dict[str, str]:
    data = envelope["data"]
    cur = data["current"]
    display_name = str(envelope.get("display_name") or "Unknown")

    temp = round(float(cur.get("temperature_2m", 0.0)))
    feels = round(float(cur.get("apparent_temperature", temp)))
    humidity = round(float(cur.get("relative_humidity_2m", 0.0)))
    wind = round(float(cur.get("wind_speed_10m", 0.0)))
    wind_dir = wind_compass(cur.get("wind_direction_10m"))
    precip = float(cur.get("precipitation", 0.0) or 0.0)
    label, icon, css_class = wmo_info(cur.get("weather_code"), cur.get("is_day", 1))

    wind_str = f"{wind} km/h {wind_dir}".strip()
    lines: List[str] = [
        f"<b>{html.escape(label)}</b> {temp}°C",
        f"Feels Like: {feels}°C",
        f"Wind: {html.escape(wind_str)}",
        f"Humidity: {humidity}%",
    ]
    if precip > 0:
        lines.append(f"Precipitation: {precip:.1f} mm")
    lines.append(f"Location: {html.escape(display_name)}")

    daily = data.get("daily") if isinstance(data.get("daily"), dict) else {}
    hourly = data.get("hourly") if isinstance(data.get("hourly"), dict) else {}
    daily_dates = daily.get("time") if isinstance(daily.get("time"), list) else []
    hourly_times = hourly.get("time") if isinstance(hourly.get("time"), list) else []

    current_time = str(cur.get("time") or "")
    current_date = current_time.split("T", 1)[0] if "T" in current_time else ""
    current_hour = 0
    if "T" in current_time:
        try:
            current_hour = int(current_time.split("T", 1)[1].split(":", 1)[0])
        except ValueError:
            current_hour = 0
    min_today_slot = (current_hour // 3) * 3

    hourly_by_date: Dict[str, List[Tuple[int, int]]] = {}
    for idx, ts in enumerate(hourly_times):
        if not isinstance(ts, str) or "T" not in ts:
            continue
        d_str, t_str = ts.split("T", 1)
        try:
            hour = int(t_str.split(":", 1)[0])
        except ValueError:
            continue
        if hour % 3 != 0:
            continue
        hourly_by_date.setdefault(d_str, []).append((hour, idx))

    for day_idx, date_str in enumerate(daily_dates[:3]):
        if not isinstance(date_str, str):
            continue
        heading = _format_day_heading(date_str, day_idx)
        t_max = _safe_list_get(daily, "temperature_2m_max", day_idx)
        t_min = _safe_list_get(daily, "temperature_2m_min", day_idx)
        sunrise = _time_part(_safe_list_get(daily, "sunrise", day_idx))
        sunset = _time_part(_safe_list_get(daily, "sunset", day_idx))
        p_prob = _safe_list_get(daily, "precipitation_probability_max", day_idx)

        meta_parts: List[str] = []
        if t_max is not None:
            meta_parts.append(f"󰳡 {round(float(t_max))}°")
        if t_min is not None:
            meta_parts.append(f"󰳛 {round(float(t_min))}°")
        if sunrise:
            meta_parts.append(f"󰖜 {sunrise}")
        if sunset:
            meta_parts.append(f"󰖛 {sunset}")
        if p_prob is not None:
            meta_parts.append(f"󰖎 {round(float(p_prob))}%")

        lines.append("")
        lines.append(f"<b>{html.escape(heading)}</b>")
        if meta_parts:
            lines.append(" ".join(meta_parts))

        for hour, h_idx in hourly_by_date.get(date_str, []):
            if date_str == current_date and hour < min_today_slot:
                continue
            h_temp = _safe_list_get(hourly, "temperature_2m", h_idx)
            h_code = _safe_list_get(hourly, "weather_code", h_idx)
            h_is_day = _safe_list_get(hourly, "is_day", h_idx, 1)
            h_prob = _safe_list_get(hourly, "precipitation_probability", h_idx)
            h_mm = _safe_list_get(hourly, "precipitation", h_idx, 0.0)
            h_label, h_icon, _ = wmo_info(h_code, h_is_day)
            t_disp = f"{round(float(h_temp)):>3d}°" if h_temp is not None else " --°"

            extras: List[str] = []
            if h_prob is not None and round(float(h_prob)) > 0:
                extras.append(f"{round(float(h_prob))}%")
            if h_mm is not None and float(h_mm) >= 0.1:
                extras.append(f"{float(h_mm):.1f} mm")
            extra_str = f" ({', '.join(extras)})" if extras else ""
            lines.append(f"{hour:02d} {h_icon} {t_disp} {html.escape(h_label)}{extra_str}")

    if stale:
        fetched_at = float(envelope.get("fetched_at") or 0)
        if fetched_at > 0:
            ts_str = datetime.datetime.fromtimestamp(fetched_at).strftime("%H:%M")
            lines.append("")
            lines.append(f"<i>Cached from {ts_str} (offline)</i>")

    return {
        "text": f"{icon} {temp}°C",
        "tooltip": "\n".join(lines),
        "class": css_class,
    }


def format_hyprlock(envelope: Dict[str, Any]) -> str:
    cur = envelope["data"]["current"]
    temp = round(float(cur.get("temperature_2m", 0.0)))
    _, icon, _ = wmo_info(cur.get("weather_code"), cur.get("is_day", 1))
    return f"{icon} {temp}°"


def format_summary(envelope: Dict[str, Any]) -> str:
    cur = envelope["data"]["current"]
    temp = round(float(cur.get("temperature_2m", 0.0)))
    feels = round(float(cur.get("apparent_temperature", temp)))
    wind = round(float(cur.get("wind_speed_10m", 0.0)))
    wind_dir = wind_compass(cur.get("wind_direction_10m"))
    precip = float(cur.get("precipitation", 0.0) or 0.0)
    label, icon, _ = wmo_info(cur.get("weather_code"), cur.get("is_day", 1))
    wind_str = f"{wind} km/h {wind_dir}".strip()
    return f"{icon} {temp}°C (feels like {feels}°C), {label}, {wind_str}, {precip:.1f} mm"


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Open-Meteo weather CLI for Waybar, Hyprlock, and notifications")
    parser.add_argument("mode", choices=("waybar", "hyprlock", "summary"))
    parser.add_argument("--location", default=None, help="City/place name to geocode via Open-Meteo")
    parser.add_argument("--lat", type=float, default=None, help="Explicit latitude")
    parser.add_argument("--lon", type=float, default=None, help="Explicit longitude")
    parser.add_argument("--refresh", action="store_true", help="Bypass cache TTL and fetch fresh data")
    parser.add_argument("--timeout", type=float, default=None, help="HTTP timeout in seconds")
    return parser


def main(argv: Optional[List[str]] = None) -> int:
    args = build_parser().parse_args(argv)

    env_location = os.environ.get("WEATHER_LOCATION", "Hamburg")
    env_lat = _parse_float(os.environ.get("WEATHER_LAT"))
    env_lon = _parse_float(os.environ.get("WEATHER_LON"))

    location = args.location if args.location is not None else env_location
    if args.lat is not None and args.lon is not None:
        lat, lon = args.lat, args.lon
    elif args.location is not None and args.location.strip().lower() != env_location.strip().lower():
        lat, lon = None, None
    else:
        lat, lon = env_lat, env_lon

    if args.mode == "hyprlock":
        ttl = DEFAULT_HYPRLOCK_TTL
        timeout = 2.5 if args.timeout is None else args.timeout
    elif args.mode == "summary":
        ttl = DEFAULT_SUMMARY_TTL
        timeout = 8.0 if args.timeout is None else args.timeout
    else:
        ttl = DEFAULT_WAYBAR_TTL
        timeout = 8.0 if args.timeout is None else args.timeout

    envelope, stale, err = get_weather(
        location=location,
        lat=lat,
        lon=lon,
        ttl=ttl,
        refresh=args.refresh,
        timeout=timeout,
    )

    if envelope is None:
        if args.mode == "waybar":
            payload = {
                "text": "󰖐 --",
                "tooltip": html.escape(err or "Weather unavailable (Open-Meteo unreachable)"),
                "class": "error",
            }
            print(json.dumps(payload, ensure_ascii=False))
            return 0
        if args.mode == "hyprlock":
            return 0
        print(err or "Open-Meteo did not answer", file=sys.stderr)
        return 1

    if args.mode == "waybar":
        print(json.dumps(format_waybar_payload(envelope, stale=stale), ensure_ascii=False))
    elif args.mode == "hyprlock":
        print(format_hyprlock(envelope))
    else:
        print(format_summary(envelope))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
