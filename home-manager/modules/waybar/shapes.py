"""Writes the shapes of the bar as SVG templates, see style.nix.

GTK only draws rounded rectangles, so any other shape is an image. The @role@
placeholders are replaced by `scripts.material-theme` with the colors of the
wallpaper. Images are larger than they are shown, so they stay sharp.

Usage: shapes OUTPUT_DIRECTORY
"""
import math
import pathlib
import sys

SIZE = 128
CENTER = SIZE / 2
# Some room around it, as an image that is cut off looks broken
RADIUS = 58


def polar(radius, steps=360):
    """A closed path of the distance from the center at each angle."""
    points = []
    for i in range(steps):
        angle = 2 * math.pi * i / steps
        r = radius(angle)
        x, y = CENTER + r * math.sin(angle), CENTER - r * math.cos(angle)
        points.append(f"{x:.1f} {y:.1f}")
    return "M" + "L".join(points) + "Z"


def wave(lobes, depth, turn=0.0):
    """A cookie with a soft edge."""
    return polar(
        lambda a: RADIUS * (1 - depth + depth * math.cos(lobes * (a - turn)))
    )


def petals(lobes, depth):
    """A flower: round outside, with a notch between two petals."""
    return polar(
        lambda a: RADIUS * (1 - depth + depth * abs(math.cos(lobes * a / 2)))
    )


def rounded(points, radius):
    """A polygon whose corners are cut by `radius` and rounded."""
    path = ""
    for i, (x, y) in enumerate(points):
        ends = []
        for px, py in (points[i - 1], points[(i + 1) % len(points)]):
            length = math.hypot(px - x, py - y)
            cut = min(radius, length / 2) / length
            ends.append((x + (px - x) * cut, y + (py - y) * cut))
        (ax, ay), (bx, by) = ends
        path += f"{'L' if path else 'M'}{ax:.1f} {ay:.1f}"
        path += f"Q{x:.1f} {y:.1f} {bx:.1f} {by:.1f}"
    return path + "Z"


def corners(count, radius, outer=RADIUS, inner=None, down=0):
    """A regular polygon, or a star if it has an inner radius."""
    points = []
    for i in range(count):
        for r, turn in ((outer, 0), (inner, 0.5)):
            if r is None:
                continue
            angle = 2 * math.pi * (i + turn) / count
            points.append((
                CENTER + r * math.sin(angle),
                CENTER + down - r * math.cos(angle),
            ))
    return rounded(points, radius)


def box(half, radii):
    """A square with its own radius for each corner, from the top left."""
    a, b = CENTER - half, CENTER + half
    tl, tr, br, bl = radii
    return (
        f"M{a + tl} {a}H{b - tr}A{tr} {tr} 0 0 1 {b} {a + tr}"
        f"V{b - br}A{br} {br} 0 0 1 {b - br} {b}"
        f"H{a + bl}A{bl} {bl} 0 0 1 {a} {b - bl}"
        f"V{a + tl}A{tl} {tl} 0 0 1 {a + tl} {a}Z"
    )


# Every workspace has its own shape, with as many corners as its number
WORKSPACES = {
    "0": box(54, (54, 54, 54, 54)),
    "1": box(53, (53, 10, 53, 53)),
    "2": box(52, (52, 14, 52, 14)),
    "3": corners(3, 40, outer=78, down=8),
    "4": wave(4, 0.13, math.pi / 4),
    "5": corners(5, 26, outer=65, down=2),
    "6": petals(6, 0.24),
    "7": corners(7, 15, outer=63, inner=46),
    "8": petals(8, 0.18),
    "9": corners(9, 7, outer=62, inner=46),
}
# With a number inside, placed by eye: lower, where it has more room
NUMBERED = {
    "3": corners(3, 40, outer=78, down=14),
}


def panel(path, width, color, transform=""):
    """A whole panel of the bar in logical pixels, 30 high and with its shadow.

    There are 3px left and right of it and 4px below for the shadow, as in
    style.nix, and the image is four times as large.
    """
    height = 34
    shape = f'd="{path}" transform="{transform}"'
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width * 4}" '
        f'height="{height * 4}" viewBox="0 0 {width} {height}">'
        '<filter id="shadow" x="-20%" y="-20%" width="140%" height="150%">'
        '<feGaussianBlur stdDeviation="1.1"/></filter>'
        '<g transform="translate(0 1)" filter="url(#shadow)">'
        f'<path fill-opacity="0.42" {shape}/></g>'
        f'<path fill="@{color}@" {shape}/></svg>\n'
    )


# Round on the left, scalloped on the right. style.nix stretches the middle
SCALLOPED = (
    "M18 0H58A5 5 0 0 1 58 10A5 5 0 0 1 58 20A5 5 0 0 1 58 30"
    "H18A15 15 0 0 1 18 0Z"
)


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    images = {
        "cookie-primary": ("primary", wave(8, 0.075)),
        "cookie-tertiary": ("tertiary", wave(12, 0.055)),
        "flower-tertiary": ("tertiary", petals(6, 0.24)),
        "burst-error": ("error", corners(9, 7, outer=62, inner=46)),
    }
    states = {
        "": "outline-variant",
        "-hover": "on-surface-variant",
        "-active": "primary",
        "-urgent": "tertiary",
    }
    for name, path in WORKSPACES.items():
        for state, color in states.items():
            if state in ("-active", "-urgent"):
                path = NUMBERED.get(name, path)
            images[f"workspace-{name}{state}"] = (color, path)
    for name, (color, path) in images.items():
        (out / f"{name}.svg").write_text(
            f'<svg xmlns="http://www.w3.org/2000/svg" width="{SIZE}" '
            f'height="{SIZE}"><path fill="@{color}@" d="{path}"/></svg>\n'
        )
    cookie = f"translate(18 15) scale({15 / RADIUS:.4f}) translate(-64 -64)"
    for color in ("surface", "primary-container"):
        (out / f"panel-cookie-{color}.svg").write_text(
            panel(wave(8, 0.075), 36, color, cookie)
        )
    (out / "panel-scalloped.svg").write_text(panel(SCALLOPED, 66, "surface"))


if __name__ == "__main__":
    main()
