import html
import importlib.util
import io
import json
import os
import unittest
from contextlib import redirect_stdout
from unittest import mock

SCRIPT_PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "radio-schedule.py")
SPEC = importlib.util.spec_from_file_location("radio_schedule", SCRIPT_PATH)
rs = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(rs)


def _dlr_script_tag(value):
    payload = html.escape(json.dumps({"key": "k", "value": value}, ensure_ascii=False), quote=True)
    return f'<script class="js-client-queries" data-json="{payload}"></script>'


BYTEFM_FIXTURE_HTML = """
<!doctype html><html><body>
<div class="pure-g g-sl g-hover">
  <a href='/sendungen/hidden-tracks/2026-12-07/06/' class='pure-u-1'>
    <div class='pure-g g-sl g-middle program-info-first'>
      <div class="pure-u-7-24 program-info-col-time-channel"><div class='broadcasts-title'>06 Uhr</div></div>
      <div class="pure-u-15-24">
        <span class='broadcasts-title'>Hidden Tracks</span>
        <span class='broadcasts-moderator-subtitle'><span class='broadcasts-inline-subtitle'>mit Kai</span></span>
        <span class='show-inline-subtitle'>&ndash; Frühstück</span>
      </div>
    </div>
  </a>
</div>
<div class="pure-g g-sl g-hover">
  <a href='/sendungen/10-bis-12/2026-12-07/10/gast/' class='pure-u-1'>
    <div class='pure-g g-sl g-middle program-info'>
      <div class="pure-u-7-24 program-info-col-time-channel"><div class='broadcasts-title'>10 Uhr</div></div>
      <div class="pure-u-15-24">
        <span class='broadcasts-title'>10 bis 12</span>
        <span class='broadcasts-moderator-subtitle'>
          <span class='broadcasts-inline-subtitle'></span>
          <span class='broadcasts-inline-moderator'>mit Dilara Händler</span>
        </span>
        <span class='show-inline-subtitle'>&ndash; Jens Dietrich zu Gast</span>
      </div>
    </div>
  </a>
</div>
<div class="pure-g g-sl g-hover">
  <a href='/sendungen/canteen/2026-12-07/12/' class='pure-u-1'>
    <div class='pure-g g-sl g-middle program-info'>
      <div class="pure-u-7-24 program-info-col-time-channel"><div class='broadcasts-title'>12 Uhr</div></div>
      <div class="pure-u-15-24">
        <span class='broadcasts-title'>Canteen</span>
        <span class='broadcasts-moderator-subtitle'>
          <span class='broadcasts-inline-subtitle'>mit Christian Tjaben</span>
        </span>
      </div>
    </div>
  </a>
</div>
<div class="pure-g g-sl g-hover">
  <a href='/sendungen/neuland/2026-12-07/20/' class='pure-u-1'>
    <div class='pure-g g-sl g-middle program-info'>
      <div class="pure-u-7-24 program-info-col-time-channel"><div class='broadcasts-title'>20 Uhr</div></div>
      <div class="pure-u-15-24">
        <span class='broadcasts-title'>Neuland</span>
        <span class='broadcasts-moderator-subtitle'>
          <span class='broadcasts-inline-moderator'>mit Patrick Ziegelmüller</span>
        </span>
        <span class='show-inline-subtitle'>&ndash; Compilations &amp; Reissues</span>
      </div>
    </div>
  </a>
</div>
<div class="pure-g g-sl g-hover">
  <a href='/sendungen/nacht/2026-12-08/00/' class='pure-u-1'>
    <div class='pure-g g-sl g-middle program-info'>
      <div class="pure-u-7-24 program-info-col-time-channel"><div class='broadcasts-title'>00 Uhr</div></div>
      <div class="pure-u-15-24">
        <span class='broadcasts-title'>Electro Royale</span>
        <span class='broadcasts-moderator-subtitle'>
          <span class='broadcasts-inline-subtitle'>Musik aus Strom</span>
          <span class='broadcasts-inline-moderator'>mit Martin Böttcher</span>
        </span>
        <span class='show-inline-subtitle'>&ndash; Overnight</span>
      </div>
    </div>
  </a>
</div>
</body></html>
"""


