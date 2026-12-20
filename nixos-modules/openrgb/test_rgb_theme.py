"""Unit tests for rgb_theme.py."""

import json
import tempfile
import unittest
from pathlib import Path

import rgb_theme


SAMPLE_OPENRGB_OUTPUT = """\
0: MSI GeForce RTX 2070 SUPER Gaming X Trio
  Type:           GPU
  Description:    MSI GeForce RTX 2070 SUPER Gaming X Trio
  Location:       I2C: NVIDIA i2c adapter 1 at a:00.0 (/dev/i2c-1), address 0x68
  Modes: Direct [Rainbow] Raindrop Magic Patrolling Off
  Zones: GPU
1: Gigabyte X570 AORUS ELITE
  Type:           Motherboard
  Modes: Direct [Static] Breathing 'Color Cycle' Wave
2: Corsair Vengeance RGB Pro DDR4
  Type:           DRAM
  Modes: [Direct] Custom 'Color Shift' 'Rainbow Wave'
3: Corsair Lighting Node Pro
  Type:           LED Strip
  Modes: Direct [Static] 'Rainbow Wave'
4: Corsair H150i PRO RGB
  Type:           Cooler
  Modes: [Direct] Blinking 'Color Shift' Pulsing
5: OBINS Anne Pro 2
  Type:           Keyboard
  Modes: [Direct]
"""


class TestRgbTheme(unittest.TestCase):
    def test_srgb_to_led(self) -> None:
        # Birch_Trunks olive green pulls away from neon yellow into true green
        self.assertEqual(rgb_theme.srgb_to_led("#81913F"), "5CFF0A")
        # Birch_Trunks warm orange stays rich orange with minimal blue
        self.assertEqual(rgb_theme.srgb_to_led("#DB8C4B"), "FF4305")
        # Pure yellow stays yellow (not shifted toward green)
        self.assertEqual(rgb_theme.srgb_to_led("#FEE801"), "FFD100")
        # Neutral gray stays neutral white
        self.assertEqual(rgb_theme.srgb_to_led("#D8D8D8"), "FFFFFF")
        self.assertEqual(rgb_theme.srgb_to_led("#000000"), "000000")

    def test_scale_hex(self) -> None:
        self.assertEqual(rgb_theme.scale_hex("#5CFF0A", 100), "5CFF0A")
        self.assertEqual(rgb_theme.scale_hex("#5CFF0A", 15), "0E2602")
        self.assertEqual(rgb_theme.scale_hex("#FF4305", 15), "260A01")
        self.assertEqual(rgb_theme.scale_hex("#FFFFFF", 0), "000000")
        self.assertEqual(rgb_theme.scale_hex("#000000", 15), "000000")
        # Very dark non-black color should not extinguish completely when dimmed
        self.assertEqual(rgb_theme.scale_hex("#000300", 10), "000100")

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

    def test_parse_openrgb_devices_and_args(self) -> None:
        devices = rgb_theme.parse_openrgb_devices(SAMPLE_OPENRGB_OUTPUT)
        self.assertEqual(len(devices), 6)
        self.assertEqual(devices[0]["type"], "GPU")
        self.assertIn("Rainbow", devices[0]["modes"])
        self.assertIn("Color Cycle", devices[1]["modes"])
        self.assertIn("Color Shift", devices[2]["modes"])

        args = rgb_theme.build_openrgb_args(
            devices,
            primary="5CFF0A",
            secondary="FF4305",
            secondary_types={"gpu", "dram", "cooler"},
            skip_substrings=["lighting node pro", "h150i"],
        )
        # Expect devices 0 (GPU->Direct/secondary), 1 (Mobo->Static/primary),
        # 2 (DRAM->Color Shift 2-color/secondary), 5 (Keyboard->Direct/primary);
        # 3 and 4 skipped for liquidctl.
        self.assertEqual(
            args,
            [
                "-d",
                "0",
                "-m",
                "Direct",
                "-b",
                "100",
                "-c",
                "FF4305",
                "-d",
                "1",
                "-m",
                "Static",
                "-b",
                "100",
                "-c",
                "5CFF0A",
                "-d",
                "2",
                "-m",
                "Color Shift",
                "-b",
                "100",
                "-c",
                "FF4305,FF4305",
                "-d",
                "5",
                "-m",
                "Direct",
                "-b",
                "100",
                "-c",
                "5CFF0A",
            ],
        )


if __name__ == "__main__":
    unittest.main()
