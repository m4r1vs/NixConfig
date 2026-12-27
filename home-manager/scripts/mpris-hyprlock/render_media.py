"""Renders the M3 Expressive hyprlock media card PNG (SwayNC-twin).

Masks square-cropped album art into a 4-lobe M3 cookie, places a circular
source app badge at bottom-right with a surface cutout ring, and draws the
M3 Expressive wavy progress indicator (flat when paused).

Usage: render_media.py --palette JSON --out PNG --source KEY
                       [--art IMG] [--progress FLOAT] [--paused]
"""
import argparse
import base64
import json
import math
import os
import pathlib
import subprocess
import tempfile

from material_shapes import wave

PAD = 24
CARD_W = 388
CARD_H = 104
CARD_R = 28

FALLBACK_PALETTE = {
    "surface": "#15130f",
    "surface-container-high": "#2c2922",
    "primary": "#bfce7f",
    "primary-container": "#404c09",
    "on-primary-container": "#dbea98",
    "secondary-container": "#444930",
    "on-surface-variant": "#cbbfaa",
}


def rrect(x, y, w, h, r):
    return (
        f"M{x + r:.2f} {y:.2f}H{x + w - r:.2f}"
        f"A{r:.2f} {r:.2f} 0 0 1 {x + w:.2f} {y + r:.2f}"
        f"V{y + h - r:.2f}A{r:.2f} {r:.2f} 0 0 1 {x + w - r:.2f} {y + h:.2f}"
        f"H{x + r:.2f}A{r:.2f} {r:.2f} 0 0 1 {x:.2f} {y + h - r:.2f}"
        f"V{y + r:.2f}A{r:.2f} {r:.2f} 0 0 1 {x + r:.2f} {y:.2f}Z"
    )


def source_icon_svg(source, bx, by, fg):
    tx, ty = bx - 6.5, by - 6.5
    if source == "spotify":
        return (
            f'<g transform="translate({tx:.1f} {ty:.1f}) scale(0.54)" '
            f'fill="none" stroke="{fg}" stroke-width="2.3" '
            'stroke-linecap="round">'
            '<path d="M5 9.5 C9.5 8 15 8.5 19 10.5"/>'
            '<path d="M6.2 13.2 C10 12 14.5 12.4 17.8 14"/>'
            '<path d="M7.5 16.8 C10.5 16 14 16.3 16.5 17.5"/></g>'
        )
    if source == "browser":
        return (
            f'<g transform="translate({tx:.1f} {ty:.1f}) scale(0.54)" '
            f'fill="none" stroke="{fg}" stroke-width="2.0">'
            '<circle cx="12" cy="12" r="8"/>'
            '<ellipse cx="12" cy="12" rx="3.8" ry="8"/>'
            '<line x1="4.5" y1="12" x2="19.5" y2="12"/></g>'
        )
    if source == "mpv":
        return (
            f'<g transform="translate({tx:.1f} {ty:.1f}) scale(0.54)" '
            f'fill="{fg}">'
            '<path d="M9 6.8L18 12L9 17.2Z"/></g>'
        )
    if source == "kdeconnect":
        return (
            f'<g transform="translate({tx:.1f} {ty:.1f}) scale(0.54)" '
            f'fill="none" stroke="{fg}" stroke-width="2.1">'
            '<rect x="7" y="3.5" width="10" height="17" rx="2.2"/>'
            '<circle cx="12" cy="17.2" r="0.9" fill="currentColor"/></g>'
        )
    return (
        f'<g transform="translate({tx:.1f} {ty:.1f}) scale(0.54)" '
        f'fill="{fg}">'
        '<path d="M10 17.5A2.5 2.5 0 1 1 7.5 15V7.5L17 5.5V15.5'
        'A2.5 2.5 0 1 1 14.5 13V8.4L10 9.4Z"/></g>'
    )


def wavy_progress(x, y, width, progress, active_col, track_col, paused):
    stroke = 4.6
    gap = 6.0
    amp = 0.0 if (paused or progress <= 0.06 or progress >= 0.96) else 2.5
    wavelength = 26.0
    progress = max(0.0, min(1.0, progress))
    active_w = max(0.0, width * progress - (gap / 2.0 if progress > 0 else 0))
    track_x = x + (active_w + gap if active_w > 4 else 0.0)
    track_end = x + width
    parts = []
    if active_w > 4:
        if amp > 0:
            pts = []
            steps = max(24, int(active_w * 2))
            for i in range(steps + 1):
                t = i / steps
                px = x + t * active_w
                edge = min(1.0, min(t * 10.0, (1.0 - t) * 10.0))
                py = (
                    y
                    + math.sin((px - x) * 2.0 * math.pi / wavelength)
                    * amp
                    * edge
                )
                pts.append(f"{px:.2f} {py:.2f}")
            parts.append(
                f'<path d="M{"L".join(pts)}" fill="none" '
                f'stroke="{active_col}" stroke-width="{stroke:.2f}" '
                'stroke-linecap="round" stroke-linejoin="round"/>'
            )
        else:
            parts.append(
                f'<line x1="{x:.2f}" y1="{y:.2f}" '
                f'x2="{x + active_w:.2f}" y2="{y:.2f}" '
                f'stroke="{active_col}" stroke-width="{stroke:.2f}" '
                'stroke-linecap="round"/>'
            )
    if track_end - track_x > 4:
        parts.append(
            f'<line x1="{track_x:.2f}" y1="{y:.2f}" '
            f'x2="{track_end:.2f}" y2="{y:.2f}" '
            f'stroke="{track_col}" stroke-width="{stroke:.2f}" '
            'stroke-linecap="round"/>'
        )
    parts.append(
        f'<circle cx="{track_end:.2f}" cy="{y:.2f}" '
        f'r="{stroke * 0.34:.2f}" fill="{active_col}"/>'
    )
    return "".join(parts)


