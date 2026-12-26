"""Prints the rows of the clipboard history for rofi.

Reads the lines of `cliphist list` on stdin and prints a row for each: text as
it was copied, cut after MAX_LINES lines, a thumbnail for an image, a swatch for
a color. Text that looks like code is monospace and keeps its indentation.

`cliphist list` flattens and shortens everything, so each entry has to be
decoded, which takes about a millisecond. The finished rows are therefore kept
in `rows.json` in the directory given as the only argument, together with the
images. Only what is new gets decoded, and what is gone from the history is
deleted.
"""

import json
import os
import re
import subprocess
import sys
import unicodedata
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Deque, Dict, Iterable, Iterator, List, NamedTuple, Optional, Set, Tuple
from urllib.parse import unquote

CLIPHIST = os.environ.get("ROFI_CLIPHIST_CLIPHIST", "cliphist")
MAGICK = os.environ.get("ROFI_CLIPHIST_MAGICK", "magick")

# Bytes of an entry that are looked at, and characters of it that can be searched
MAX_BYTES = 16384
MAX_SEARCH = 4000

# The size of the text in the view "cliphist" of ../../rofi/views/cliphist.nix
MAX_LINES = 8
LINE_WIDTH = 42.0  # of the font size of prose, which its narrower lines fill
CODE_COLUMNS = 82
CODE_FONT = 'font_family="JetBrainsMono Nerd Font" size="11.5pt"'

THUMB_HEIGHT = 216  # twice the size on the screen, for scaled monitors
LINK, FILE, BINARY = "󰌷", "󰈔", "󰈮"

IMAGE = re.compile(r"\[\[ binary data (.+) (\w+) (\d+)x(\d+) \]\]")
COLOR = re.compile(r"#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})|(?:rgb|hsl)a?\([\d\s.,%/deg]+\)", re.I)
URL = re.compile(r"https?://\S+", re.I)
# What breaks the row format of rofi or its markup
CONTROL = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f\ufffe\uffff]")

CODE_LINE = re.compile(
    r"""[;{}\[\\]$ | [)\]}>],?$ | \):$ | =$
    | => | \(\) | [=!]= | := | -> | :: | && | \|\| | \$[({\w] | \w\(.*\) | \s=\s
    | ^\s*(?:\#!|\#include|//|/\*|\*/|--\s|</?\w|\$\s|@\w+)
    | ^\s*(?:def|class|import|from|return|const|let|var|function|func|fn|pub|use|if|elif|else|for|while|try|export|sudo|end|then|fi|done)\b.*[\w)'"{:]$
    | ^\s*(?:SELECT|INSERT|UPDATE|DELETE|CREATE|ALTER|FROM|WHERE|AND|OR|SET|VALUES|(?:LEFT\s|INNER\s)?JOIN|GROUP\sBY|HAVING|ORDER\sBY|LIMIT)\b
    | \S\s{3,}\S | [│├└┌─]
    """,
    re.X,
)
COMMAND = re.compile(r"[;{}]$|=>|\(\)|[=!]=|:=|::|&&|\$[({]|\s--?[a-z]|\s\|\s|^\$\s|^[a-z][\w.-]*(?:\s[a-z][\w-]*)?\s(?:\S*/|\.)\S")
KEY_VALUE = re.compile(r"^\s*(?:- )?[\w.-]+:(?:\s|$)")
LIST_ITEM = re.compile(r"^\s*(?:[-*•–]|\d+[.)])\s")


class Row(NamedTuple):
    markup: str
    search: str = ""
    icon: str = ""
    glyph: str = ""

    def line(self) -> str:
        options = {"display": self.markup, "meta": self.search, "icon": self.icon, "glyph": self.glyph}
        # Only `meta` is searched, as the markup is not the text
        return " \0" + "\x1f".join(f"{key}\x1f{value}" for key, value in options.items() if value)


def escape(text: str) -> str:
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace("\n", "&#10;")


def dim(text: str) -> str:
    return f'<span alpha="70%">{escape(text)}</span>'


def plain(text: str) -> str:
    """Prose. Words that do not fit into a line get no hyphen."""
    return f'<span insert_hyphens="false">{escape(text)}</span>'


