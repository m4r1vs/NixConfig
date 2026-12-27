"""Shapes of Material 3 Expressive as SVG paths, for the shapes.py of Waybar
and swaync.

CSS in GTK only draws rounded rectangles, so any other shape is an image.
"""
import math

SIZE = 128
CENTER = SIZE / 2


def polar(radius, steps=360):
    """A closed path of the distance from the center at each angle."""
    points = []
    for i in range(steps):
        angle = 2 * math.pi * i / steps
        r = radius(angle)
        x, y = CENTER + r * math.sin(angle), CENTER - r * math.cos(angle)
        points.append(f"{x:.1f} {y:.1f}")
    return "M" + "L".join(points) + "Z"


def circle(radius):
    return polar(lambda a: radius)


def wave(radius, lobes, depth, turn=0.0):
    """A cookie with a soft edge."""
    return polar(
        lambda a: radius * (1 - depth + depth * math.cos(lobes * (a - turn)))
    )


def petals(radius, lobes, depth):
    """A flower: round outside, with a notch between two petals."""
    return polar(
        lambda a: radius * (1 - depth + depth * abs(math.cos(lobes * a / 2)))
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


def corners(outer, count, radius, inner=None, down=0):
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


def svg(path, color, size=SIZE, opacity=1):
    """An image of the path. It should be larger than shown, to stay sharp."""
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" '
        f'height="{size}" viewBox="0 0 {SIZE} {SIZE}">'
        f'<path fill="{color}" fill-opacity="{opacity}" d="{path}"/></svg>\n'
    )