def square_art_data_uri(art_path, tmpdir):
    if not art_path or not os.path.isfile(art_path):
        return None
    sq = pathlib.Path(tmpdir) / "art.jpg"
    res = subprocess.run(
        [
            "magick",
            art_path,
            "-gravity",
            "center",
            "-crop",
            "%[fx:min(w,h)]x%[fx:min(w,h)]+0+0",
            "+repage",
            "-resize",
            "240x240",
            "-quality",
            "88",
            str(sq),
        ],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    if res.returncode != 0 or not sq.is_file():
        return None
    b64 = base64.b64encode(sq.read_bytes()).decode("ascii")
    return f"data:image/jpeg;base64,{b64}"


def load_palette(path):
    pal = dict(FALLBACK_PALETTE)
    if path and os.path.isfile(path):
        try:
            pal.update(json.loads(pathlib.Path(path).read_text()))
        except (OSError, ValueError):
            pass
    return pal


def build_svg(pal, art_uri, source, progress, paused):
    tw, th = CARD_W + 2 * PAD, CARD_H + 2 * PAD
    inner_pad = 12
    art_sz = CARD_H - 2 * inner_pad
    ax, ay = PAD + inner_pad, PAD + inner_pad
    scale = art_sz / 128.0
    shape = wave(62, 4, 0.13, math.pi / 4)
    bx, by = ax + art_sz - 10, ay + art_sz - 10
    wx = ax + art_sz + 16
    ww = CARD_W - (inner_pad + art_sz + 16) - 56
    wy = PAD + CARD_H - 24

    if art_uri:
        art_layer = (
            f'<image href="{art_uri}" x="{ax}" y="{ay}" '
            f'width="{art_sz}" height="{art_sz}" clip-path="url(#artclip)" '
            'preserveAspectRatio="xMidYMid slice"/>'
        )
    else:
        nx, ny = ax + art_sz / 2.0 - 16, ay + art_sz / 2.0 - 16
        art_layer = (
            f'<path d="{shape}" fill="{pal["surface-container-high"]}" '
            f'transform="translate({ax} {ay}) scale({scale:.5f})"/>'
            f'<g transform="translate({nx:.1f} {ny:.1f}) scale(1.33)" '
            f'fill="{pal["primary"]}">'
            '<path d="M10 17.5A2.5 2.5 0 1 1 7.5 15V7.5L17 5.5V15.5'
            'A2.5 2.5 0 1 1 14.5 13V8.4L10 9.4Z"/></g>'
        )

    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{tw}" height="{th}" '
        f'viewBox="0 0 {tw} {th}">'
        "<defs>"
        '<filter id="sh" x="-40%" y="-40%" width="180%" height="180%">'
        '<feDropShadow dx="0" dy="4.5" stdDeviation="8.5" '
        'flood-color="#000000" flood-opacity="0.22"/>'
        '<feDropShadow dx="0" dy="1.2" stdDeviation="2.2" '
        'flood-color="#000000" flood-opacity="0.34"/>'
        "</filter>"
        '<clipPath id="artclip">'
        f'<path d="{shape}" transform="translate({ax} {ay}) '
        f'scale({scale:.5f})"/>'
        "</clipPath></defs>"
        f'<path d="{rrect(PAD, PAD, CARD_W, CARD_H, CARD_R)}" '
        f'fill="{pal["surface"]}" filter="url(#sh)"/>'
        f"{art_layer}"
        f'<circle cx="{bx}" cy="{by}" r="13.5" fill="{pal["surface"]}"/>'
        f'<circle cx="{bx}" cy="{by}" r="10.5" '
        f'fill="{pal["primary-container"]}"/>'
        f'{source_icon_svg(source, bx, by, pal["on-primary-container"])}'
        + wavy_progress(
            wx,
            wy,
            ww,
            progress,
            pal["primary"],
            pal["secondary-container"],
            paused,
        )
        + "</svg>\n"
    )


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--palette", default="")
    p.add_argument("--art", default="")
    p.add_argument("--source", default="music")
    p.add_argument("--progress", type=float, default=0.0)
    p.add_argument("--paused", action="store_true")
    p.add_argument("--out", required=True)
    args = p.parse_args()

    out_path = pathlib.Path(args.out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    pal = load_palette(args.palette)

    with tempfile.TemporaryDirectory(dir=str(out_path.parent)) as tmpdir:
        art_uri = square_art_data_uri(args.art, tmpdir)
        svg_file = pathlib.Path(tmpdir) / "card.svg"
        png_file = pathlib.Path(tmpdir) / "card.png"
        svg_file.write_text(
            build_svg(pal, art_uri, args.source, args.progress, args.paused),
            encoding="utf-8",
        )
        subprocess.run(
            ["resvg", "--zoom", "3", str(svg_file), str(png_file)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        os.replace(str(png_file), str(out_path))


if __name__ == "__main__":
    main()
