"""Writes the shapes of hyprlock as SVG templates for `scripts.material-theme`.

The @role@ placeholders are replaced by `scripts.material-theme` with the
colors of the wallpaper and rasterized to 3x PNGs via resvg.

Usage: shapes OUTPUT_DIRECTORY [USERNAME]
"""
import math
import pathlib
import sys

from material_shapes import corners, wave

PAD = 24


def rrect(x, y, w, h, radii):
    """SVG path for a rectangle with per-corner radii (tl, tr, br, bl)."""
    if isinstance(radii, (int, float)):
        tl = tr = br = bl = float(radii)
    else:
        tl, tr, br, bl = [float(r) for r in radii]
    mr = min(w / 2.0, h / 2.0)
    tl, tr, br, bl = min(tl, mr), min(tr, mr), min(br, mr), min(bl, mr)
    return (
        f"M{x + tl:.2f} {y:.2f}"
        f"H{x + w - tr:.2f}A{tr:.2f} {tr:.2f} 0 0 1 {x + w:.2f} {y + tr:.2f}"
        f"V{y + h - br:.2f}"
        f"A{br:.2f} {br:.2f} 0 0 1 {x + w - br:.2f} {y + h:.2f}"
        f"H{x + bl:.2f}A{bl:.2f} {bl:.2f} 0 0 1 {x:.2f} {y + h - bl:.2f}"
        f"V{y + tl:.2f}A{tl:.2f} {tl:.2f} 0 0 1 {x + tl:.2f} {y:.2f}Z"
    )


def shadow_defs(b1=2.2, dy1=1.2, o1=0.34, b2=8.5, dy2=4.5, o2=0.22):
    return (
        "<defs>"
        '<filter id="sh" x="-40%" y="-40%" width="180%" height="180%">'
        f'<feDropShadow dx="0" dy="{dy2}" stdDeviation="{b2}" '
        f'flood-color="#000000" flood-opacity="{o2}"/>'
        f'<feDropShadow dx="0" dy="{dy1}" stdDeviation="{b1}" '
        f'flood-color="#000000" flood-opacity="{o1}"/>'
        "</filter></defs>"
    )


def lock_icon(cx, cy, color, size=24.0):
    """Material Symbols Rounded filled padlock, optically centered."""
    s = size / 24.0
    tx, ty = cx - 12.0 * s, cy - 11.7 * s
    return (
        f'<g transform="translate({tx:.2f} {ty:.2f}) scale({s:.5f})" '
        f'fill="{color}">'
        '<path d="M6.5 21.2C5.4 21.2 4.5 20.3 4.5 19.2V11.2'
        "C4.5 10.1 5.4 9.2 6.5 9.2H7.5V7.2"
        "C7.5 4.71 9.51 2.7 12 2.7C14.49 2.7 16.5 4.71 16.5 7.2V9.2H17.5"
        "C18.6 9.2 19.5 10.1 19.5 11.2V19.2"
        "C19.5 20.3 18.6 21.2 17.5 21.2H6.5Z"
        "M9.6 9.2H14.4V7.2C14.4 5.87 13.33 4.8 12 4.8"
        "C10.67 4.8 9.6 5.87 9.6 7.2V9.2Z"
        "M12 16.9C12.94 16.9 13.7 16.14 13.7 15.2"
        "C13.7 14.26 12.94 13.5 12 13.5"
        'C11.06 13.5 10.3 14.26 10.3 15.2C10.3 16.14 11.06 16.9 12 16.9Z" '
        'fill-rule="evenodd"/></g>'
    )


def fail_icon(cx, cy, color, size=25.0):
    """Material Symbols Rounded exclamation mark, dead-centered."""
    s = size / 24.0
    tx, ty = cx - 12.0 * s, cy - 12.0 * s
    return (
        f'<g transform="translate({tx:.2f} {ty:.2f}) scale({s:.5f})" '
        f'fill="{color}">'
        '<rect x="10.4" y="4.6" width="3.2" height="9.4" rx="1.6"/>'
        '<circle cx="12" cy="17.6" r="1.9"/></g>'
    )


def user_icon(cx, cy, color, size=17.0):
    """Material Symbols Rounded person glyph, dead-centered."""
    s = size / 24.0
    tx, ty = cx - 12.0 * s, cy - 12.0 * s
    return (
        f'<g transform="translate({tx:.2f} {ty:.2f}) scale({s:.5f})" '
        f'fill="{color}">'
        '<circle cx="12" cy="8.2" r="3.7"/>'
        '<path d="M5.2 18.6C5.2 15.4 8.2 13.6 12 13.6'
        "C15.8 13.6 18.8 15.4 18.8 18.6"
        'C18.8 19.3 18.2 19.8 17.5 19.8H6.5C5.8 19.8 5.2 19.3 5.2 18.6Z"/>'
        "</g>"
    )


def wrap_svg(w, h, body):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
        f'viewBox="0 0 {w} {h}">{body}</svg>\n'
    )