def titled(title: str, detail: str) -> str:
    return f'<span weight="600" size="14.25pt">{escape(title)}</span>&#10;{dim(detail)}'


def char_width(char: str) -> float:
    """How wide a character of the prose font is, in font sizes. Rather too wide."""
    if unicodedata.east_asian_width(char) in "WF":
        return 1.0
    if unicodedata.combining(char):
        return 0.0
    if char in "iljI.,:;'|!()[]` ":
        return 0.3
    if char in "mwMW@%—…":
        return 0.93
    return 0.66 if char.isupper() or char.isdigit() or not char.isalnum() else 0.54


def cut_width(text: str, width: float) -> str:
    used = 0.0
    for index, char in enumerate(text):
        used += char_width(char)
        if used > width:
            return text[:index]
    return text


def cut_columns(text: str, columns: int) -> str:
    used = 0
    for index, char in enumerate(text):
        used += 2 if unicodedata.east_asian_width(char) in "WF" else 1
        if used > columns:
            return text[:index]
    return text


def count_lines(text: str) -> int:
    """How many lines a paragraph of prose wraps to."""
    lines, used = 1, 0.0
    for word in re.findall(r"\S*\s*", text):
        width = sum(map(char_width, word))
        visible = sum(map(char_width, word.rstrip()))
        if used and used + visible > LINE_WIDTH:
            lines, used = lines + 1, 0.0
        # A word longer than a line
        while visible > LINE_WIDTH:
            lines, visible, width = lines + 1, visible - LINE_WIDTH, width - LINE_WIDTH
        used += width
    return lines


def tidy(text: str) -> List[str]:
    """The lines, without empty ones around them and what all are indented by."""
    lines = [CONTROL.sub("", line).expandtabs(4).rstrip() for line in re.split(r"\r\n|\r|\n", text)]
    while lines and not lines[0]:
        lines.pop(0)
    while lines and not lines[-1]:
        lines.pop()
    indents = [len(line) - len(line.lstrip(" ")) for line in lines if line]
    common = min(indents, default=0)
    if len(indents) > 1 and common == 0 and re.match(r"\s+([)\]}]|end\b)", lines[-1]) and min(indents[1:]) == indents[-1]:
        # A block that was copied without the indentation of its first line
        lines = lines[:1] + [line[indents[-1]:] for line in lines[1:]]
    return [line[common:] for line in lines]


def is_code(lines: List[str]) -> bool:
    filled = [line for line in lines if line.strip()]
    if len(filled) == 1:
        return bool(COMMAND.search(filled[0].strip()))
    score = 0.0
    for line in filled:
        if CODE_LINE.search(line):
            score += 1
        elif KEY_VALUE.match(line) or (re.match(r"\s{2,}\S", line) and not LIST_ITEM.match(line)):
            score += 0.5
    return score >= 0.4 * len(filled)


def code_markup(lines: List[str], cut: bool) -> str:
    shown = []
    for line in lines[:MAX_LINES]:
        short = cut_columns(line, CODE_COLUMNS)
        shown.append(short.rstrip() + "…" if short != line else line)
    if (cut or len(lines) > MAX_LINES) and not shown[-1].endswith("…"):
        shown[-1] += " …" if shown[-1] else "…"
    return f"<span {CODE_FONT}>{escape(chr(10).join(shown))}</span>"


def prose_markup(lines: List[str], cut: bool) -> str:
    shown: List[str] = []
    left = MAX_LINES
    for line in lines:
        if not line and shown and not shown[-1]:
            continue
        if left <= 0:
            cut = True
            break
        # Enough for the lines that are left, before looking at every word
        head = cut_width(line, (left + 1) * LINE_WIDTH)
        if count_lines(head) > left:
            head = cut_width(line, (left - 0.5) * LINE_WIDTH)
            shown.append(head.rsplit(" ", 1)[0] if " " in head[-40:] else head)
            cut = True
            break
        shown.append(head)
        left -= count_lines(head)
    while shown and not shown[-1]:
        shown.pop()
    text = "\n".join(shown)
    return plain(text.rstrip(" .,") + "…" if cut else text)


