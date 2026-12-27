"""Writes the shapes of the bar as SVG templates, see style.nix.

The @role@ placeholders are replaced by `scripts.material-theme` with the
colors of the wallpaper.

Usage: shapes OUTPUT_DIRECTORY
"""
import math
import pathlib
import sys

from material_shapes import box, corners, petals, svg, wave

# Some room around it, as an image that is cut off looks broken
RADIUS = 58

# Every workspace has its own shape, with as many corners as its number
WORKSPACES = {
    "0": box(54, (54, 54, 54, 54)),
    "1": box(53, (53, 10, 53, 53)),
    "2": box(52, (52, 14, 52, 14)),
    "3": corners(78, 3, 40, down=8),
    "4": wave(RADIUS, 4, 0.13, math.pi / 4),
    "5": corners(65, 5, 26, down=2),
    "6": petals(RADIUS, 6, 0.24),
    "7": corners(63, 7, 15, inner=46),
    "8": petals(RADIUS, 8, 0.18),
    "9": corners(62, 9, 7, inner=46),
}
# With a number inside, placed by eye: lower, where it has more room
NUMBERED = {
    "3": corners(78, 3, 40, down=9),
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
        "cookie-primary": ("primary", wave(RADIUS, 8, 0.075)),
        "cookie-tertiary": ("tertiary", wave(RADIUS, 12, 0.055)),
        "flower-tertiary": ("tertiary", petals(RADIUS, 6, 0.24)),
        "burst-error": ("error", corners(62, 9, 7, inner=46)),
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
        (out / f"{name}.svg").write_text(svg(path, f"@{color}@"))
    cookie = f"translate(18 15) scale({15 / RADIUS:.4f}) translate(-64 -64)"
    for color in ("surface", "primary-container"):
        (out / f"panel-cookie-{color}.svg").write_text(
            panel(wave(RADIUS, 8, 0.075), 36, color, cookie)
        )
    (out / "panel-scalloped.svg").write_text(panel(SCALLOPED, 66, "surface"))


if __name__ == "__main__":
    main()