def date_weather_svg():
    """Waybar-style Date tab [20, 20, 6, 6] + detached Weather leaf."""
    w, h = 286, 46
    tw, th = w + 2 * PAD, h + 2 * PAD
    tab = rrect(PAD, PAD, 174, h, (20, 20, 6, 6))
    leaf = rrect(PAD + 174 + 10, PAD, 102, h, (22, 8, 22, 8))
    return wrap_svg(
        tw,
        th,
        shadow_defs()
        + f'<path d="{tab}" fill="@surface@" filter="url(#sh)"/>'
        + f'<path d="{leaf}" fill="@primary-container@" filter="url(#sh)"/>',
    )


def battery_svg():
    """Half-rect left (12px) + 3 Waybar scallops on the right."""
    w, h = 122, 46
    tw, th = w + 2 * PAD, h + 2 * PAD
    sc_r = h / 6.0
    rx = PAD + w - sc_r
    rl = 12.0
    outer = (
        f"M{PAD + rl:.2f} {PAD:.2f}H{rx:.2f}"
        f"A{sc_r:.2f} {sc_r:.2f} 0 0 1 {rx:.2f} {PAD + 2 * sc_r:.2f}"
        f"A{sc_r:.2f} {sc_r:.2f} 0 0 1 {rx:.2f} {PAD + 4 * sc_r:.2f}"
        f"A{sc_r:.2f} {sc_r:.2f} 0 0 1 {rx:.2f} {PAD + h:.2f}"
        f"H{PAD + rl:.2f}A{rl:.2f} {rl:.2f} 0 0 1 {PAD:.2f} {PAD + h - rl:.2f}"
        f"V{PAD + rl:.2f}A{rl:.2f} {rl:.2f} 0 0 1 {PAD + rl:.2f} {PAD:.2f}Z"
    )
    inner = rrect(PAD + 4, PAD + 4, w - 14, h - 8, (8, 16, 16, 8))
    return wrap_svg(
        tw,
        th,
        shadow_defs(1.8, 1.0, 0.32, 6.0, 3.0, 0.20)
        + f'<path d="{outer}" fill="@surface@" filter="url(#sh)"/>'
        + f'<path d="{inner}" fill="@secondary-container@"/>',
    )


def user_svg(username):
    """Soft-square user card sized for any username, with 8-lobe cookie."""
    w = max(112, 64 + len(username) * 10 + 18)
    h = 46
    tw, th = w + 2 * PAD, h + 2 * PAD
    c_sz = 34
    cx, cy = PAD + 6, PAD + (h - c_sz) / 2.0
    cookie = wave(58, 8, 0.075)
    body = (
        shadow_defs()
        + f'<path d="{rrect(PAD, PAD, w, h, 14)}" fill="@surface@" '
        + 'filter="url(#sh)"/>'
        + f'<path d="{cookie}" fill="@tertiary-container@" '
        + f'transform="translate({cx:.2f} {cy:.2f}) '
        + f'scale({c_sz / 128.0:.5f})"/>'
        + user_icon(
            cx + c_sz / 2.0,
            cy + c_sz / 2.0,
            "@on-tertiary-container@",
        )
    )
    return wrap_svg(tw, th, body)


def pw_shadow_svg():
    """Soft two-layer shadow backdrop behind the 416x72 native input-field."""
    w, h = 416, 72
    tw, th = w + 2 * PAD, h + 2 * PAD
    # Inset 2px so opaque input-field covers the interior cleanly
    pill = rrect(PAD + 2, PAD + 2, w - 4, h - 4, (h - 4) / 2.0)
    return wrap_svg(
        tw,
        th,
        shadow_defs()
        + f'<path d="{pill}" fill="#000000" filter="url(#sh)"/>',
    )


def badge_svg(shape_path, fill_role, icon_svg):
    size = 52
    scale = size / 128.0
    body = (
        f'<path d="{shape_path}" fill="@{fill_role}@" '
        f'transform="scale({scale:.5f})"/>'
        + icon_svg
    )
    return wrap_svg(size, size, body)


def main():
    out = pathlib.Path(sys.argv[1])
    username = sys.argv[2] if len(sys.argv) > 2 else "mn"
    out.mkdir(parents=True, exist_ok=True)

    (out / "date-weather.svg").write_text(date_weather_svg())
    (out / "battery.svg").write_text(battery_svg())
    (out / "user.svg").write_text(user_svg(username))
    (out / "pw-shadow.svg").write_text(pw_shadow_svg())
    (out / "lock-clover.svg").write_text(
        badge_svg(
            wave(58, 4, 0.13, math.pi / 4),
            "primary",
            lock_icon(26.0, 26.0, "@on-primary@"),
        )
    )
    (out / "lock-check.svg").write_text(
        badge_svg(
            wave(58, 12, 0.055),
            "tertiary",
            lock_icon(26.0, 26.0, "@on-tertiary@"),
        )
    )
    (out / "lock-fail.svg").write_text(
        badge_svg(
            corners(62, 9, 7, inner=46),
            "error",
            fail_icon(26.0, 26.0, "@on-error@"),
        )
    )


if __name__ == "__main__":
    main()