def file_paths(text: str) -> List[str]:
    lines = [line.strip() for line in text.splitlines() if line.strip() and not line.startswith("#")]
    if not lines or not all(line.startswith("file:///") for line in lines):
        return []
    return [CONTROL.sub("", unquote(line[7:])).replace("\n", " ") for line in lines]


def size_label(size: int, complete: bool) -> str:
    return f"{size} bytes" if complete else f"More than {size // 1024} KiB"


def text_row(data: bytes, complete: bool) -> Row:
    """The row of an entry that begins with `data`."""
    text = data.decode("utf-8", errors="replace")
    if not complete:
        text = text.rstrip("\ufffd")
    search = " ".join(CONTROL.sub("", re.sub(r"\s", " ", text[:2 * MAX_SEARCH])).split())[:MAX_SEARCH]
    if b"\0" in data:
        size = size_label(len(data), complete)
        return Row(titled("Binary data", size), f"binary data {size} {search}", glyph=BINARY)
    paths = file_paths(text)
    if paths:
        names = [os.path.basename(path.rstrip("/")) or "/" for path in paths]
        more = f" and {len(names) - 1} more" if len(names) > 1 else ""
        title = cut_width(names[0], LINE_WIDTH * 0.7)
        folder = os.path.dirname(paths[0].rstrip("/")) or "/"
        short = cut_width(folder, LINE_WIDTH * 0.8)
        return Row(
            titled(title + ("…" if title != names[0] else "") + more, short + ("…" if short != folder else "")),
            " ".join(paths)[:MAX_SEARCH] + " " + search,
            glyph=FILE,
        )
    lines = tidy(text)
    if not lines:
        return Row(dim("Only spaces" if data else "Empty"), "")
    if len(lines) == 1:
        line = lines[0]
        if URL.fullmatch(line):
            # Three lines, next to the glyph
            short = cut_width(line, LINE_WIDTH * 2.3)
            return Row(plain(short + ("…" if short != line or not complete else "")), search, glyph=LINK)
    if is_code(lines):
        return Row(code_markup(lines, not complete), search)
    return Row(prose_markup(lines, not complete), search)


