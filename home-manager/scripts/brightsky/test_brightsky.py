import datetime as dt
import importlib.util
import io
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock
from zoneinfo import ZoneInfo


def _load_brightsky():
    path = Path(__file__).with_name("brightsky.py")
    spec = importlib.util.spec_from_file_location("brightsky_weather", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


bs = _load_brightsky()
TZ = ZoneInfo("Europe/Berlin")


def _mk_hour(
    hour: int,
    temp: float = 8.0,
    precip: float = 0.0,
    prob: float = 10.0,
    wind: float = 12.0,
    gust: float = 20.0,
    cond: str = "dry",
    dew: float = 4.0,
    date: str = "2026-12-14",
):
    return {
        "timestamp": f"{date}T{hour:02d}:00:00+01:00",
        "temperature": temp,
        "dew_point": dew,
        "relative_humidity": 80,
        "precipitation": precip,
        "precipitation_probability": prob,
        "wind_speed": wind,
        "wind_direction": 240,
        "wind_gust_speed": gust,
        "wind_gust_direction": 250,
        "cloud_cover": 60,
        "visibility": 20000,
        "condition": cond,
        "icon": "cloudy",
    }


SAMPLE_CURRENT = {
    "weather": {
        "timestamp": "2026-12-13T19:30:00+01:00",
        "temperature": 2.4,
        "dew_point": 1.1,
        "relative_humidity": 91,
        "precipitation_10": 0.0,
        "precipitation_60": 0.4,
        "wind_speed_10": 18.0,
        "wind_direction_10": 225,
        "wind_gust_speed_10": 32.4,
        "cloud_cover": 90,
        "visibility": 18000,
        "condition": "dry",
        "icon": "cloudy",
    },
    "sources": [
        {
            "station_name": "Hamburg-Fuhlsbüttel",
            "dwd_station_id": "01975",
            "distance": 8700,
        }
    ],
}

SAMPLE_ALERTS = [
    {
        "severity": "moderate",
        "onset": "2026-12-14T07:00:00+01:00",
        "expires": "2026-12-14T11:00:00+01:00",
        "headline_en": "Official WARNING of WIND GUSTS",
        "headline_de": "Amtliche WARNUNG vor WINDBÖEN",
        "description_en": "Gusts up to 60 km/h from west.",
        "instruction_en": "Watch for falling branches.",
    }
]


class BrightSkyTests(unittest.TestCase):
    def test_feels_like_wind_chill(self):
        self.assertLess(bs.feels_like_c(2.0, 20.0), 0.0)
        self.assertEqual(bs.feels_like_c(15.0, 12.0), 15.0)
        self.assertIsNone(bs.feels_like_c(None, 10.0))

    def test_parse_window_and_date(self):
        self.assertEqual(bs.parse_window_spec("08:00-10:00"), (8, 10))
        today = dt.date(2026, 12, 13)
        self.assertEqual(bs.parse_date_arg("tomorrow", today), dt.date(2026, 12, 14))
        self.assertEqual(bs.parse_date_arg("2026-12-20", today), dt.date(2026, 12, 20))
        with self.assertRaises(RuntimeError):
            bs.parse_window_spec("18:00-09:00")

    def test_resolve_location_prefers_de_and_caches(self):
        with tempfile.TemporaryDirectory() as tmp:
            cdir = Path(tmp)
            geo_resp = {
                "results": [
                    {"name": "Berlin", "admin1": "New Hampshire", "country": "United States", "country_code": "US", "latitude": 44.47, "longitude": -71.18},
                    {"name": "Berlin", "admin1": "Berlin", "country": "Germany", "country_code": "DE", "latitude": 52.52, "longitude": 13.40},
                ]
            }
            with mock.patch.object(bs, "http_get_json", return_value=geo_resp) as m_get:
                name1, lat1, lon1 = bs.resolve_location("Berlin", None, None, cdir=cdir)
                name2, lat2, lon2 = bs.resolve_location("berlin", None, None, cdir=cdir)
            self.assertEqual(m_get.call_count, 1)
            self.assertIn("Germany", name1)
            self.assertAlmostEqual(lat1, 52.52)
            self.assertAlmostEqual(lon2, 13.40)
            self.assertEqual(name1, name2)

    def test_commute_verdicts_and_dry_gap(self):
        raw_hours = [
            _mk_hour(7, temp=7.0, precip=0.0, prob=10, wind=10, gust=18),
            _mk_hour(8, temp=7.0, precip=1.4, prob=85, wind=18, gust=30, cond="rain"),
            _mk_hour(9, temp=7.5, precip=0.8, prob=75, wind=16, gust=28, cond="rain"),
            _mk_hour(10, temp=8.0, precip=0.6, prob=65, wind=15, gust=26, cond="rain"),
            _mk_hour(17, temp=9.0, precip=0.0, prob=5, wind=8, gust=15, cond="dry"),
            _mk_hour(18, temp=8.5, precip=0.0, prob=5, wind=8, gust=14, cond="dry"),
            _mk_hour(19, temp=8.0, precip=0.0, prob=10, wind=9, gust=16, cond="dry"),
        ]
        hours = [bs.normalize_hour_record(r, TZ) for r in raw_hours]
        hours = [h for h in hours if h is not None]

        morning = bs.evaluate_commute_window(
            "Morning commute", 8, 10, dt.date(2026, 12, 14), hours, [], TZ
        )
        self.assertEqual(morning["verdict"], "RAIN GEAR")
        self.assertIsNotNone(morning["dry_gap_suggestion"])
        self.assertIn("07:00", morning["dry_gap_suggestion"])

        evening = bs.evaluate_commute_window(
            "Evening commute", 17, 19, dt.date(2026, 12, 14), hours, [], TZ
        )
        self.assertEqual(evening["verdict"], "GOOD")

    def test_commute_avoid_on_severe_warning_or_storm_gusts(self):
        raw_hours = [
            _mk_hour(8, temp=6.0, precip=0.0, prob=20, wind=35, gust=70, cond="dry"),
            _mk_hour(9, temp=6.0, precip=0.0, prob=20, wind=32, gust=66, cond="dry"),
        ]
        hours = [h for h in (bs.normalize_hour_record(r, TZ) for r in raw_hours) if h is not None]
        res = bs.evaluate_commute_window(
            "Morning commute", 8, 9, dt.date(2026, 12, 14), hours, SAMPLE_ALERTS, TZ
        )
        self.assertEqual(res["verdict"], "AVOID")
        self.assertEqual(len(res["alerts"]), 1)

    def test_commute_ice_risk_flag(self):
        raw_hours = [
            _mk_hour(8, temp=0.2, dew=0.0, precip=0.3, prob=80, wind=10, gust=16, cond="sleet"),
        ]
        hours = [h for h in (bs.normalize_hour_record(r, TZ) for r in raw_hours) if h is not None]
        res = bs.evaluate_commute_window(
            "Ride", 8, 8, dt.date(2026, 12, 14), hours, [], TZ
        )
        self.assertTrue(res["ice_risk"])
        self.assertEqual(res["verdict"], "AVOID")

    def test_cli_now_and_commute_json(self):
        raw_hours = {"weather": [_mk_hour(h) for h in range(7, 21)], "sources": SAMPLE_CURRENT["sources"]}
        with (
            mock.patch.dict(os.environ, {"BRIGHTSKY_LOCATION": "Hamburg", "BRIGHTSKY_LAT": "53.5511", "BRIGHTSKY_LON": "9.9937"}),
            mock.patch.object(bs, "fetch_current_weather", return_value=SAMPLE_CURRENT),
            mock.patch.object(bs, "fetch_weather", return_value=raw_hours),
            mock.patch.object(bs, "fetch_alerts", return_value=SAMPLE_ALERTS),
        ):
            buf_now = io.StringIO()
            with mock.patch("sys.stdout", buf_now):
                rc = bs.main(["now", "--json"])
            self.assertEqual(rc, 0)
            parsed_now = json.loads(buf_now.getvalue())
            self.assertEqual(parsed_now["location"]["name"], "Hamburg")
            self.assertEqual(parsed_now["wind_compass"], "SW")
            self.assertEqual(len(parsed_now["alerts"]), 1)

            buf_commute = io.StringIO()
            with mock.patch("sys.stdout", buf_commute):
                rc2 = bs.main(["commute", "--date", "2026-12-14", "--json"])
            self.assertEqual(rc2, 0)
            parsed_commute = json.loads(buf_commute.getvalue())
            self.assertEqual(len(parsed_commute["windows"]), 2)
            self.assertEqual(parsed_commute["windows"][0]["verdict"], "WINDY / CAUTION")

    def test_cli_alerts_de_and_empty(self):
        with (
            mock.patch.dict(os.environ, {"BRIGHTSKY_LOCATION": "Hamburg", "BRIGHTSKY_LAT": "53.5511", "BRIGHTSKY_LON": "9.9937"}),
            mock.patch.object(bs, "fetch_alerts", return_value=SAMPLE_ALERTS),
        ):
            buf = io.StringIO()
            with mock.patch("sys.stdout", buf):
                rc = bs.main(["alerts", "--lang", "de"])
            self.assertEqual(rc, 0)
            self.assertIn("WINDBÖEN", buf.getvalue())

        with (
            mock.patch.dict(os.environ, {"BRIGHTSKY_LOCATION": "Hamburg", "BRIGHTSKY_LAT": "53.5511", "BRIGHTSKY_LON": "9.9937"}),
            mock.patch.object(bs, "fetch_alerts", return_value=[]),
        ):
            buf = io.StringIO()
            with mock.patch("sys.stdout", buf):
                rc = bs.main(["alerts"])
            self.assertEqual(rc, 0)
            self.assertIn("No active DWD weather warnings", buf.getvalue())


if __name__ == "__main__":
    unittest.main()
