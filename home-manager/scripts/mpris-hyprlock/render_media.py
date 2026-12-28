"""Renders the hyprlock media card, a twin of the Spotify notifications.

The card has the main color of the album cover, which also comes in from the
right behind the text (see `album` in modules/swaync/style.nix). Its layers
are separate images, so that hyprlock can move each one its own way when the
song changes: card.png (with its shadow), cover.png (a square, hyprlock rounds
its corners) and badge.png. The colors for the texts and the progress wave are
written to colors, as `key rrggbb` lines.

Usage: render_media.py --palette JSON --mode dark|light --out DIR
                       [--art IMG] [--source KEY] [--spotify-icon SVG]
"""
import argparse
import base64
import json
import math
import os
import pathlib
import subprocess
import tempfile

PAD = 24
CARD_W = 472
CARD_H = 104
CARD_R = 28
COVER = 80
BADGE = 26
ZOOM = 2

# Where the cover comes in, and how much of the card is over it from there on
BACKDROP_X = 170
FADE = ((172, 1.0), (CARD_W * 0.65, 0.8), (CARD_W, 0.3))

# Lightness and maximum chroma (OKLCH) of the colors of a card with the hue of
# its cover, the same as `album` in modules/swaync/style.nix
ALBUM = {
    "dark": {
        "card": (0.29, 0.065),
        "text": (0.95, 0.03),
        "dim": (0.86, 0.06),
        "track": (0.42, 0.08),
        "accent": (0.82, 0.12),
        "on-accent": (0.25, 0.06),
    },
    "light": {
        "card": (0.90, 0.06),
        "text": (0.22, 0.05),
        "dim": (0.36, 0.08),
        "track": (0.80, 0.09),
        "accent": (0.48, 0.14),
        "on-accent": (0.98, 0.01),
    },
}

# Without a cover the card looks like the others on the lock screen
ROLES = {
    "card": ("surface", "#15130f"),
    "text": ("on-surface", "#e8e2d9"),
    "dim": ("on-surface-variant", "#cbc6bb"),
    "track": ("secondary-container", "#444933"),
    "accent": ("primary", "#bfce7f"),
    "on-accent": ("on-primary", "#2b3400"),
}

NOTE = (
    "M10 17.5A2.5 2.5 0 1 1 7.5 15V7.5L17 5.5V15.5"
    "A2.5 2.5 0 1 1 14.5 13V8.4L10 9.4Z"
)

SOURCES = {
    "browser": (
        '<circle cx="12" cy="12" r="8"/>'
        '<ellipse cx="12" cy="12" rx="3.8" ry="8"/>'
        '<line x1="4.5" y1="12" x2="19.5" y2="12"/>'
    ),
    "kdeconnect": (
        '<rect x="7" y="3.5" width="10" height="17" rx="2.2"/>'
        '<circle cx="12" cy="17.2" r="0.6"/>'
    ),
    "mpv": '<path d="M9 6.8L18 12L9 17.2Z" fill="FG"/>',
}


def to_linear(v):
    v /= 255
    return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4


def to_byte(v):
    v = min(1.0, max(0.0, v))
    v = 12.92 * v if v <= 0.0031308 else 1.055 * v ** (1 / 2.4) - 0.055
    return round(255 * v)


def to_oklab(r, g, b):
    r, g, b = to_linear(r), to_linear(g), to_linear(b)
    x = (.4122214708 * r + .5363325363 * g + .0514459929 * b) ** (1 / 3)
    y = (.2119034982 * r + .6806995451 * g + .1073969566 * b) ** (1 / 3)
    z = (.0883024619 * r + .2817188376 * g + .6299787005 * b) ** (1 / 3)
    return (
        .2104542553 * x + .793617785 * y - .0040720468 * z,
        1.9779984951 * x - 2.428592205 * y + .4505937099 * z,
        .0259040371 * x + .7827717662 * y - .808675766 * z,
    )


def to_hex(lightness, a, b):
    x = (lightness + .3963377774 * a + .2158037573 * b) ** 3
    y = (lightness - .1055613458 * a - .0638541728 * b) ** 3
    z = (lightness - .0894841775 * a - 1.291485548 * b) ** 3
    return "#%02x%02x%02x" % (
        to_byte(4.0767416621 * x - 3.3077115913 * y + .2309699292 * z),
        to_byte(-1.2684380046 * x + 2.6097574011 * y - .3413193965 * z),
        to_byte(-.0041960863 * x - .7034186147 * y + 1.707614701 * z),
    )