DLF_KULTUR_FIXTURE_HTML = "<html><body>" + "".join([
    _dlr_script_tag({
        "__typename": "Series",
        "sophoraExternalId": "SER_NEWS",
        "path": "https://www.deutschlandfunkkultur.de/nachrichten-102.html",
        "isLinkDisabled": True,
        "description": "Nachrichten",
    }),
    _dlr_script_tag({
        "__typename": "Series",
        "sophoraExternalId": "SER_LESART",
        "path": "https://www.deutschlandfunkkultur.de/lesart-100.html",
        "isLinkDisabled": False,
        "description": "Das Literaturmagazin.",
    }),
    _dlr_script_tag({
        "__typename": "Series",
        "sophoraExternalId": "SER_CONCERT",
        "path": "https://www.deutschlandfunkkultur.de/in-concert-100.html",
        "isLinkDisabled": False,
        "description": "Konzertmitschnitte.",
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Tonart",
        "series": "SER_TONART",
        "startTime": "01:05",
        "startDateRaw": "2026-12-07T01:05:00.000+01:00",
        "endDateRaw": "2026-12-07T05:00:00.000+01:00",
        "shortText": "Klassik\nModeration: Elisabeth Hahn",
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Nachrichten",
        "series": "SER_NEWS",
        "startTime": "10:00",
        "startDateRaw": "2026-12-07T10:00:00.000+01:00",
        "endDateRaw": "2026-12-07T10:05:00.000+01:00",
        "shortText": None,
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Lesart",
        "series": "SER_LESART",
        "startTime": "10:05",
        "startDateRaw": "2026-12-07T10:05:00.000+01:00",
        "endDateRaw": "2026-12-07T11:00:00.000+01:00",
        "shortText": "Das Literaturmagazin\nModeration: Miriam Zeh\n\nVor 100 Jahren verschwand Agatha Christie\nGespräch mit Sonja Hartl",
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Freiheitsglocke",
        "series": "SER_BELL",
        "startTime": "11:59",
        "startDateRaw": "2026-12-07T11:59:00.000+01:00",
        "endDateRaw": "2026-12-07T12:00:00.000+01:00",
        "shortText": None,
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "In Concert",
        "series": "SER_CONCERT",
        "startTime": "20:00",
        "startDateRaw": "2026-12-07T20:00:00.000+01:00",
        "endDateRaw": "2026-12-07T21:30:00.000+01:00",
        "shortText": "Jazzfest Berlin\nElin Forkelid Plays For Trane\nModeration: Matthias Wegner",
        "pressText": None,
    }),
]) + "</body></html>"


DLF_FIXTURE_HTML = "<html><body>" + "".join([
    _dlr_script_tag({
        "__typename": "Series",
        "sophoraExternalId": "SER_FEAT",
        "path": "https://www.hoerspielundfeature.de/das-feature-100.html",
        "isLinkDisabled": False,
        "description": "Das Feature ist die lange Doku.",
    }),
    _dlr_script_tag({
        "__typename": "Series",
        "sophoraExternalId": "SER_INFO",
        "path": "https://www.deutschlandfunk.de/informationen-am-mittag-100.html",
        "isLinkDisabled": False,
        "description": "Unsere Zwischenbilanz.",
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Deutschlandfunk Radionacht",
        "series": "SER_NIGHT",
        "startTime": "00:05",
        "startDateRaw": "2026-12-07T00:05:00.000+01:00",
        "endDateRaw": "2026-12-07T06:00:00.000+01:00",
        "shortText": None,
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Informationen am Mittag",
        "series": "SER_INFO",
        "startTime": "12:10",
        "startDateRaw": "2026-12-07T12:10:00.000+01:00",
        "endDateRaw": "2026-12-07T13:30:00.000+01:00",
        "shortText": None,
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "KI verstehen",
        "series": "SER_KI",
        "startTime": "19:05",
        "startDateRaw": "2026-12-07T19:05:00.000+01:00",
        "endDateRaw": "2026-12-07T19:30:00.000+01:00",
        "shortText": "KI verstehen - Der Podcast über Künstliche Intelligenz\n\nReverse Engineering mit KI",
        "pressText": None,
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "Feature",
        "series": "SER_FEAT",
        "startTime": "20:05",
        "startDateRaw": "2026-12-07T20:05:00.000+01:00",
        "endDateRaw": "2026-12-07T21:00:00.000+01:00",
        "shortText": "Über gelebte Solidarität\nVon Katja Artsiomenka",
        "pressText": "Langer Pressetext.",
    }),
    _dlr_script_tag({
        "__typename": "BroadcastLines",
        "title": "National- und Europahymne",
        "series": "SER_HYMN",
        "startTime": "23:57",
        "startDateRaw": "2026-12-07T23:57:00.000+01:00",
        "endDateRaw": "2026-12-07T23:59:00.000+01:00",
        "shortText": None,
        "pressText": None,
    }),
]) + "</body></html>"


