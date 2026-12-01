{pkgs, ...}: {
  tornqvist-seasonal =
    pkgs.writers.writePython3 "tornqvist-seasonal" {
      libraries = [pkgs.python3Packages.beautifulsoup4];
      flakeIgnore = ["E501" "W503"];
    } ''
      import argparse
      from bs4 import BeautifulSoup
      import json
      import re
      import sys
      import urllib.request

      DEFAULT_URL = "https://seasonal.tornqvistcoffee.com/"
      UA = "tornqvist-seasonal/0.1 (NixOS personal assistant)"
      TIMEOUT = 20

      INDEX_KEY_MAP = {
          "profile": "profile",
          "profil": "profile",
          "geschmacksprofil": "profile",
          "producer": "producer",
          "producers": "producer",
          "produzenten": "producer",
          "origin": "origin",
          "orgin": "origin",
          "herkunft": "origin",
          "altitude": "altitude",
          "anbauhöhe": "altitude",
          "varietal": "varietal",
          "varietals": "varietal",
          "varietäten": "varietal",
          "processing": "processing",
          "verarbeitung": "processing",
          "harvested": "harvested",
          "harvest": "harvested",
          "geernted": "harvested",
          "roaster": "roaster_full",
          "röster": "roaster_full",
          "roast date": "roast_date",
          "röstdatum": "roast_date",
      }


      def normalize_ws(text):
          return re.sub(r"\s+", " ", (text or "")).strip()


      def normalize_edition_key(spec):
          s = (spec or "").strip().lower()
          if s.startswith("image-"):
              s = s[6:]
          m_iso = re.match(r"^(?:20)?(\d{2})[-.](\d{2})$", s)
          if m_iso:
              return f"s{m_iso.group(1)}{m_iso.group(2)}"
          m_s = re.match(r"^s[-_.]?(?:20)?(\d{2})[-_.]?(\d{2})$", s)
          if m_s:
              return f"s{m_s.group(1)}{m_s.group(2)}"
          return re.sub(r"[^a-z0-9]+", "", s)


      def load_html(html_file, url):
          if html_file:
              if html_file == "-":
                  return sys.stdin.read()
              with open(html_file, "r", encoding="utf-8") as f:
                  return f.read()
          req = urllib.request.Request(url, headers={"User-Agent": UA})
          with urllib.request.urlopen(req, timeout=TIMEOUT) as resp:
              charset = resp.headers.get_content_charset() or "utf-8"
              return resp.read().decode(charset, errors="replace")


      def parse_nav_slugs(soup):
          slugs = {}
          for li in soup.select("ul.slider-nav li.goto-button"):
              label = normalize_ws("".join(li.find_all(string=True, recursive=False))) or normalize_ws(li.get_text(" ", strip=True))
              li_id = li.get("id") or ""
              slug = li_id[6:] if li_id.startswith("image-") else li_id
              if label:
                  slugs[normalize_edition_key(label)] = slug
          return slugs


      def find_h4_section(container, heading_name):
          for h4 in container.find_all("h4"):
              if normalize_ws(h4.get_text()).lower() == heading_name.lower():
                  return h4
          return None


      def parse_index_table(table):
          normalized = {}
          raw = {}
          if table is None:
              return normalized, raw
          for tr in table.find_all("tr"):
              tds = tr.find_all("td")
              if len(tds) < 2:
                  continue
              key = normalize_ws(tds[0].get_text(" ", strip=True)).rstrip(":")
              val = normalize_ws(tds[1].get_text(" ", strip=True))
              if not key:
                  continue
              raw[key] = val
              canon = INDEX_KEY_MAP.get(key.lower())
              if canon and canon not in normalized:
                  normalized[canon] = val
          return normalized, raw


      def parse_brew_table(table):
          recipes = []
          if table is None:
              return recipes
          current = None
          for tr in table.find_all("tr"):
              tds = tr.find_all("td")
              if len(tds) < 2:
                  continue
              k = normalize_ws(tds[0].get_text(" ", strip=True))
              v = normalize_ws(tds[1].get_text(" ", strip=True))
              if not k and not v:
                  if current is not None:
                      recipes.append(current)
                      current = None
                  continue
              if current is None:
                  current = {"method": None, "steps": []}
              if k and not v and current["method"] is None and not current["steps"]:
                  current["method"] = k
              elif k.lower() in ("method", "methode") and current["method"] is None:
                  current["method"] = v
              elif k or v:
                  current["steps"].append({"key": k, "value": v})
          if current is not None:
              recipes.append(current)
          return recipes


      def split_roaster_coffee(h3):
          if h3 is None:
              return "", "", ""
          raw_title = normalize_ws(h3.get_text(" ", strip=True))
          chunks = re.split(r"<br\s*/?>", h3.decode_contents(), flags=re.IGNORECASE)
          parts = [normalize_ws(BeautifulSoup(chunk, "html.parser").get_text(" ", strip=True)) for chunk in chunks]
          parts = [p for p in parts if p]
          if len(parts) >= 2:
              roaster = parts[0]
              coffee = " ".join(parts[1:])
              return raw_title, roaster, coffee
          return raw_title, "", raw_title


      def parse_lot(slide, slot, include_brew=True):
          slot_low = slot.lower()
          anchor = slide.select_one(f"div.anchor-container-{slot_low}")
          row = slide.select_one(f"#ref-height-{slot_low}")
          if row is None:
              return None
          h3 = (anchor.select_one("h3.f-head-l") if anchor else None) or row.select_one("h3.f-head-l")
          title_raw, roaster_short, coffee_name = split_roaster_coffee(h3)
          body_col = next((d for d in row.select("div.col-3") if d.find("h4") is not None), row)

          idx_h4 = find_h4_section(body_col, "Index")
          idx_table = idx_h4.find_next_sibling("table") if idx_h4 else body_col.select_one("table.monthly-table")
          norm_idx, raw_idx = parse_index_table(idx_table)

          desc_h4 = find_h4_section(body_col, "Description")
          desc_div = desc_h4.find_next_sibling("div") if desc_h4 else None
          description = normalize_ws(desc_div.get_text(" ", strip=True)) if desc_div else ""
          description_links = []
          if desc_div:
              for a in desc_div.find_all("a", href=True):
                  description_links.append({"text": normalize_ws(a.get_text(" ", strip=True)), "href": a["href"]})

          lot = {
              "slot": slot.upper(),
              "anchor_id": anchor.get("id") if anchor else None,
              "title_raw": title_raw,
              "roaster_short": roaster_short,
              "roaster_full": norm_idx.get("roaster_full", ""),
              "coffee_name": coffee_name,
              "profile": norm_idx.get("profile", ""),
              "producer": norm_idx.get("producer", ""),
              "origin": norm_idx.get("origin", ""),
              "altitude": norm_idx.get("altitude", ""),
              "varietal": norm_idx.get("varietal", ""),
              "processing": norm_idx.get("processing", ""),
              "harvested": norm_idx.get("harvested", ""),
              "roast_date": norm_idx.get("roast_date", ""),
              "description": description,
              "description_links": description_links,
              "raw_index": raw_idx,
          }
          if include_brew:
              brew_h4 = find_h4_section(body_col, "Brew")
              brew_table = brew_h4.find_next_sibling("table") if brew_h4 else None
              lot["brew_recipes"] = parse_brew_table(brew_table)
          return lot


      def parse_slides(html_text, source_url, include_brew=True):
          soup = BeautifulSoup(html_text, "html.parser")
          nav_slugs = parse_nav_slugs(soup)
          slider = soup.select_one("#my-slider") or soup
          editions = []
          for slide in slider.select("div.slide"):
              h2 = slide.select_one("h2.f-head-0")
              if h2 is None:
                  continue
              ed_name = normalize_ws(h2.get_text(" ", strip=True))
              if not ed_name:
                  continue
              key = normalize_edition_key(ed_name)
              img = slide.select_one("img.monthly-image")
              img_url = img.get("src") if img else None
              lots = []
              for slot in ("A", "B"):
                  lot = parse_lot(slide, slot, include_brew=include_brew)
                  if lot is not None:
                      lots.append(lot)
              slug = nav_slugs.get(key)
              if not slug and lots and lots[0].get("anchor_id"):
                  slug = re.sub(r"-[ab]$", "", lots[0]["anchor_id"])
              editions.append({
                  "edition": ed_name,
                  "slug": slug or key,
                  "source_url": source_url,
                  "image_url": img_url,
                  "lots": lots,
              })
          return editions


      def format_edition_text(ed):
          lines = [f"Edition: {ed['edition']} (slug: {ed['slug']})"]
          if ed.get("image_url"):
              lines.append(f"Image: {ed['image_url']}")
          for lot in ed["lots"]:
              lines.append(f"\n[{lot['slot']}] {lot['roaster_short']} — {lot['coffee_name']}")
              for field in ("roaster_full", "origin", "producer", "altitude", "varietal", "processing", "harvested", "roast_date", "profile"):
                  if lot.get(field):
                      lines.append(f"  {field}: {lot[field]}")
              if lot.get("description"):
                  lines.append(f"  description: {lot['description']}")
          return "\n".join(lines)


      def main():
          parser = argparse.ArgumentParser(prog="tornqvist-seasonal", description="Scrape and serialize monthly coffees from seasonal.tornqvistcoffee.com")
          parser.add_argument("--edition", help="Edition spec (e.g. S-26.12, s-2612, 26.12, 2026-12, cabinski-special)")
          parser.add_argument("--list-editions", action="store_true", help="List available editions newest-first")
          parser.add_argument("--limit", type=int, default=0, help="Limit listed editions when using --list-editions")
          parser.add_argument("--no-brew", action="store_true", help="Omit brew recipes for compact LLM context")
          parser.add_argument("--format", choices=("json", "text"), default="json", help="Output format (default: json)")
          parser.add_argument("--html-file", help="Read HTML from file path (or '-' for stdin)")
          parser.add_argument("--url", default=DEFAULT_URL, help="Source URL")
          args = parser.parse_args()

          html_text = load_html(args.html_file, args.url)
          editions = parse_slides(html_text, args.url, include_brew=not args.no_brew)
          if not editions:
              print("error: no seasonal editions found in HTML", file=sys.stderr)
              sys.exit(1)

          if args.list_editions:
              newest_first = list(reversed(editions))
              if args.limit > 0:
                  newest_first = newest_first[: args.limit]
              listing = [
                  {
                      "edition": e["edition"],
                      "slug": e["slug"],
                      "lots": [f"{lot['roaster_short']} — {lot['coffee_name']}" for lot in e["lots"]],
                  }
                  for e in newest_first
              ]
              if args.format == "json":
                  print(json.dumps({"editions": listing, "total": len(editions)}, ensure_ascii=False, indent=2))
              else:
                  for e in listing:
                      print(f"{e['edition']} ({e['slug']}): " + " | ".join(e["lots"]))
              return

          if args.edition:
              want = normalize_edition_key(args.edition)
              match = next((e for e in editions if normalize_edition_key(e["edition"]) == want or normalize_edition_key(e["slug"]) == want), None)
              if match is None:
                  print(f"error: edition {args.edition!r} not found", file=sys.stderr)
                  sys.exit(1)
              selected = match
          else:
              selected = editions[-1]

          if args.format == "json":
              print(json.dumps(selected, ensure_ascii=False, indent=2))
          else:
              print(format_edition_text(selected))


      if __name__ == "__main__":
          main()
    '';
}
