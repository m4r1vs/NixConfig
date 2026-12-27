"""Writes the shapes of the notifications as SVG templates, see style.nix.

The @role@ placeholders are replaced by `scripts.material-theme` with the
colors of the wallpaper. The black "-symbolic" shapes get theirs from CSS.

Usage: shapes OUTPUT_DIRECTORY
"""
import math
import pathlib
import sys

from material_shapes import box, circle, corners, petals, svg, wave

RADIUS = 62

# One for each `shape-<n>` class, roomy enough for an icon or a photo
APPS = [
    wave(RADIUS, 4, 0.13, math.pi / 4),
    corners(69, 5, 26, down=3),
    petals(RADIUS, 8, 0.18),
    box(57, (57, 57, 26, 26)),
    wave(RADIUS, 6, 0.09),
    box(57, (57, 22, 57, 22)),
    corners(67, 6, 30),
    corners(68, 8, 11, inner=51),
]
# That of the mascot. Its icons are cut to exactly this shape by
# notification_icons.py in the Blender repository, so change it in both
COOKIE = wave(RADIUS, 8, 0.06)

SPARK = (
    "M64 8C68 44 84 60 120 64C84 68 68 84 64 120"
    "C60 84 44 68 8 64C44 60 60 44 64 8Z"
)

# What is shown larger or has only one color: role, path and opacity
IMAGES = {
    "button": ("primary", wave(RADIUS, 8, 0.075), 1),
    "button-hover": ("primary", wave(RADIUS, 12, 0.055), 1),
    "button-disabled": ("on-primary-container", wave(RADIUS, 8, 0.075), 0.14),
    "toggle": ("on-primary-container", circle(RADIUS), 0.14),
    "toggle-hover": ("on-primary-container", circle(RADIUS), 0.24),
    "empty": ("primary-container", wave(RADIUS, 12, 0.04), 1),
    "spark": ("on-primary-container", SPARK, 1),
}


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    symbolic = {f"app-{i}": path for i, path in enumerate(APPS)}
    for name, path in {**symbolic, "cookie": COOKIE}.items():
        (out / f"{name}-symbolic.svg").write_text(svg(path, "#000"))
    for name, (color, path, opacity) in IMAGES.items():
        (out / f"{name}.svg").write_text(svg(path, f"@{color}@", 512, opacity))


if __name__ == "__main__":
    main()