def main_color(rgb):
    """The hue that most of the colorful pixels share, or a gray.

    The same as src/imageColor in our fork of swaync, for 32x32 pixels.
    """
    count = 24
    bins = [[0.0] * 4 for _ in range(count)]
    pixels = [
        to_oklab(*rgb[i:i + 3]) for i in range(0, len(rgb) - 2, 3)
    ]
    for pixel in pixels:
        chroma = math.hypot(pixel[1], pixel[2])
        if chroma < 0.03:
            continue
        hue = math.atan2(pixel[2], pixel[1]) / math.tau % 1
        entry = bins[int(hue * count) % count]
        for i, value in enumerate((1, *pixel)):
            entry[i] += chroma * value

    def with_neighbors(i):
        near = ((bins[i - 1], 0.5), (bins[i], 1), (bins[(i + 1) % count], 0.5))
        return [sum(b[k] * weight for b, weight in near) for k in range(4)]

    best = max(map(with_neighbors, range(count)), key=lambda e: e[0])
    if best[0] < 0.006 * len(pixels):
        return sum(p[0] for p in pixels) / len(pixels), 0.0, 0.0
    return tuple(v / best[0] for v in best[1:])


def album_colors(color, mode):
    """oklch(from color L min(c, C) h) for each part of the card."""
    # through 8 bits, as it gets to the CSS of swaync
    hex_color = to_hex(*color)
    channels = (int(hex_color[i:i + 2], 16) for i in (1, 3, 5))
    _, a, b = to_oklab(*channels)
    chroma = math.hypot(a, b)
    result = {}
    for key, (lightness, limit) in ALBUM[mode].items():
        scale = min(chroma, limit) / chroma if chroma else 0
        result[key] = to_hex(lightness, a * scale, b * scale)
    return result


def palette_colors(path):
    palette = {}
    try:
        palette = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        pass
    return {
        key: palette.get(role, fallback)
        for key, (role, fallback) in ROLES.items()
    }


def data_uri(path, mime):
    content = base64.b64encode(path.read_bytes()).decode("ascii")
    return f"data:{mime};base64,{content}"


def read_cover(art, tmp):
    """Main color of the cover, after writing cover.png and backdrop.jpg."""
    if not art or not os.path.isfile(art):
        return None
    side = COVER * ZOOM
    width, height = (CARD_W - BACKDROP_X) * ZOOM, CARD_H * ZOOM

    def fill(w, h):
        size = f"{w}x{h}"
        return ["-resize", size + "^", "-gravity", "center", "-extent", size]

    # at most 640 pixels, for the memory and time that a huge one would take
    command = [
        "magick", "-limit", "memory", "512MiB", "-limit", "time", "8",
        "-define", "jpeg:size=1280x1280", art + "[0]",
        "-resize", "640x640^>", "-background", "black", "-alpha", "remove",
        "-colorspace", "sRGB", "-strip", "-write", "mpr:art", "+delete",
        "(", "mpr:art", *fill(side, side),
        "-write", f"PNG24:{tmp}/cover.png", "+delete", ")",
        "(", "mpr:art", *fill(width, height), "-quality", "92",
        "-write", f"JPEG:{tmp}/backdrop.jpg", "+delete", ")",
        "mpr:art", "-resize", "32x32!", "-depth", "8", "rgb:-",
    ]
    try:
        result = subprocess.run(
            command, capture_output=True, timeout=10, check=True
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if len(result.stdout) != 32 * 32 * 3:
        return None
    return main_color(result.stdout)


def card_svg(colors, backdrop):
    width, height = CARD_W + 2 * PAD, CARD_H + 2 * PAD
    card = colors["card"]
    box = (
        f'x="{PAD}" y="{PAD}" width="{CARD_W}" height="{CARD_H}" '
        f'rx="{CARD_R}"'
    )
    cover = ""
    if backdrop:
        stops = "".join(
            f'<stop offset="{x / CARD_W:.4f}" stop-color="{card}" '
            f'stop-opacity="{alpha}"/>'
            for x, alpha in FADE
        )
        cover = (
            f'<image href="{backdrop}" x="{PAD + BACKDROP_X}" y="{PAD}" '
            f'width="{CARD_W - BACKDROP_X}" height="{CARD_H}" '
            'preserveAspectRatio="none" clip-path="url(#card)"/>'
            '<linearGradient id="fade" gradientUnits="userSpaceOnUse" '
            f'x1="{PAD}" y1="0" x2="{PAD + CARD_W}" y2="0">{stops}'
            f'</linearGradient><rect {box} fill="url(#fade)"/>'
        )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" '
        f'height="{height}" viewBox="0 0 {width} {height}"><defs>'
        '<filter id="shadow" x="-10%" y="-40%" width="120%" height="180%">'
        '<feDropShadow dx="0" dy="4" stdDeviation="5" '
        'flood-color="#000000" flood-opacity="0.24"/>'
        '<feDropShadow dx="0" dy="1" stdDeviation="1.5" '
        'flood-color="#000000" flood-opacity="0.36"/></filter>'
        f'<clipPath id="card"><rect {box}/></clipPath></defs>'
        f'<rect {box} fill="{card}" filter="url(#shadow)"/>{cover}</svg>'
    )