class RadioScheduleTest(unittest.TestCase):
    def test_parse_bytefm_html(self):
        shows = rs.parse_bytefm_html(BYTEFM_FIXTURE_HTML, "2026-12-07")
        # 00 Uhr next-day overnight slot should be excluded by crossed_midnight
        titles = [s["title"] for s in shows]
        self.assertEqual(titles, ["Hidden Tracks", "10 bis 12", "Canteen", "Neuland"])

        show_10 = shows[1]
        self.assertEqual(show_10["start"], "10:00")
        self.assertEqual(show_10["end"], "12:00")
        self.assertEqual(show_10["duration_mins"], 120)
        self.assertEqual(show_10["summary"], "mit Dilara Händler: Jens Dietrich zu Gast")
        self.assertEqual(show_10["url"], "https://www.byte.fm/sendungen/10-bis-12/2026-12-07/10/gast/")
        self.assertTrue(show_10["has_episode_topic"])

        # Pre-07:00 show is filtered out by is_filler_show
        self.assertTrue(rs.is_filler_show(shows[0]))
        self.assertFalse(rs.is_filler_show(shows[1]))

        # 20:00 -> 00:00 end time inferred from next slot
        self.assertEqual(shows[3]["start"], "20:00")
        self.assertEqual(shows[3]["end"], "00:00")
        self.assertEqual(shows[3]["summary"], "mit Patrick Ziegelmüller: Compilations & Reissues")

    def test_parse_dlf_kultur_and_filter(self):
        shows = rs.parse_dlr_html(DLF_KULTUR_FIXTURE_HTML, "dlf-kultur", "DLF Kultur", "2026-12-07")
        kept = [s for s in shows if not rs.is_filler_show(s)]
        self.assertEqual([s["title"] for s in kept], ["Lesart", "In Concert"])
        self.assertEqual(kept[0]["summary"], "Vor 100 Jahren verschwand Agatha Christie")
        self.assertEqual(kept[0]["url"], "https://www.deutschlandfunkkultur.de/lesart-100.html")
        self.assertEqual(kept[1]["start"], "20:00")
        self.assertEqual(kept[1]["end"], "21:30")
        self.assertIn("Jazzfest Berlin", kept[1]["summary"])

    def test_parse_dlf_and_scoring(self):
        shows = rs.parse_dlr_html(DLF_FIXTURE_HTML, "dlf", "DLF", "2026-12-07")
        kept = [s for s in shows if not rs.is_filler_show(s)]
        self.assertEqual([s["title"] for s in kept], ["Informationen am Mittag", "KI verstehen", "Feature"])

        ki = kept[1]
        self.assertEqual(ki["summary"], "Reverse Engineering mit KI")
        self.assertEqual(ki["url"], "")

        feat = kept[2]
        self.assertEqual(feat["summary"], "Über gelebte Solidarität")
        self.assertEqual(feat["url"], "https://www.hoerspielundfeature.de/das-feature-100.html")

        # Curated Feature and KI verstehen must outrank routine Informationen am Mittag
        self.assertGreater(rs.score_show(feat), rs.score_show(kept[0]))
        self.assertGreater(rs.score_show(ki), rs.score_show(kept[0]))

    def test_dlr_html_fallback_without_client_queries(self):
        fallback_html = """
        <section class="b-schedule-item">
          <div class="schedule-item-time">18:30<!-- --> Uhr</div>
          <a href="https://www.deutschlandfunk.de/hintergrund-100.html" class="b-schedule-item-heading">
            <h3 class="schedule-item-heading-title">Hintergrund</h3>
          </a>
        </section>
        """
        shows = rs.parse_dlr_html(fallback_html, "dlf", "DLF", "2026-12-07")
        self.assertEqual(len(shows), 1)
        self.assertEqual(shows[0]["start"], "18:30")
        self.assertEqual(shows[0]["title"], "Hintergrund")
        self.assertEqual(shows[0]["url"], "https://www.deutschlandfunk.de/hintergrund-100.html")

    def test_filler_filtering_rules(self):
        for title, start_mins, dur in [
            ("Nachrichten", 10 * 60, 5),
            ("Die Nachrichten", 12 * 60, 10),
            ("Wetter", 9 * 60, 20),
            ("Verkehr", 9 * 60, 20),
            ("Tonart", 1 * 60 + 5, 235),
            ("Presseschau", 8 * 60 + 50, 10),
            ("Kakadu", 8 * 60 + 5, 55),
            ("Kurzer Spot", 14 * 60, 10),
        ]:
            self.assertTrue(
                rs.is_filler_show({"title": title, "start_mins": start_mins, "duration_mins": dur}),
                f"Expected filler: {title}",
            )

    def test_graceful_partial_and_total_failure(self):
        def fake_fetch(station, target_date, timeout=5):
            if station["id"] == "bytefm":
                raise OSError("timeout")
            if station["id"] == "dlf-kultur":
                return rs.parse_dlr_html(DLF_KULTUR_FIXTURE_HTML, "dlf-kultur", "DLF Kultur", target_date)
            return rs.parse_dlr_html(DLF_FIXTURE_HTML, "dlf", "DLF", target_date)

        with mock.patch.object(rs, "fetch_station", side_effect=fake_fetch):
            shows_by_station, status = rs.fetch_all_stations(list(rs.STATIONS), "2026-12-07")

        result = rs.build_result("2026-12-07", list(rs.STATIONS), shows_by_station, status)
        self.assertEqual(result["radio_status"], "ok")
        self.assertEqual(result["radio_stations"], {"bytefm": "error", "dlf-kultur": "ok", "dlf": "ok"})
        station_ids = {it["station_id"] for it in result["radio_schedule_items"]}
        self.assertEqual(station_ids, {"dlf-kultur", "dlf"})

        # Total failure -> unavailable
        with mock.patch.object(rs, "fetch_station", side_effect=OSError("offline")):
            shows_fail, status_fail = rs.fetch_all_stations(list(rs.STATIONS), "2026-12-07")
        res_fail = rs.build_result("2026-12-07", list(rs.STATIONS), shows_fail, status_fail)
        self.assertEqual(res_fail["radio_status"], "unavailable")
        self.assertEqual(res_fail["radio_schedule_items"], [])

        # All ok but empty after filtering -> empty
        res_empty = rs.build_result(
            "2026-12-07",
            list(rs.STATIONS),
            {"bytefm": [], "dlf-kultur": [], "dlf": []},
            {"bytefm": "ok", "dlf-kultur": "ok", "dlf": "ok"},
        )
        self.assertEqual(res_empty["radio_status"], "empty")

    def test_balanced_selection_and_char_budget(self):
        shows_by_station = {}
        for sid, name in (("bytefm", "ByteFM"), ("dlf-kultur", "DLF Kultur"), ("dlf", "DLF")):
            shows_by_station[sid] = [
                {
                    "station_id": sid,
                    "station": name,
                    "date": "2026-12-07",
                    "start_mins": (8 + i) * 60,
                    "end_mins": (9 + i) * 60,
                    "start": f"{8 + i:02d}:00",
                    "end": f"{9 + i:02d}:00",
                    "duration_mins": 60,
                    "title": f"Feature Special {i}",
                    "summary": f"Curated topic summary number {i} for {name}",
                    "has_episode_topic": True,
                    "is_rerun": False,
                    "url": f"https://example.org/{sid}/{i}",
                }
                for i in range(8)
            ]

        selected = rs.select_balanced_shows(shows_by_station, ["bytefm", "dlf-kultur", "dlf"], max_chars=750)
        lines = [rs.format_line(s) for s in selected]
        total_len = sum(len(line) + 1 for line in lines)
        self.assertLessEqual(total_len, 750)
        counts = {}
        for s in selected:
            counts[s["station_id"]] = counts.get(s["station_id"], 0) + 1
        # All 3 stations must be represented and balanced within +/- 1
        self.assertEqual(set(counts.keys()), {"bytefm", "dlf-kultur", "dlf"})
        self.assertLessEqual(max(counts.values()) - min(counts.values()), 1)

    def test_station_filter_and_cli_output(self):
        self.assertEqual([s["id"] for s in rs.resolve_stations(["bytefm", "kultur"])], ["bytefm", "dlf-kultur"])
        with self.assertRaises(ValueError):
            rs.resolve_stations(["unknown-fm"])

        def fake_fetch(station, target_date, timeout=5):
            if station["id"] == "bytefm":
                return rs.parse_bytefm_html(BYTEFM_FIXTURE_HTML, target_date)
            if station["id"] == "dlf-kultur":
                return rs.parse_dlr_html(DLF_KULTUR_FIXTURE_HTML, "dlf-kultur", "DLF Kultur", target_date)
            return rs.parse_dlr_html(DLF_FIXTURE_HTML, "dlf", "DLF", target_date)

        buf = io.StringIO()
        with mock.patch.object(rs, "fetch_station", side_effect=fake_fetch):
            with mock.patch("sys.argv", ["radio-schedule.py", "--date", "2026-12-07"]):
                with redirect_stdout(buf):
                    rs.main()
        out = buf.getvalue()
        self.assertIn("radio_status: ok", out)
        self.assertIn("radio_schedule_items:", out)
        self.assertIn("[ByteFM | 10:00–12:00] 10 bis 12", out)
        self.assertIn("[DLF Kultur | 20:00–21:30] In Concert", out)
        self.assertIn("[DLF | 20:05–21:00] Feature", out)

        buf_json = io.StringIO()
        with mock.patch.object(rs, "fetch_station", side_effect=fake_fetch):
            with mock.patch("sys.argv", ["radio-schedule.py", "--date", "2026-12-07", "--station", "dlf", "--json"]):
                with redirect_stdout(buf_json):
                    rs.main()
        parsed = json.loads(buf_json.getvalue())
        self.assertEqual(parsed["radio_status"], "ok")
        self.assertEqual(list(parsed["radio_stations"].keys()), ["dlf"])
        self.assertTrue(all(it["station_id"] == "dlf" for it in parsed["radio_schedule_items"]))

    def test_topic_only_filters_shows_without_episode_topic(self):
        shows = rs.parse_bytefm_html(BYTEFM_FIXTURE_HTML, "2026-12-07")
        # "Canteen" has only a moderator subtitle, no episode topic
        all_titles = [s["title"] for s in rs.select_balanced_shows({"bytefm": shows}, ["bytefm"], topic_only=False)]
        topic_titles = [s["title"] for s in rs.select_balanced_shows({"bytefm": shows}, ["bytefm"], topic_only=True)]
        self.assertIn("Canteen", all_titles)
        self.assertNotIn("Canteen", topic_titles)
        self.assertIn("10 bis 12", topic_titles)
        self.assertIn("Neuland", topic_titles)

    def test_highlight_only_returns_at_most_one_standout_and_skips_ordinary(self):
        dlf_shows = rs.parse_dlr_html(DLF_FIXTURE_HTML, "dlf", "DLF", "2026-12-07")
        bytefm_shows = rs.parse_bytefm_html(BYTEFM_FIXTURE_HTML, "2026-12-07")
        dlfk_shows = rs.parse_dlr_html(DLF_KULTUR_FIXTURE_HTML, "dlf-kultur", "DLF Kultur", "2026-12-07")

        # KI verstehen qualifies as a standout highlight -> returns exactly 1 show
        res = rs.build_result(
            "2026-12-07",
            list(rs.STATIONS),
            {"bytefm": bytefm_shows, "dlf-kultur": dlfk_shows, "dlf": dlf_shows},
            {"bytefm": "ok", "dlf-kultur": "ok", "dlf": "ok"},
            highlight_only=True,
        )
        self.assertEqual(res["radio_status"], "ok")
        self.assertEqual(len(res["radio_schedule_items"]), 1)
        self.assertEqual(res["radio_schedule_items"][0]["title"], "KI verstehen")

        # Without KI verstehen, ordinary Lesart/In Concert/daytime ByteFM emit empty
        res_ordinary = rs.build_result(
            "2026-12-07",
            list(rs.STATIONS),
            {"bytefm": bytefm_shows, "dlf-kultur": dlfk_shows, "dlf": []},
            {"bytefm": "ok", "dlf-kultur": "ok", "dlf": "ok"},
            highlight_only=True,
        )
        self.assertEqual(res_ordinary["radio_status"], "empty")
        self.assertEqual(res_ordinary["radio_schedule_items"], [])


if __name__ == "__main__":
    unittest.main()
