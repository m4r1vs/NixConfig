"""Unit tests for color_math.py and rgb_theme.py."""

import json
import tempfile
import unittest
from pathlib import Path

import color_math
import rgb_theme


SAMPLE_OPENRGB_OUTPUT = """\
0: Corsair Vengeance RGB Pro DDR4
  Type:           DRAM
  Modes: [Direct] Custom 'Color Shift' 'Rainbow Wave'
1: MSI GeForce RTX 2070 SUPER Gaming X Trio
  Type:           GPU
  Modes: Direct [Rainbow] Raindrop Off
2: Anne Pro 2
  Type:           Keyboard
  Modes: [Direct]
3: X570 AORUS ELITE
  Type:           Motherboard
  Modes: Direct [Static] Breathing 'Color Cycle'
"""


class TestColorMath(unittest.TestCase):
    def test_oklab_roundtrip_primaries_and_greys(self) -> None:
        samples = [
            (0.0, 0.0, 0.0),
            (1.0, 1.0, 1.0),
            (0.5, 0.5, 0.5),
            (0.18, 0.18, 0.18),
            (1.0, 0.0, 0.0),
            (0.0, 1.0, 0.0),
            (0.0, 0.0, 1.0),
            (1.0, 1.0, 0.0),
            (0.0, 1.0, 1.0),
            (1.0, 0.0, 1.0),
            (0.42, 0.15, 0.77),
        ]
        for rgb in samples:
            lab = color_math.linear_srgb_to_oklab(rgb)
            lch = color_math.oklab_to_oklch(lab)
            lab2 = color_math.oklch_to_oklab(lch)
            rgb2 = color_math.oklab_to_linear_srgb(lab2)
            for a, b in zip(rgb, rgb2):
                self.assertLess(abs(a - b), 1e-5, f"roundtrip mismatch: {rgb}")

    def test_black_maps_strictly_to_zero(self) -> None:
        dev = {
            "u_min": [6, 5, 4],
            "white_point": [0.9, 0.8, 1.0],
            "u_max": [230, 205, 255],
            "gamma": [2.2, 2.0, 1.8],
            "matrix": [
                [0.95, 0.05, 0.0],
                [0.0, 0.92, 0.08],
                [0.0, 0.0, 1.0],
            ],
        }
        self.assertEqual(
            color_math.transform_hex_for_device("#000000", dev, boost=True),
            (0, 0, 0),
        )
        self.assertEqual(
            color_math.transform_hex_for_device("#000000", dev, boost=False),
            (0, 0, 0),
        )

    def test_white_no_boost_invariant_to_gamma_and_row_sum_matrix(self) -> None:
        u_max = (242, 210, 198)
        for gamma in ([1.0, 1.0, 1.0], [2.2, 2.2, 2.2], [1.6, 2.1, 2.5]):
            for matrix in (
                [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]],
                [[0.94, 0.06, 0.0], [0.04, 0.91, 0.05], [0.0, 0.03, 0.97]],
            ):
                dev = {
                    "u_min": [3, 4, 2],
                    "u_max": list(u_max),
                    "gamma": gamma,
                    "matrix": matrix,
                }
                self.assertEqual(
                    color_math.transform_hex_for_device(
                        "#ffffff", dev, boost=False
                    ),
                    u_max,
                )

    def test_outputs_within_byte_bounds_and_gamut_mapped(self) -> None:
        dev = {
            "u_min": [2, 2, 2],
            "u_max": [255, 240, 230],
            "gamma": [1.8, 2.0, 2.2],
            # Row-sum = 1 matrix with negative off-diagonal to exercise binary search
            "matrix": [
                [1.15, -0.10, -0.05],
                [-0.05, 1.10, -0.05],
                [0.0, -0.08, 1.08],
            ],
        }
        for hx in (
            "#ff0000",
            "#00ff00",
            "#0000ff",
            "#ff8000",
            "#00ffff",
            "#ff00ff",
            "#1e222a",
            "#81913f",
            "#db8c4b",
            "#777777",
        ):
            for boost in (True, False):
                out = color_math.transform_hex_for_device(
                    hx, dev, boost=boost
                )
                self.assertEqual(len(out), 3)
                for ch in out:
                    self.assertIsInstance(ch, int)
                    self.assertGreaterEqual(ch, 0)
                    self.assertLessEqual(ch, 255)


class TestRgbTheme(unittest.TestCase):
    def test_load_palette_fallback_and_file(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            missing = str(Path(tmp) / "missing.json")
            self.assertEqual(
                rgb_theme.load_palette(missing, "#6c7b2e", "#db8c4b"),
                ("6C7B2E", "DB8C4B"),
            )

            palette = Path(tmp) / "palette.json"
            palette.write_text(
                json.dumps(
                    {
                        "primary_hex": "#81913F",
                        "secondary_hex": "#DB8C4B",
                    }
                ),
                encoding="utf-8",
            )
            self.assertEqual(
                rgb_theme.load_palette(str(palette), "#6c7b2e", "#db8c4b"),
                ("81913F", "DB8C4B"),
            )

    def test_parse_openrgb_devices_and_pick_mode(self) -> None:
        devices = rgb_theme.parse_openrgb_devices(SAMPLE_OPENRGB_OUTPUT)
        self.assertEqual(len(devices), 4)
        self.assertEqual(rgb_theme.pick_mode(devices[0]), ("Color Shift", 2))
        self.assertEqual(rgb_theme.pick_mode(devices[1]), ("Direct", 1))
        self.assertEqual(rgb_theme.pick_mode(devices[2]), ("Direct", 1))
        self.assertEqual(rgb_theme.pick_mode(devices[3]), ("Static", 1))


if __name__ == "__main__":
    unittest.main()
