"""Daemonless one-shot RGB theme synchronizer for OpenRGB + liquidctl."""

from __future__ import annotations

import argparse
import colorsys
import fcntl
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

LOCK_DIR = "/run/rgb-theme"
PREFERRED_MODES = ("Static", "Direct", "Custom")


def normalize_hex(value: str) -> str:
    cleaned = value.strip().lstrip("#").upper()
    if len(cleaned) != 6 or any(c not in "0123456789ABCDEF" for c in cleaned):
        raise ValueError(f"invalid hex color: {value!r}")
    return cleaned


def srgb_to_led(
    hex_color: str, gamma: float = 2.2, sat_power: float = 0.45
) -> str:
    """Convert a muted sRGB UI hex color into a vivid linear-PWM LED color."""
    clean = normalize_hex(hex_color)
    if clean == "000000":
        return "000000"

    r, g, b = (int(clean[i : i + 2], 16) / 255.0 for i in (0, 2, 4))
    h, s, v = colorsys.rgb_to_hsv(r, g, b)
    h_deg = h * 360.0

    # On bright linear RGB LEDs, olive/yellow-green hues (60°–120°, G > R)
    # look yellow due to Bezold-Brücke hue shift unless pulled closer to green.
    # True yellows (<= 60°, R >= G) stay untouched.
    if 60.0 < h_deg < 120.0:
        t = (h_deg - 60.0) / 60.0
        h = (60.0 + 60.0 * (t**0.45)) / 360.0

    if s > 0.08:
        s = min(1.0, s**sat_power)

    r2, g2, b2 = colorsys.hsv_to_rgb(h, s, 1.0 if v > 0.0 else 0.0)
    lin = [min(255, max(0, round((ch**gamma) * 255))) for ch in (r2, g2, b2)]
    return f"{lin[0]:02X}{lin[1]:02X}{lin[2]:02X}"


def scale_hex(hex_color: str, percent: int) -> str:
    clean = normalize_hex(hex_color)
    if percent <= 0 or clean == "000000":
        return "000000"
    if percent >= 100:
        return clean

    rgb = [int(clean[i : i + 2], 16) for i in (0, 2, 4)]
    scaled = [min(255, max(0, round(ch * percent / 100.0))) for ch in rgb]
    if scaled == [0, 0, 0]:
        brightest = max(range(3), key=lambda idx: rgb[idx])
        scaled[brightest] = 1
    return f"{scaled[0]:02X}{scaled[1]:02X}{scaled[2]:02X}"


def load_palette(
    palette_path: str, default_primary: str, default_secondary: str
) -> tuple[str, str]:
    primary = normalize_hex(default_primary)
    secondary = normalize_hex(default_secondary)
    path = Path(palette_path)
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                if data.get("primary_hex"):
                    primary = normalize_hex(str(data["primary_hex"]))
                if data.get("secondary_hex"):
                    secondary = normalize_hex(str(data["secondary_hex"]))
        except (OSError, ValueError, json.JSONDecodeError) as exc:
            print(
                f"rgb-theme: failed to read {path}: {exc}; using defaults",
                file=sys.stderr,
            )
    return primary, secondary


def _parse_modes(modes_str: str) -> list[str]:
    modes: list[str] = []
    try:
        tokens = shlex.split(modes_str)
    except ValueError:
        tokens = modes_str.split()
    for token in tokens:
        cleaned = token.strip()
        if cleaned.startswith("[") and cleaned.endswith("]"):
            cleaned = cleaned[1:-1].strip()
            if (
                len(cleaned) >= 2
                and cleaned[0] == cleaned[-1]
                and cleaned[0] in ("'", '"')
            ):
                cleaned = cleaned[1:-1]
        if cleaned:
            modes.append(cleaned)
    return modes


def parse_openrgb_devices(output: str) -> list[dict[str, Any]]:
    devices: list[dict[str, Any]] = []
    current: dict[str, Any] | None = None
    header_re = re.compile(r"^(\d+):\s+(.+?)\s*$")

    for line in output.splitlines():
        header = header_re.match(line)
        if header:
            current = {
                "index": int(header.group(1)),
                "name": header.group(2),
                "type": "",
                "modes": [],
            }
            devices.append(current)
            continue

        if current is None:
            continue

        stripped = line.strip()
        if stripped.startswith("Type:"):
            current["type"] = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("Modes:"):
            current["modes"] = _parse_modes(stripped.split(":", 1)[1].strip())

    return devices


