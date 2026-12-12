import importlib.util
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock


def _load_weather():
    path = Path(__file__).with_name("weather.py")
    spec = importlib.util.spec_from_file_location("open_meteo_weather", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


weather = _load_weather()


SAMPLE_FORECAST = {
    "current": {
        "time": "2026-12-10T11:30",
        "temperature_2m": 7.6,
        "apparent_temperature": 4.2,
        "relative_humidity_2m": 94,
        "precipitation": 0.4,
        "weather_code": 61,
        "wind_speed_10m": 15.3,
        "wind_direction_10m": 225,
        "is_day": 1,
    },
    "daily": {
        "time": ["2026-12-10", "2026-12-11", "2026-12-12"],
        "weather_code": [61, 2, 0],
        "temperature_2m_max": [8.9, 5.4, 3.1],
        "temperature_2m_min": [2.4, -0.8, -2.1],
        "sunrise": ["2026-12-10T08:25", "2026-12-11T08:26", "2026-12-12T08:27"],
        "sunset": ["2026-12-10T16:00", "2026-12-11T16:00", "2026-12-12T16:00"],
        "precipitation_probability_max": [85, 30, 5],
        "precipitation_sum": [3.2, 0.5, 0.0],
    },
    "hourly": {
        "time": [
            "2026-12-10T06:00",
            "2026-12-10T09:00",
            "2026-12-10T12:00",
            "2026-12-10T15:00",
            "2026-12-11T00:00",
            "2026-12-11T12:00",
        ],
        "temperature_2m": [3.1, 6.2, 8.4, 7.1, 0.2, 5.0],
        "precipitation_probability": [20, 75, 85, 60, 10, 0],
        "precipitation": [0.0, 0.3, 0.8, 0.2, 0.0, 0.0],
        "weather_code": [3, 61, 63, 61, 0, 2],
        "is_day": [0, 1, 1, 1, 0, 1],
    },
}


class WeatherFormattingTests(unittest.TestCase):
    def test_wmo_day_and_night_icons(self) -> None:
        label, day_icon, css_class = weather.wmo_info(0, is_day=1)
        _, night_icon, _ = weather.wmo_info(0, is_day=0)
        self.assertEqual(label, "Clear sky")
        self.assertEqual(css_class, "clear")
        self.assertEqual(day_icon, "󰖙")
        self.assertEqual(night_icon, "󰖔")

    def test_wind_compass(self) -> None:
        self.assertEqual(weather.wind_compass(0), "N")
        self.assertEqual(weather.wind_compass(225), "SW")
        self.assertEqual(weather.wind_compass(355), "N")

    def test_waybar_payload_formats_current_and_3day_forecast(self) -> None:
        envelope = {
            "fetched_at": 1765366200.0,
            "location_key": "city:hamburg",
            "display_name": "Hamburg & <Port>, Germany",
            "lat": 53.55,
            "lon": 9.99,
            "data": SAMPLE_FORECAST,
        }
        payload = weather.format_waybar_payload(envelope, stale=False)
        self.assertEqual(payload["text"], "󰖗 8°C")
        self.assertEqual(payload["class"], "rain")
        tooltip = payload["tooltip"]
        self.assertIn("<b>Light rain</b> 8°C", tooltip)
        self.assertIn("Feels Like: 4°C", tooltip)
        self.assertIn("Wind: 15 km/h SW", tooltip)
        self.assertIn("Humidity: 94%", tooltip)
        self.assertIn("Location: Hamburg &amp; &lt;Port&gt;, Germany", tooltip)
        self.assertIn("<b>Today, 2026-12-10</b>", tooltip)
        self.assertIn("<b>Tomorrow, 2026-12-11</b>", tooltip)
        # 06:00 is before the 09:00 current 3-hour slot for 11:30, so skipped
        self.assertNotIn("\n06 ", tooltip)
        self.assertIn("\n09 󰖗", tooltip)
        self.assertIn("\n12 󰖖", tooltip)
        # Tomorrow 00:00 is clear at night -> moon icon
        self.assertIn("\n00 󰖔", tooltip)

    def test_hyprlock_and_summary_format(self) -> None:
        envelope = {
            "fetched_at": 1765366200.0,
            "location_key": "city:hamburg",
            "display_name": "Hamburg, Germany",
            "lat": 53.55,
            "lon": 9.99,
            "data": SAMPLE_FORECAST,
        }
        self.assertEqual(weather.format_hyprlock(envelope), "󰖗 8°")
        self.assertEqual(
            weather.format_summary(envelope),
            "󰖗 8°C (feels like 4°C), Light rain, 15 km/h SW, 0.4 mm",
        )


class WeatherCachingTests(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.cdir = Path(self._tmp.name)

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_geocoding_is_cached_and_deduplicates_admin1(self) -> None:
        geo_resp = {
            "results": [
                {
                    "name": "Hamburg",
                    "admin1": "Hamburg",
                    "country": "Germany",
                    "latitude": 53.55073,
                    "longitude": 9.99302,
                }
            ]
        }
        with mock.patch.object(weather, "http_get_json", return_value=geo_resp) as m_get:
            first = weather.resolve_location("Hamburg", None, None, timeout=3.0, cdir=self.cdir)
            second = weather.resolve_location("hamburg", None, None, timeout=3.0, cdir=self.cdir)
        self.assertEqual(m_get.call_count, 1)
        self.assertEqual(first, second)
        self.assertEqual(first[1], "Hamburg, Germany")

    def test_forecast_cache_hit_and_stale_fallback(self) -> None:
        with (
            mock.patch.object(
                weather,
                "resolve_location",
                return_value=("city:hamburg", "Hamburg, Germany", 53.55, 9.99),
            ),
            mock.patch.object(weather, "fetch_forecast", return_value=SAMPLE_FORECAST) as m_fetch,
        ):
            env1, stale1, err1 = weather.get_weather(
                "Hamburg", None, None, ttl=1200, refresh=False, timeout=5.0, now=1000.0, cdir=self.cdir
            )
            self.assertIsNotNone(env1)
            self.assertFalse(stale1)
            self.assertIsNone(err1)
            self.assertEqual(m_fetch.call_count, 1)

            # Within TTL: no HTTP call
            env2, stale2, _ = weather.get_weather(
                "Hamburg", None, None, ttl=1200, refresh=False, timeout=5.0, now=1500.0, cdir=self.cdir
            )
            self.assertIsNotNone(env2)
            self.assertFalse(stale2)
            self.assertEqual(m_fetch.call_count, 1)

        # Past TTL and offline: fall back to stale cache
        with (
            mock.patch.object(
                weather,
                "resolve_location",
                return_value=("city:hamburg", "Hamburg, Germany", 53.55, 9.99),
            ),
            mock.patch.object(weather, "fetch_forecast", side_effect=OSError("network down")),
        ):
            env3, stale3, err3 = weather.get_weather(
                "Hamburg", None, None, ttl=1200, refresh=False, timeout=5.0, now=5000.0, cdir=self.cdir
            )
            self.assertIsNotNone(env3)
            self.assertTrue(stale3)
            self.assertIn("network down", err3 or "")
            payload = weather.format_waybar_payload(env3, stale=stale3)
            self.assertIn("Cached from", payload["tooltip"])

    def test_location_change_invalidates_cache(self) -> None:
        with (
            mock.patch.object(
                weather,
                "resolve_location",
                return_value=("city:hamburg", "Hamburg, Germany", 53.55, 9.99),
            ),
            mock.patch.object(weather, "fetch_forecast", return_value=SAMPLE_FORECAST),
        ):
            weather.get_weather(
                "Hamburg", None, None, ttl=1200, refresh=False, timeout=5.0, now=1000.0, cdir=self.cdir
            )

        with (
            mock.patch.object(
                weather,
                "resolve_location",
                return_value=("city:berlin", "Berlin, Germany", 52.52, 13.40),
            ),
            mock.patch.object(weather, "fetch_forecast", return_value=SAMPLE_FORECAST) as m_fetch,
        ):
            env, stale, _ = weather.get_weather(
                "Berlin", None, None, ttl=1200, refresh=False, timeout=5.0, now=1100.0, cdir=self.cdir
            )
            self.assertEqual(m_fetch.call_count, 1)
            self.assertFalse(stale)
            assert env is not None
            self.assertEqual(env["display_name"], "Berlin, Germany")

    def test_main_offline_without_cache(self) -> None:
        with (
            mock.patch.dict(os.environ, {"XDG_CACHE_HOME": str(self.cdir), "WEATHER_LOCATION": "Hamburg"}, clear=False),
            mock.patch.object(weather, "resolve_location", side_effect=OSError("offline")),
        ):
            out = io.StringIO()
            with mock.patch("sys.stdout", out):
                rc = weather.main(["waybar"])
            self.assertEqual(rc, 0)
            parsed = json.loads(out.getvalue())
            self.assertEqual(parsed["class"], "error")
            self.assertEqual(parsed["text"], "󰖐 --")

            out_lock = io.StringIO()
            with mock.patch("sys.stdout", out_lock):
                rc_lock = weather.main(["hyprlock"])
            self.assertEqual(rc_lock, 0)
            self.assertEqual(out_lock.getvalue(), "")

            err_summary = io.StringIO()
            with mock.patch("sys.stderr", err_summary):
                rc_sum = weather.main(["summary"])
            self.assertEqual(rc_sum, 1)
            self.assertIn("offline", err_summary.getvalue())

    def test_delta_mode_changed_unchanged_unavailable_and_pruning(self) -> None:
        history_file = self.cdir / "weather-history.json"
        # Seed 15 old entries + a non-date key to verify 14-day pruning
        seeded = {f"2026-11-{day:02d}": {"date": f"2026-11-{day:02d}", "city": "Hamburg", "lat": 53.54, "lon": 9.98, "weather_code": 0, "temp_max": 10.0, "temp_min": 4.0} for day in range(1, 16)}
        seeded["invalid_key"] = {"ignored": True}
        seeded["2026-12-09"] = {
            "date": "2026-12-09",
            "city": "Hamburg",
            "lat": 53.54,
            "lon": 9.98,
            "weather_code": 1,
            "condition": "clear",
            "condition_label": "mainly clear",
            "temp_max": 4.0,
            "temp_min": 1.0,
            "feels_max": 2.0,
            "feels_min": -1.0,
            "precip_mm": 0.0,
            "precip_prob_pct": 10.0,
            "wind_gust_kmh": 20.0,
            "sunrise": "08:25",
            "sunset": "16:00",
        }
        weather.write_json_atomic(history_file, seeded)

        with (
            mock.patch.dict(os.environ, {"XDG_CACHE_HOME": str(self.cdir)}, clear=False),
            mock.patch.object(weather, "fetch_forecast", return_value=SAMPLE_FORECAST),
        ):
            out = io.StringIO()
            with mock.patch("sys.stdout", out):
                rc = weather.main(
                    [
                        "delta",
                        "--date",
                        "2026-12-10",
                        "--history-file",
                        str(history_file),
                        "--location",
                        "Hamburg",
                        "--lat",
                        "53.54",
                        "--lon",
                        "9.98",
                    ]
                )
            self.assertEqual(rc, 0)
            text = out.getvalue()
            self.assertIn("weather_status: changed", text)
            self.assertIn("weather_city: Hamburg", text)
            self.assertIn("conditions shifted (clear -> rain)", text)
            self.assertIn("high +4.9°C", text)

        saved = weather.read_json(history_file)
        assert isinstance(saved, dict)
        self.assertEqual(len(saved), 14)
        self.assertNotIn("invalid_key", saved)
        self.assertIn("2026-12-10", saved)

        # Identical snapshot next day -> unchanged
        same_snap = dict(saved["2026-12-10"])
        same_snap["date"] = "2026-12-11"
        saved["2026-12-11"] = same_snap
        unchanged = weather.evaluate_weather_delta(saved, "2026-12-11", "2026-12-10")
        self.assertIn("weather_status: unchanged", unchanged)
        self.assertIn("OMIT weather completely", unchanged)

        # Missing today snapshot (e.g. offline) -> unavailable
        unavailable = weather.evaluate_weather_delta(saved, "2026-12-12", "2026-12-11")
        self.assertIn("weather_status: unavailable", unavailable)
        self.assertIn("OMIT weather completely", unavailable)


if __name__ == "__main__":
    unittest.main()
