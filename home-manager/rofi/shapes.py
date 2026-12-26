"""Writes the vector shapes of the rofi views as SVG templates.

rofi only draws rounded rectangles. Any other shape is an image of a fixed
size; a mask over a photo is an image with a hole. The @role@ placeholders are
replaced by `scripts.material-theme` with the colors of the wallpaper.

Shadows are images as well. They have no placeholders and are used as they are.

Usage: shapes OUTPUT_DIRECTORY SHADOWS, with SHADOWS from views.nix as JSON
"""
import json
import math
import pathlib
import sys

# Of the photo in the wallpaper picker, see views.nix
PHOTO = (338, 190)


def rounded_rect(size, inset, radius, count):
    """Points with their normals, evenly along the outline from top center."""
    width, height = size
    x0, y0, x1, y1 = inset, inset, width - inset, height - inset
    across, down = x1 - x0 - 2 * radius, y1 - y0 - 2 * radius
    arc = math.pi * radius / 2
    # Lines: x, y, direction. Arcs: center, start angle
    segments = [
        ("line", width / 2, y0, (1, 0), across / 2),
        ("arc", x1 - radius, y0 + radius, -90, arc),
        ("line", x1, y0 + radius, (0, 1), down),
        ("arc", x1 - radius, y1 - radius, 0, arc),
        ("line", x1 - radius, y1, (-1, 0), across),
        ("arc", x0 + radius, y1 - radius, 90, arc),
        ("line", x0, y1 - radius, (0, -1), down),
        ("arc", x0 + radius, y0 + radius, 180, arc),
        ("line", x0 + radius, y0, (1, 0), across / 2),
    ]
    total = sum(segment[-1] for segment in segments)
    for i in range(count):
        rest = i * total / count
        for segment in segments:
            if rest <= segment[-1]:
                break
            rest -= segment[-1]
        kind, x, y, extra, length = segment
        if kind == "line":
            dx, dy = extra
            yield x + dx * rest, y + dy * rest, dy, -dx
        else:
            angle = math.radians(extra + 90 * rest / length)
            nx, ny = math.cos(angle), math.sin(angle)
            yield x + radius * nx, y + radius * ny, nx, ny


def cookie(size, lobes, amplitude, radius, inset=0, steps=12):
    """A closed path around a rounded rectangle with a wavy edge."""
    count = lobes * steps
    points = []
    outline = rounded_rect(size, inset + amplitude, radius, count)
    for i, (x, y, nx, ny) in enumerate(outline):
        offset = amplitude * math.cos(2 * math.pi * i / steps)
        points.append((x + nx * offset, y + ny * offset))
    path = "M{:.1f} {:.1f}".format(*points[0])
    # Catmull-Rom spline through the points, as Bézier curves
    for i in range(count):
        a, b, c, d = (points[(i + k) % count] for k in (-1, 0, 1, 2))
        path += "C{:.1f} {:.1f} {:.1f} {:.1f} {:.1f} {:.1f}".format(
            b[0] + (c[0] - a[0]) / 6, b[1] + (c[1] - a[1]) / 6,
            c[0] - (d[0] - b[0]) / 6, c[1] - (d[1] - b[1]) / 6,
            *c,
        )
    return path + "Z"


def svg(size, *layers):
    width, height = size
    paths = "".join(
        f'<path fill="{color}" fill-rule="evenodd" d="{path}"/>'
        for color, path in layers
    )
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" '
        f'height="{height}" viewBox="0 0 {width} {height}">{paths}</svg>\n'
    )


def shadow(view, path, size, radii, grow, opacity):
    """Cuts `view` (x, y, width, height) out of the shadow of a box.

    The box has its top left corner at 0, 0. The shadow is a stack of boxes
    that grow by `grow` (top, side, bottom) pixels and add up to `opacity`.
    """
    layers = 40
    (width, height), (top, side, bottom) = size, grow
    shapes = []
    before = 0
    for i in range(1, layers + 1):
        now = opacity * (i / layers) ** 2
        alpha, before = (now - before) / (1 - before), now
        g = 1 - (i - 1) / layers
        x0, x1 = -side * g, width + side * g
        y0, y1 = -top * g, height + bottom * g
        rx = [r + side * g for r in radii]
        ry = [r + e * g for r, e in zip(radii, (top, top, bottom, bottom))]
        shapes.append(
            f'<path fill-opacity="{alpha:.4f}" d="'
            f"M{x0 + rx[0]:.2f} {y0:.2f}H{x1 - rx[1]:.2f}"
            f"A{rx[1]:.2f} {ry[1]:.2f} 0 0 1 {x1:.2f} {y0 + ry[1]:.2f}"
            f"V{y1 - ry[2]:.2f}"
            f"A{rx[2]:.2f} {ry[2]:.2f} 0 0 1 {x1 - rx[2]:.2f} {y1:.2f}"
            f"H{x0 + rx[3]:.2f}"
            f"A{rx[3]:.2f} {ry[3]:.2f} 0 0 1 {x0:.2f} {y1 - ry[3]:.2f}"
            f"V{y0 + ry[0]:.2f}"
            f'A{rx[0]:.2f} {ry[0]:.2f} 0 0 1 {x0 + rx[0]:.2f} {y0:.2f}Z"/>'
        )
    x, y, w, h = view
    path.write_text(
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" '
        f'viewBox="{x} {y} {w} {h}">{"".join(shapes)}</svg>\n'
    )


def shadows(out, spec):
    """One image for the search field, and pieces for the results.

    Corners and edges are cut from a box that is large enough. The edges are
    the same everywhere, so rofi can repeat them to any height or width.
    """
    top, side, bottom = spec["search"]["grow"]
    width, height = spec["search"]["size"]
    view = (-side, -top, width + 2 * side, height + top + bottom)
    shadow(
        view, out / "search.svg", (width, height), spec["search"]["radii"],
        (top, side, bottom), spec["opacity"],
    )

    grow = top, side, bottom = spec["results"]["grow"]
    corner, large = spec["corner"], 1000
    column, row = corner + side, corner + bottom
    left, right, low = -side, large - corner, large - corner
    pieces = {
        "top-left": (left, 0, column, corner),
        "top-right": (right, 0, column, corner),
        "left": (left, large // 2, column, column),
        "right": (right, large // 2, column, column),
        "bottom-left": (left, low, column, row),
        "bottom": (large // 2, low, row, row),
        "bottom-right": (right, low, column, row),
    }
    for name, view in pieces.items():
        shadow(
            view, out / f"{name}.svg", (large, large),
            spec["results"]["radii"], grow, spec["opacity"],
        )


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for name, spec in json.loads(sys.argv[2]).items():
        folder = out / "shadows" / name
        folder.mkdir(parents=True)
        shadows(folder, spec)
    width, height = PHOTO
    outer = cookie(PHOTO, 20, 4.5, 62)
    inner = cookie(PHOTO, 20, 4.5, 57, inset=6)
    around = f"M0 0H{width}V{height}H0Z" + outer
    for name, ring in (("photo", "primary"), ("photo-active", "tertiary")):
        image = svg(PHOTO, ("@surface@", around), (f"@{ring}@", outer + inner))
        (out / f"{name}.svg").write_text(image)


if __name__ == "__main__":
    main()