def pick_mode(dev: dict[str, Any]) -> tuple[str, int] | None:
    """Return (mode_name, color_count) for a detected OpenRGB controller."""
    by_lower = {m.lower(): m for m in dev["modes"]}

    # Corsair Vengeance RGB Pro DDR4's Custom mode leaves brightness=0 in
    # OpenRGB 1.1 and Direct mode does not stick reliably; hardware Color Shift
    # with two identical colors supports full brightness and auto-saves.
    if (
        dev["type"].lower() == "dram"
        and "static" not in by_lower
        and "color shift" in by_lower
    ):
        return by_lower["color shift"], 2

    for candidate in PREFERRED_MODES:
        found = by_lower.get(candidate.lower())
        if found is not None:
            return found, 1
    return None


def is_screen_locked(pgrep_bin: str) -> bool:
    result = subprocess.run(
        [pgrep_bin, "-x", "hyprlock"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        check=False,
    )
    return result.returncode == 0


def build_openrgb_args(
    devices: list[dict[str, Any]],
    primary: str,
    secondary: str,
    secondary_types: set[str],
    skip_substrings: list[str],
) -> list[str]:
    args: list[str] = []
    for dev in devices:
        name_lower = dev["name"].lower()
        if any(sub in name_lower for sub in skip_substrings):
            continue
        picked = pick_mode(dev)
        if picked is None:
            continue
        mode, color_count = picked
        color = (
            secondary if dev["type"].lower() in secondary_types else primary
        )
        color_arg = ",".join([color] * color_count)
        args.extend(
            [
                "-d",
                str(dev["index"]),
                "-m",
                mode,
                "-b",
                "100",
                "-c",
                color_arg,
            ]
        )
    return args


def _clean_env() -> dict[str, str]:
    env = os.environ.copy()
    env.pop("DISPLAY", None)
    env.pop("WAYLAND_DISPLAY", None)
    return env


def _acquire_lock() -> int | None:
    if not os.path.isdir(LOCK_DIR):
        return None
    try:
        fd = os.open(LOCK_DIR, os.O_RDONLY)
        fcntl.flock(fd, fcntl.LOCK_EX)
        return fd
    except OSError:
        return None


def _release_lock(fd: int | None) -> None:
    if fd is not None:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _prepare_workdir(openrgb_config_file: str | None) -> str:
    workdir = tempfile.mkdtemp(prefix="rgb-theme.")
    if openrgb_config_file and os.path.isfile(openrgb_config_file):
        shutil.copyfile(
            openrgb_config_file, os.path.join(workdir, "OpenRGB.json")
        )
    return workdir


def apply_all(cfg: dict[str, Any], action: str) -> int:
    openrgb_bin: str = cfg["openrgbBin"]
    openrgb_config_file: str | None = cfg.get("openrgbConfigFile")
    liquidctl_bin: str | None = cfg.get("liquidctlBin")
    pgrep_bin: str = cfg["pgrepBin"]
    dim_percent: int = int(cfg["dimPercent"])
    gamma: float = float(cfg.get("gamma", 2.2))
    sat_power: float = float(cfg.get("saturationPower", 0.45))
    secondary_types = {t.lower() for t in cfg.get("secondaryTypes", [])}
    liquidctl_devices: list[dict[str, Any]] = cfg.get("liquidctlDevices", [])

    lock_fd = _acquire_lock()
    try:
        effective = action
        if effective == "sync":
            effective = "dim" if is_screen_locked(pgrep_bin) else "apply"

        raw_primary, raw_secondary = load_palette(
            cfg["paletteFile"],
            cfg["defaultPrimaryHex"],
            cfg["defaultSecondaryHex"],
        )
        primary = srgb_to_led(raw_primary, gamma=gamma, sat_power=sat_power)
        secondary = srgb_to_led(
            raw_secondary, gamma=gamma, sat_power=sat_power
        )

        if effective == "dim":
            primary = scale_hex(primary, dim_percent)
            secondary = scale_hex(secondary, dim_percent)
        elif effective == "off":
            primary = "000000"
            secondary = "000000"

        env = _clean_env()
        rc = 0

        # Run OpenRGB first in an ephemeral config dir so no root-owned files
        # ever land in $HOME, and skip devices owned by liquidctl.
        workdir = _prepare_workdir(openrgb_config_file)
        try:
            probe = subprocess.run(
                [
                    openrgb_bin,
                    "--config",
                    workdir,
                    "--noautoconnect",
                    "--list-detailed",
                ],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            devices = parse_openrgb_devices(probe.stdout)

            if action == "status":
                dim_p = scale_hex(primary, dim_percent)
                dim_s = scale_hex(secondary, dim_percent)
                print(
                    f"Palette:   primary=#{raw_primary} "
                    f"secondary=#{raw_secondary}"
                )
                print(f"LED color: primary=#{primary} secondary=#{secondary}")
                print(
                    f"Dim ({dim_percent}%): primary=#{dim_p} secondary=#{dim_s}"
                )
                print(f"Locked:    {is_screen_locked(pgrep_bin)}")
                print("OpenRGB devices:")
                for dev in devices:
                    picked = pick_mode(dev)
                    mode_desc = picked[0] if picked else "none"
                    print(
                        f"  [{dev['index']}] {dev['name']} "
                        f"(type={dev['type'] or '?'}, mode={mode_desc})"
                    )
                if liquidctl_devices:
                    print("liquidctl devices:")
                    for ldev in liquidctl_devices:
                        print(
                            f"  {ldev['match']} "
                            f"(channel={ldev['channel']}, role={ldev['role']})"
                        )
                return 0

            skip_substrings = [
                d["openrgbSkip"].lower()
                for d in liquidctl_devices
                if liquidctl_bin and d.get("openrgbSkip")
            ]
            openrgb_args = build_openrgb_args(
                devices, primary, secondary, secondary_types, skip_substrings
            )
            if openrgb_args:
                res = subprocess.run(
                    [
                        openrgb_bin,
                        "--config",
                        workdir,
                        "--noautoconnect",
                        *openrgb_args,
                    ],
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if res.returncode != 0:
                    print(
                        f"rgb-theme: openrgb failed ({res.returncode}): "
                        f"{res.stderr.strip() or res.stdout.strip()}",
                        file=sys.stderr,
                    )
                    rc = 1
        finally:
            shutil.rmtree(workdir, ignore_errors=True)

        # Run liquidctl after OpenRGB so hardware-fixed Corsair lighting is
        # always the final state and never contends over USB.
        if liquidctl_bin:
            for ldev in liquidctl_devices:
                color = (
                    secondary
                    if ldev.get("role", "primary").lower() == "secondary"
                    else primary
                )
                if ldev.get("clearFirst"):
                    subprocess.run(
                        [
                            liquidctl_bin,
                            "--match",
                            ldev["match"],
                            "set",
                            ldev["channel"],
                            "color",
                            "clear",
                        ],
                        env=env,
                        capture_output=True,
                        text=True,
                        check=False,
                    )
                cmd = [
                    liquidctl_bin,
                    "--match",
                    ldev["match"],
                    "set",
                    ldev["channel"],
                    "color",
                    "fixed",
                    color.lower(),
                ]
                res = subprocess.run(
                    cmd,
                    env=env,
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if res.returncode != 0:
                    print(
                        f"rgb-theme: liquidctl ({ldev['match']}) failed "
                        f"({res.returncode}): "
                        f"{res.stderr.strip() or res.stdout.strip()}",
                        file=sys.stderr,
                    )
                    rc = 1

        return rc
    finally:
        _release_lock(lock_fd)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Apply active desktop theme colors to RGB hardware."
    )
    parser.add_argument(
        "action",
        nargs="?",
        default="sync",
        choices=("apply", "dim", "sync", "off", "status"),
        help="Action to perform (default: sync).",
    )
    parser.add_argument(
        "--config-json",
        default=os.environ.get("RGB_THEME_CONFIG", ""),
        help="Path to generated JSON configuration.",
    )
    args = parser.parse_args()

    if not args.config_json:
        print(
            "rgb-theme: missing --config-json / RGB_THEME_CONFIG",
            file=sys.stderr,
        )
        return 2

    cfg = json.loads(Path(args.config_json).read_text(encoding="utf-8"))
    return apply_all(cfg, args.action)


if __name__ == "__main__":
    sys.exit(main())
