import datetime as dt
import importlib.util
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from zoneinfo import ZoneInfo


SCRIPT_PATH = Path(__file__).resolve().parent / "local-news.py"
TZ = ZoneInfo("Europe/Berlin")


def load_module():
    spec = importlib.util.spec_from_file_location("local_news", SCRIPT_PATH)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def create_cache_db(path: Path, feeds: list[tuple[str, str]], items: list[tuple[str, str, str, int, str]]) -> None:
    conn = sqlite3.connect(path)
    conn.execute("CREATE TABLE rss_feed (rssurl TEXT PRIMARY KEY, title TEXT)")
    conn.execute(
        """
        CREATE TABLE rss_item (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT,
            url TEXT,
            feedurl TEXT,
            pubDate INTEGER,
            content TEXT,
            deleted INTEGER DEFAULT 0
        )
        """
    )
    conn.executemany("INSERT INTO rss_feed (rssurl, title) VALUES (?, ?)", feeds)
    conn.executemany(
        "INSERT INTO rss_item (title, url, feedurl, pubDate, content, deleted) VALUES (?, ?, ?, ?, ?, 0)",
        items,
    )
    conn.commit()
    conn.close()


class TestLocalNewsMultiSource(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = load_module()
        self.now_dt = dt.datetime.now(TZ).replace(microsecond=0)
        self.now_ts = int(self.now_dt.timestamp())
        self.today = self.now_dt.date().isoformat()
        self.yesterday = (self.now_dt.date() - dt.timedelta(days=1)).isoformat()

    def _run_cli(
        self,
        urls_text: str | None,
        feeds: list[tuple[str, str]],
        items: list[tuple[str, str, str, int, str]],
        mode: str = "workday",
        as_json: bool = True,
        extra_seen: dict[str, str] | None = None,
        target_date: str | None = None,
        priority_memory_text: str | None = None,
    ) -> tuple[subprocess.CompletedProcess[str], Path]:
        tmpdir = Path(tempfile.mkdtemp(prefix="test-local-news-"))
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", str(tmpdir)], check=False))

        urls_file = tmpdir / "urls"
        if urls_text is not None:
            urls_file.write_text(urls_text, encoding="utf-8")
        cache_file = tmpdir / "cache.db"
        create_cache_db(cache_file, feeds, items)
        seen_file = tmpdir / "news-seen.json"
        if extra_seen is not None:
            seen_file.write_text(json.dumps({"version": 1, "urls": extra_seen}), encoding="utf-8")
        mem_paths = ""
        if priority_memory_text is not None:
            mem_file = tmpdir / "memory.md"
            mem_file.write_text(priority_memory_text, encoding="utf-8")
            mem_paths = str(mem_file)

        env = os.environ.copy()
        env.update(
            {
                "NEWSBOAT_URLS_FILE": str(urls_file),
                "NEWSBOAT_CACHE_FILE": str(cache_file),
                "NEWS_SEEN_FILE": str(seen_file),
                "NEWSBOAT_CTL_BIN": "",
                "NEWSBOAT_TZ": "Europe/Berlin",
                "NEWS_PRIORITY_KEYWORDS": "",
                "NEWS_PRIORITY_MEMORY_FILES": mem_paths,
            }
        )
        cmd = [
            sys.executable,
            str(SCRIPT_PATH),
            "--mode",
            mode,
            "--date",
            target_date or self.today,
            "--cached-only",
        ]
        if as_json:
            cmd.append("--json")
        proc = subprocess.run(cmd, env=env, capture_output=True, text=True, check=True)
        return proc, seen_file

    def _sample_multi_source_fixture(self) -> tuple[str, list[tuple[str, str]], list[tuple[str, str, str, int, str]]]:
        ndr = "https://www.ndr.de/nachrichten/hamburg/index~rss2.xml"
        dlf = "https://www.deutschlandfunk.de/nachrichten-100.rss"
        taz = "https://taz.de/!p4608;rss/"
        netz = "https://netzpolitik.org/feed/"
        nyt_top = "https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml"
        nyt_world = "https://rss.nytimes.com/services/xml/rss/nyt/World.xml"
        nyt_europe = "https://rss.nytimes.com/services/xml/rss/nyt/Europe.xml"
        nyt_mag = "https://rss.nytimes.com/services/xml/rss/nyt/Magazine.xml"
        gdn_intl = "https://www.theguardian.com/international/rss"
        gdn_us = "https://www.theguardian.com/us-news/rss"
        row = "https://restofworld.org/feed/latest"
        verge = "https://www.theverge.com/rss/index.xml"
        bandcamp = "https://daily.bandcamp.com/feed"

        urls_text = "\n".join(
            [
                f'{ndr} "~NDR Hamburg" hamburg news',
                f'{nyt_top} "~NYT: Top Stories" nyt news',
                f'{nyt_world} "~NYT: World" nyt news world',
                f'{nyt_europe} "~NYT: Europe" nyt news europe weekend',
                f'{nyt_mag} "~NYT Magazine" nyt weekend longread',
                f'{verge} "~The Verge" tech news',
                f'{netz} "~netzpolitik.org" news',
                f'{taz} "~taz (die tageszeitung)" news',
                f'{dlf} "~Deutschlandfunk – Die Nachrichten" news',
                f'{gdn_intl} "~The Guardian (International)" news',
                f'{gdn_us} "~The Guardian (US News)" news',
                f'{row} "~Rest of World" news',
                f'{bandcamp} "~Bandcamp Daily" music music-reads',
            ]
        )

        feeds = [
            (ndr, "NDR Hamburg"),
            (dlf, "Deutschlandfunk – Die Nachrichten"),
            (taz, "taz (die tageszeitung)"),
            (netz, "netzpolitik.org"),
            (nyt_top, "NYT: Top Stories"),
            (nyt_world, "NYT: World"),
            (nyt_europe, "NYT: Europe"),
            (nyt_mag, "NYT Magazine"),
            (gdn_intl, "The Guardian (International)"),
            (gdn_us, "The Guardian (US News)"),
            (row, "Rest of World"),
            (verge, "The Verge"),
            (bandcamp, "Bandcamp Daily"),
        ]

        t = self.now_ts
        items = [
            # NDR Hamburg (5 fresh items)
            ("Elbtunnel Sanierung startet naechste Woche", "https://www.ndr.de/nachrichten/hamburg/elbtunnel-sanierung-100.html", ndr, t - 600, "Verkehrsbehinderungen auf der A7 erwartet."),
            ("Hafenausbau im Senat diskutiert", "https://www.ndr.de/nachrichten/hamburg/hafenausbau-senat-101.html", ndr, t - 1200, "Neue Plaene fuer den Containerterminal."),
            ("U-Bahn Linie U5 erreicht naechsten Meilenstein", "https://www.ndr.de/nachrichten/hamburg/u5-meilenstein-102.html", ndr, t - 1800, "Bauarbeiten in Bramfeld schreiten voran."),
            ("Alsterfaehren bekommen neue Elektroantriebe", "https://www.ndr.de/nachrichten/hamburg/alsterfaehren-elektro-103.html", ndr, t - 2400, "Flotte wird schrittweise modernisiert."),
            ("Stadtpark Open Air kuendigt Sommerprogramm an", "https://www.ndr.de/nachrichten/hamburg/stadtpark-sommer-104.html", ndr, t - 3000, "Erste Termine fuer die Saison stehen fest."),
            # Deutschlandfunk (2 fresh items)
            ("Bundestag beraet ueber Klimaschutzgesetz Reform", "https://www.deutschlandfunk.de/klimaschutzgesetz-reform-100.html", dlf, t - 500, "Koalition ringt um Sektorziele."),
            ("Bahn meldet Fortschritte bei Generalsanierung", "https://www.deutschlandfunk.de/bahn-generalsanierung-101.html", dlf, t - 2100, "Riedbahn-Erfahrungen fliessen ein."),
            # taz (2 fresh items)
            ("Mietendeckel Debatte kehrt in Bundeslaender zurueck", "https://taz.de/mietendeckel-debatte/!600001/", taz, t - 700, "Initiativen fordern strengere Regeln."),
            ("Kohleausstieg im Osten sorgt fuer Streit", "https://taz.de/kohleausstieg-osten/!600002/", taz, t - 2200, "Kommunen pochen auf Strukturhilfen."),
            # netzpolitik.org (2 fresh items)
            ("EU-Rat streitet erneut ueber Chatkontrolle", "https://netzpolitik.org/2026/eu-rat-chatkontrolle/", netz, t - 800, "Datenschuetzer warnen vor anlassloser Ueberwachung."),
            ("Neue Regeln fuer biometrische Kameras geplant", "https://netzpolitik.org/2026/biometrische-kameras/", netz, t - 2300, "Kritik aus der Zivilgesellschaft."),
            # NYT across 3 news feeds (including 1 duplicate URL across Top Stories & World)
            ("Global Trade Talks Stall Over Industrial Tariffs", "https://www.nytimes.com/2026/12/06/world/trade-tariffs.html", nyt_top, t - 400, "Negotiators seek compromise before summit."),
            ("Global Trade Talks Stall Over Industrial Tariffs", "https://www.nytimes.com/2026/12/06/world/trade-tariffs.html?utm_source=rss", nyt_world, t - 410, "Duplicate via World feed."),
            ("Central Banks Weigh Rate Path Amid Sticky Services Inflation", "https://www.nytimes.com/2026/12/06/business/central-banks-rates.html", nyt_top, t - 1500, "Markets watch Frankfurt and Washington."),
            ("European Rail Operators Expand Overnight Routes", "https://www.nytimes.com/2026/12/06/world/europe/overnight-rail.html", nyt_europe, t - 900, "Sleeper trains gain passengers across Europe."),
            ("Arctic Shipping Routes Face New Safety Rules", "https://www.nytimes.com/2026/12/06/world/arctic-shipping.html", nyt_world, t - 1600, "Maritime nations update polar code."),
            # The Guardian across 2 news feeds
            ("European Grid Operators Warn of Winter Wind Bottlenecks", "https://www.theguardian.com/environment/2026/dec/06/european-grid-wind", gdn_intl, t - 1000, "Transmission upgrades lag renewable growth."),
            ("States Challenge Federal Clean Air Waivers in Court", "https://www.theguardian.com/us-news/2026/dec/06/clean-air-waivers", gdn_us, t - 1700, "Legal fight intensifies over emissions rules."),
            # Rest of World (2 fresh items)
            ("Southeast Asian EV Makers Race for Battery Supply", "https://restofworld.org/2026/southeast-asia-ev-batteries/", row, t - 1100, "Regional manufacturers build local plants."),
            ("Digital Payment Networks Reshape Street Commerce in Nairobi", "https://restofworld.org/2026/nairobi-digital-payments/", row, t - 2500, "Small merchants adapt to instant transfers."),
            # The Verge (2 fresh items)
            ("Open Source Firmware Project Targets Aging Routers", "https://www.theverge.com/2026/12/6/open-firmware-routers", verge, t - 1300, "Community maintains security patches."),
            ("Solid State Battery Prototype Passes Cold Weather Trial", "https://www.theverge.com/2026/12/6/solid-state-cold-trial", verge, t - 2600, "Automakers test winter range."),
            # Weekend / longread-only feeds (must NEVER leak into workday news_items)
            ("The Long Afterlife of Abandoned Alpine Tunnels", "https://www.nytimes.com/2026/12/04/magazine/alpine-tunnels.html", nyt_mag, t - 3600, "A weekend longread feature."),
            ("Inside Japan's Revitalized Ambient Tape Underground", "https://daily.bandcamp.com/features/japan-ambient-tapes", bandcamp, t - 3800, "A music-reads longform essay."),
        ]
        return urls_text, feeds, items

    def test_feed_outlet_key_normalizes_multi_feed_outlets(self) -> None:
        self.assertEqual(
            self.mod.feed_outlet_key("https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml", {"nyt", "news"}),
            "nytimes.com",
        )
        self.assertEqual(
            self.mod.feed_outlet_key("https://www.nytimes.com/section/opinion/rss.xml", {"nyt"}),
            "nytimes.com",
        )
        self.assertEqual(
            self.mod.feed_outlet_key("https://www.theguardian.com/international/rss", {"news"}),
            "theguardian.com",
        )
        self.assertEqual(
            self.mod.feed_outlet_key("https://www.theguardian.com/us-news/rss", {"news"}),
            "theguardian.com",
        )
        self.assertEqual(
            self.mod.feed_outlet_key("https://www.bbc.co.uk/news/rss.xml", {"news"}),
            "bbc.co.uk",
        )

    def test_multi_source_workday_produces_balanced_cross_outlet_mix(self) -> None:
        urls_text, feeds, items = self._sample_multi_source_fixture()
        proc, _ = self._run_cli(urls_text, feeds, items, mode="workday", as_json=True)
        payload = json.loads(proc.stdout)

        self.assertEqual(payload["news_mode"], "workday")
        self.assertEqual(payload["news_status"], "ok")
        self.assertEqual(payload["news_source"], "newsboat_cache")
        # Longreads are also surfaced on workdays (capped smaller than days off)
        self.assertTrue(len(payload["longread_items"]) >= 1)
        self.assertLessEqual(len(payload["longread_items"]), 4)

        local_items = payload["local_news_items"]
        news_items = payload["news_items"]

        # Local Hamburg is present and capped so NDR does not overwhelm the brief
        self.assertEqual(len(local_items), 3)
        self.assertTrue(all(it["feed_title"] == "NDR Hamburg" for it in local_items))

        # Broader news includes all 7 distinct non-Hamburg outlets (never NDR-only, never NYT-only)
        outlets = [self.mod.feed_outlet_key(it["feed_url"]) for it in news_items]
        unique_outlets = set(outlets)
        self.assertGreaterEqual(len(unique_outlets), 6)
        self.assertTrue(
            {"deutschlandfunk.de", "taz.de", "netzpolitik.org", "nytimes.com", "theguardian.com", "restofworld.org", "theverge.com"}.issubset(
                unique_outlets
            )
        )
        self.assertNotIn("ndr.de", unique_outlets)

        # No single outlet or feed exceeds 2 items in broader news
        for outlet in unique_outlets:
            self.assertLessEqual(outlets.count(outlet), 2, f"Outlet {outlet} exceeded cap")
        feed_urls = [it["feed_url"] for it in news_items]
        for fu in set(feed_urls):
            self.assertLessEqual(feed_urls.count(fu), 2, f"Feed {fu} exceeded cap")

        # Pure weekend/longread-only feeds must not leak into daily news_items
        news_titles = {it["feed_title"] for it in news_items}
        self.assertNotIn("NYT Magazine", news_titles)
        self.assertNotIn("Bandcamp Daily", news_titles)

        # Canonical URL duplicate across NYT Top Stories & World appears at most once
        trade_urls = [it["url"] for it in news_items if "trade-tariffs" in it["url"]]
        self.assertEqual(len(trade_urls), 1)

    def test_cross_outlet_and_weekend_reading_deduplication(self) -> None:
        urls_text, feeds, items = self._sample_multi_source_fixture()
        dlf = "https://www.deutschlandfunk.de/nachrichten-100.rss"
        # Add a Deutschlandfunk story with near-identical title to NDR's top Elbtunnel story
        items.append(
            (
                "Elbtunnel Sanierung startet naechste Woche in Hamburg",
                "https://www.deutschlandfunk.de/elbtunnel-sanierung-hamburg-999.html",
                dlf,
                self.now_ts - 300,
                "Doppelmeldung zum Elbtunnel.",
            )
        )

        proc, _ = self._run_cli(urls_text, feeds, items, mode="day_off", as_json=True)
        payload = json.loads(proc.stdout)

        local_urls = {it["url"] for it in payload["local_news_items"]}
        news_urls = {it["url"] for it in payload["news_items"]}
        weekend_urls = {it["url"] for it in payload["weekend_reading_items"]}

        # Near-duplicate Elbtunnel story from DLF should be suppressed in news_items
        self.assertFalse(any("elbtunnel" in u for u in news_urls))

        # Strict zero URL overlap across all three buckets (including NYT: Europe tagged news + weekend)
        self.assertTrue(local_urls.isdisjoint(news_urls))
        self.assertTrue(local_urls.isdisjoint(weekend_urls))
        self.assertTrue(news_urls.isdisjoint(weekend_urls))

        # Weekend reading still picks longreads (NYT Magazine, Bandcamp Daily)
        weekend_feeds = {it["feed_title"] for it in payload["weekend_reading_items"]}
        self.assertIn("NYT Magazine", weekend_feeds)
        self.assertIn("Bandcamp Daily", weekend_feeds)

    def test_ndr_only_fallback_works_cleanly(self) -> None:
        ndr = "https://www.ndr.de/nachrichten/hamburg/index~rss2.xml"
        urls_text = f'{ndr} "~NDR Hamburg" hamburg news\n'
        feeds = [(ndr, "NDR Hamburg")]
        t = self.now_ts
        stories = [
            ("Elbtunnel Sperrung am Wochenende geplant", "elbtunnel-sperrung"),
            ("Hafenbetreiber melden steigenden Containerumschlag", "hafen-containerumschlag"),
            ("S-Bahn startet neue Taktung nach Harburg", "sbahn-taktung-harburg"),
            ("Opernhaus Neubau sorgt fuer Debatte in der Buergerschaft", "opernhaus-buergerschaft"),
            ("Universitaet eroeffnet neues Klimaforschungszentrum", "uni-klimaforschung"),
            ("Radwege entlang der Alster werden ausgebaut", "radwege-alster"),
            ("Fischmarkt kehrt mit erweitertem Programm zurueck", "fischmarkt-programm"),
        ]
        items = [
            (title, f"https://www.ndr.de/nachrichten/hamburg/{slug}.html", ndr, t - idx * 300, f"Details zu {slug}.")
            for idx, (title, slug) in enumerate(stories, start=1)
        ]

        proc, _ = self._run_cli(urls_text, feeds, items, mode="workday", as_json=True)
        payload = json.loads(proc.stdout)

        self.assertEqual(payload["news_status"], "ok")
        self.assertEqual(len(payload["local_news_items"]), 6)
        self.assertEqual(payload["news_items"], [])

    def test_stale_broader_feeds_fall_back_to_full_local_cap(self) -> None:
        ndr = "https://www.ndr.de/nachrichten/hamburg/index~rss2.xml"
        dlf = "https://www.deutschlandfunk.de/nachrichten-100.rss"
        urls_text = "\n".join(
            [
                f'{ndr} "~NDR Hamburg" hamburg news',
                f'{dlf} "~Deutschlandfunk – Die Nachrichten" news',
            ]
        )
        feeds = [(ndr, "NDR Hamburg"), (dlf, "Deutschlandfunk – Die Nachrichten")]
        t = self.now_ts
        stale_ts = t - 100 * 3600
        stories = [
            ("Elbtunnel Sperrung am Wochenende geplant", "elbtunnel-sperrung"),
            ("Hafenbetreiber melden steigenden Containerumschlag", "hafen-containerumschlag"),
            ("S-Bahn startet neue Taktung nach Harburg", "sbahn-taktung-harburg"),
            ("Opernhaus Neubau sorgt fuer Debatte in der Buergerschaft", "opernhaus-buergerschaft"),
            ("Universitaet eroeffnet neues Klimaforschungszentrum", "uni-klimaforschung"),
            ("Radwege entlang der Alster werden ausgebaut", "radwege-alster"),
        ]
        items = [
            (title, f"https://www.ndr.de/nachrichten/hamburg/{slug}.html", ndr, t - idx * 300, f"Details zu {slug}.")
            for idx, (title, slug) in enumerate(stories, start=1)
        ] + [
            ("Alte Meldung aus Deutschlandfunk", "https://www.deutschlandfunk.de/alte-meldung-1.html", dlf, stale_ts, "Veraltet."),
        ]

        proc, _ = self._run_cli(urls_text, feeds, items, mode="workday", as_json=True)
        payload = json.loads(proc.stdout)

        self.assertEqual(payload["news_status"], "ok")
        self.assertEqual(len(payload["local_news_items"]), 6)
        self.assertEqual(payload["news_items"], [])

    def test_seen_file_filters_previous_day_and_blocks_audio_video_paths(self) -> None:
        ndr = "https://www.ndr.de/nachrichten/hamburg/index~rss2.xml"
        dlf = "https://www.deutschlandfunk.de/nachrichten-100.rss"
        urls_text = "\n".join(
            [
                f'{ndr} "~NDR Hamburg" hamburg news',
                f'{dlf} "~Deutschlandfunk – Die Nachrichten" news',
            ]
        )
        feeds = [(ndr, "NDR Hamburg"), (dlf, "Deutschlandfunk – Die Nachrichten")]
        t = self.now_ts
        seen_url = "https://www.deutschlandfunk.de/gestern-schon-gesehen-1.html"
        items = [
            ("Hamburg Verkehrsmeldung aktuell", "https://www.ndr.de/nachrichten/hamburg/verkehr-1.html", ndr, t - 400, "Aktuelle Lage."),
            ("Gestern schon gesehen", seen_url, dlf, t - 500, "Bereits gezeigt."),
            ("Podcast Folge blockiert", "https://www.deutschlandfunk.de/podcast/folge-42.html", dlf, t - 600, "Audio."),
            ("Neue Energiepolitik beschlossen", "https://www.zeit.de/wirtschaft/energiepolitik-2026", dlf, t - 700, "Paywall Artikel."),
        ]

        proc, seen_file = self._run_cli(
            urls_text,
            feeds,
            items,
            mode="workday",
            as_json=True,
            extra_seen={seen_url: self.yesterday},
        )
        payload = json.loads(proc.stdout)

        news_urls = [it["url"] for it in payload["news_items"]]
        self.assertNotIn(seen_url, news_urls)
        self.assertFalse(any("/podcast/" in u for u in news_urls))
        self.assertEqual(len(payload["news_items"]), 1)
        self.assertEqual(payload["news_items"][0]["paywall"], "paywall")

        saved = json.loads(seen_file.read_text(encoding="utf-8"))
        self.assertEqual(saved["urls"]["https://www.zeit.de/wirtschaft/energiepolitik-2026"], self.today)

    def test_text_output_format_contains_expected_sections(self) -> None:
        urls_text, feeds, items = self._sample_multi_source_fixture()
        proc, _ = self._run_cli(urls_text, feeds, items, mode="day_off", as_json=False)
        out = proc.stdout

        self.assertIn("news_mode: day_off\n", out)
        self.assertIn("news_status: ok\n", out)
        self.assertIn("local_news_items:\n- [NDR Hamburg |", out)
        self.assertIn("news_items:\n- [", out)
        self.assertIn("longread_items:\n- [", out)

    def test_priority_memory_boosts_personal_region_gently(self) -> None:
        dlf = "https://www.deutschlandfunk.de/nachrichten-100.rss"
        gdn = "https://www.theguardian.com/international/rss"
        nyt = "https://rss.nytimes.com/services/xml/rss/nyt/Europe.xml"
        urls_text = "\n".join(
            [
                f'{dlf} "~Deutschlandfunk" news',
                f'{gdn} "~The Guardian" news',
                f'{nyt} "~NYT: Europe" nyt news europe',
            ]
        )
        feeds = [
            (dlf, "Deutschlandfunk"),
            (gdn, "The Guardian"),
            (nyt, "NYT: Europe"),
        ]
        t = self.now_ts
        items = [
            # Newer generic stories that would normally crowd out older items in DLF/Guardian/NYT
            ("Bundestag berät über Haushalt", "https://www.deutschlandfunk.de/haushalt-1.html", dlf, t - 100, "Debatte in Berlin."),
            ("Bahn kündigt Fahrplanänderung an", "https://www.deutschlandfunk.de/bahn-2.html", dlf, t - 200, "Neue Verbindungen."),
            ("UK inflation slows modestly", "https://www.theguardian.com/uk-inflation-1", gdn, t - 150, "Latest economic data."),
            ("Global shipping lanes adjust", "https://www.theguardian.com/shipping-2", gdn, t - 250, "Trade update."),
            ("Paris transit union schedules talks", "https://www.nytimes.com/2026/12/26/world/europe/paris-1.html", nyt, t - 120, "Negotiations set."),
            ("Spain energy grid hits milestone", "https://www.nytimes.com/2026/12/26/world/europe/spain-2.html", nyt, t - 220, "Solar output rises."),
            # Older personally relevant stories across 3 outlets (should boost max 2, 1 per outlet)
            ("Reaktionen auf neue Nordbahn-Strecke im Norden", "https://www.deutschlandfunk.de/nordbahn-1.html", dlf, t - 6000, "Verkehrsprojekt startet."),
            ("Nordic ferry route adds electric vessels", "https://www.theguardian.com/nordic-ferry", gdn, t - 6200, "Baltic crossing update."),
            ("Lisbon coastal tram line restores historic route", "https://www.nytimes.com/2026/12/26/world/europe/lisbon-tram.html", nyt, t - 6500, "City transit revival."),
        ]
        memory_text = "- News interests: Nordbahn, Nordic, Lisbon\n"

        proc, _ = self._run_cli(
            urls_text,
            feeds,
            items,
            mode="workday",
            as_json=True,
            priority_memory_text=memory_text,
        )
        payload = json.loads(proc.stdout)
        news_urls = [it["url"] for it in payload["news_items"]]

        # Top 2 boosted items (DLF Nordbahn + Guardian Nordic) promoted to front; 3rd capped gently
        self.assertEqual(news_urls[0], "https://www.deutschlandfunk.de/nordbahn-1.html")
        self.assertEqual(news_urls[1], "https://www.theguardian.com/nordic-ferry")
        # Each boosted outlet stays capped at max_per_outlet=2 (so DLF has 1 boosted + 1 regular, not 3)
        dlf_count = sum(1 for it in payload["news_items"] if it["feed_url"] == dlf)
        self.assertEqual(dlf_count, 2)

    def test_unified_mode_merges_pool_without_regional_or_longread_buckets(self) -> None:
        urls_text, feeds, items = self._sample_multi_source_fixture()
        tmpdir = Path(tempfile.mkdtemp(prefix="test-local-news-unified-"))
        self.addCleanup(lambda: subprocess.run(["rm", "-rf", str(tmpdir)], check=False))
        urls_file = tmpdir / "urls"
        urls_file.write_text(urls_text, encoding="utf-8")
        cache_file = tmpdir / "cache.db"
        create_cache_db(cache_file, feeds, items)
        seen_file = tmpdir / "seen.json"
        env = os.environ.copy()
        env.update(
            {
                "NEWSBOAT_URLS_FILE": str(urls_file),
                "NEWSBOAT_CACHE_FILE": str(cache_file),
                "NEWS_SEEN_FILE": str(seen_file),
                "NEWSBOAT_CTL_BIN": "",
                "NEWSBOAT_TZ": "Europe/Berlin",
                "NEWS_PRIORITY_KEYWORDS": "",
                "NEWS_PRIORITY_MEMORY_FILES": "",
            }
        )
        proc = subprocess.run(
            [sys.executable, str(SCRIPT_PATH), "--mode", "day_off", "--date", self.today, "--cached-only", "--unified"],
            env=env,
            capture_output=True,
            text=True,
            check=True,
        )
        out = proc.stdout
        self.assertIn("news_status: ok\n", out)
        self.assertIn("news_items:\n- [", out)
        self.assertNotIn("local_news_items:", out)
        self.assertNotIn("longread_items:", out)
        self.assertNotIn("weekend_reading_items:", out)
        # Should pull stories across Hamburg, news, and deep features into one pool
        self.assertIn("NDR Hamburg", out)
        self.assertIn("NYT Magazine", out)


if __name__ == "__main__":
    unittest.main()