def cover_svg(colors):
    """A note, for songs without a cover."""
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{COVER}" '
        f'height="{COVER}" viewBox="0 0 24 24">'
        f'<rect width="24" height="24" fill="{colors["track"]}"/>'
        '<g transform="translate(5.7 6) scale(0.5)">'
        f'<path d="{NOTE}" fill="{colors["accent"]}"/></g></svg>'
    )


def badge_svg(colors, source, spotify_icon):
    center = BADGE / 2
    if source == "spotify" and spotify_icon:
        icon = data_uri(pathlib.Path(spotify_icon), "image/svg+xml")
        app = f'<image href="{icon}" x="3" y="3" width="20" height="20"/>'
    else:
        color = colors["on-accent"]
        glyph = SOURCES.get(source, f'<path d="{NOTE}" fill="FG"/>')
        line = 'fill="none" stroke-width="2.1"' if "FG" not in glyph else ""
        app = (
            f'<circle cx="{center}" cy="{center}" r="9.2" '
            f'fill="{colors["accent"]}"/>'
            '<g transform="translate(6.9 6.9) scale(0.51)" '
            f'stroke="{color if line else "none"}" {line}>'
            f'{glyph.replace("FG", color)}</g>'
        )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{BADGE}" '
        f'height="{BADGE}" viewBox="0 0 {BADGE} {BADGE}">'
        f'<circle cx="{center}" cy="{center}" r="{center}" '
        f'fill="{colors["card"]}"/>{app}</svg>'
    )


def render(svg, png):
    subprocess.run(
        ["resvg", "--zoom", str(ZOOM), "-", str(png)],
        input=svg.encode(), check=True, timeout=10,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--palette", default="")
    p.add_argument("--mode", default="dark")
    p.add_argument("--art", default="")
    p.add_argument("--source", default="music")
    p.add_argument("--spotify-icon", default="")
    p.add_argument("--out", required=True)
    args = p.parse_args()
    mode = args.mode if args.mode in ALBUM else "dark"

    out = pathlib.Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(dir=str(out), prefix=".new-") as name:
        tmp = pathlib.Path(name)
        color = read_cover(args.art, tmp)
        if color:
            colors = album_colors(color, mode)
            backdrop = data_uri(tmp / "backdrop.jpg", "image/jpeg")
        else:
            colors, backdrop = palette_colors(args.palette), ""
            render(cover_svg(colors), tmp / "cover.png")
        render(card_svg(colors, backdrop), tmp / "card.png")
        badge = badge_svg(colors, args.source, args.spotify_icon)
        render(badge, tmp / "badge.png")
        (tmp / "colors").write_text(
            "".join(f"{k} {v.lstrip('#')}\n" for k, v in colors.items())
        )
        # the images as close together as possible, for a common transition
        for part in ("colors", "card.png", "cover.png", "badge.png"):
            os.replace(tmp / part, out / part)


if __name__ == "__main__":
    main()