def decode(entry: str, limit: int) -> Tuple[bytes, bool]:
    """The first `limit` bytes of an entry, and whether that is all of it."""
    with subprocess.Popen([CLIPHIST, "decode", entry], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        assert process.stdout is not None
        data = process.stdout.read(limit + 1)
    return data[:limit], len(data) <= limit


def swatch(directory: Path, color: str) -> str:
    """An image of the color. The name says it all, so it is never outdated."""
    path = directory / f"swatch-{re.sub(r'[^0-9a-z]+', '-', color.lower())}.svg"
    if not path.exists():
        path.write_text(
            '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="48">'
            f'<rect width="96" height="48" rx="24" fill="{color}"/></svg>'
        )
    return str(path)


def thumbnail(directory: Path, entry: str, width: int, height: int) -> str:
    path = directory / f"{entry}.png"
    if not path.exists():
        # Very wide and very high images are cropped
        ratio = min(max(width / max(height, 1), 1), 16 / 9)
        size = f"{round(THUMB_HEIGHT * ratio)}x{THUMB_HEIGHT}"
        corner = f"{round(THUMB_HEIGHT * ratio) - 1},{THUMB_HEIGHT - 1}"
        part = directory / f"{entry}.part"
        with subprocess.Popen([CLIPHIST, "decode", entry], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as source:
            made = subprocess.run(
                [MAGICK, "-define", "jpeg:size=800x800", "-[0]", "-auto-orient", "-background", "none"]
                + (["-thumbnail", f"{size}^"] if min(width, height) >= 96 else [])
                + ["-gravity", "center", "-extent", size]
                + ["(", "-size", size, "xc:none", "-fill", "white", "-draw", f"roundrectangle 0,0 {corner} 40,40", ")"]
                + ["-compose", "DstIn", "-composite", "-define", "png:compression-level=1", f"png:{part}"],
                stdin=source.stdout,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
        if made.returncode != 0:
            part.unlink(missing_ok=True)
            return ""
        part.rename(path)
    return str(path)


def make_line(directory: Path, entry: str, preview: str) -> str:
    try:
        return make_row(directory, entry, preview).line()
    except Exception as error:  # one odd entry must not hide the others
        print(f"rofi-cliphist: entry {entry}: {error!r}", file=sys.stderr)
        text = CONTROL.sub("", preview)
        return Row(plain(text), text).line()


def make_row(directory: Path, entry: str, preview: str) -> Row:
    image = IMAGE.fullmatch(preview)
    if image and decode(entry, 9)[0] != b"[[ binary":
        size, kind, width, height = image.groups()
        kind = {"JPEG": "JPG"}.get(kind.upper(), kind.upper())
        # Rows are as high as their text, so empty lines make room for the image
        space = '<span size="19pt"> </span>'
        label = titled("Image", f"{width} × {height}  ·  {kind}  ·  {size}")
        return Row(
            f"{space}&#10;{label}&#10;{space}",
            f"image {preview}",
            icon=thumbnail(directory, entry, int(width), int(height)),
        )
    data, complete = decode(entry, MAX_BYTES)
    row = text_row(data, complete)
    text = data[:100].decode("utf-8", errors="replace").strip()
    if complete and COLOR.fullmatch(text):
        row = Row(escape(text), row.search, icon=swatch(directory, text))
    return row


class Cache:
    """The finished rows by id, valid for the same preview and the same program."""

    def __init__(self, directory: Path) -> None:
        self.path = directory / "rows.json"
        self.rows: Dict[str, List[str]] = {}
        try:
            stored = json.loads(self.path.read_text())
            if stored["by"] == __file__:
                self.rows = stored["rows"]
        except (OSError, ValueError, KeyError, TypeError):
            pass

    def get(self, entry: str, preview: str) -> Optional[str]:
        stored = self.rows.get(entry)
        return stored[1] if stored and stored[0] == preview else None

    def save(self, rows: Dict[str, List[str]]) -> None:
        if rows == self.rows:
            return
        part = self.path.with_name(f"rows.{os.getpid()}.part")
        part.write_text(json.dumps({"by": __file__, "rows": rows}))
        part.rename(self.path)


def prune(directory: Path, rows: Iterable[List[str]]) -> None:
    """Delete the images of entries that are gone."""
    used: Set[str] = {"rows.json", "chosen"}
    for _, line in rows:
        used.update(re.findall(r"\x1ficon\x1f[^\x1f]*/([^\x1f/]+)", line))
    for path in directory.iterdir():
        if path.name not in used and path.is_file():
            path.unlink(missing_ok=True)


def ordered(entries: List[Tuple[str, str]], directory: Path, cache: Cache) -> Iterator[List[str]]:
    """The rows in the order of the history, of which some are made meanwhile."""
    with ThreadPoolExecutor(min(8, os.cpu_count() or 1)) as pool:
        def start(entry: str, preview: str):
            line = cache.get(entry, preview)
            return line or pool.submit(make_line, directory, entry, preview)

        pending: Deque = deque()
        upcoming = iter(entries)
        while True:
            for entry, preview in upcoming:
                pending.append((preview, start(entry, preview)))
                if len(pending) >= 32:
                    break
            if not pending:
                return
            preview, line = pending.popleft()
            yield [preview, line if isinstance(line, str) else line.result()]


def main() -> None:
    directory = Path(sys.argv[1])
    lines = sys.stdin.buffer.read().decode("utf-8", errors="replace").split("\n")
    entries = [(entry, preview) for entry, tab, preview in (line.partition("\t") for line in lines) if tab]
    cache = Cache(directory)
    rows: Dict[str, List[str]] = {}
    out: Optional[int] = sys.stdout.fileno()
    batch: List[str] = []

    for (entry, _), row in zip(entries, ordered(entries, directory, cache)):
        rows[entry] = row
        batch.append(row[1])
        # A screen full at first, then not too often, as rofi draws again each time
        if out is not None and (len(rows) == 16 or len(batch) >= 200 or len(rows) == len(entries)):
            data = "".join(line + "\n" for line in batch).encode("utf-8", errors="replace")
            batch = []
            try:
                while data:
                    data = data[os.write(out, data):]
            except BrokenPipeError:
                # rofi was closed. The next time is faster if the rest is done
                out = None
    if out is not None:
        os.close(out)
    cache.save(rows)
    prune(directory, rows.values())


if __name__ == "__main__":
    main()
