"""Daemonless one-shot RGB theme synchronizer and interactive calibrator."""

from __future__ import annotations

import argparse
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

import color_math

LOCK_DIR = "/run/rgb-theme"
PREFERRED_MODES = ("Static", "Direct", "Custom")


def load_palette(
    palette_path: str, default_primary: str, default_secondary: str
) -> tuple[str, str]:
    primary = color_math.normalize_hex(default_primary)
    secondary = color_math.normalize_hex(default_secondary)
    path = Path(palette_path)
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                if data.get("primary_hex"):
                    primary = color_math.normalize_hex(
                        str(data["primary_hex"])
                    )
                if data.get("secondary_hex"):
                    secondary = color_math.normalize_hex(
                        str(data["secondary_hex"])
                    )
        except (OSError, ValueError, json.JSONDecodeError) as exc:
            print(
                f"rgb-theme: failed to read {path}: {exc}; using defaults",
                file=sys.stderr,
            )
    return primary, secondary


def load_calibration(path: str | None) -> dict[str, Any]:
    if not path:
        return {"theme_preprocess": {}, "devices": {}}
    p = Path(path)
    if not p.is_file():
        return {"theme_preprocess": {}, "devices": {}}
    data = json.loads(p.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        return {"theme_preprocess": {}, "devices": {}}
    return {
        "theme_preprocess": data.get("theme_preprocess", {}),
        "devices": data.get("devices", {}),
    }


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
    # OpenRGB 1.1; hardware Color Shift with two identical colors supports full
    # brightness and auto-saves without a daemon.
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


def _prepare_workdir(
    openrgb_config_file: str | None,
    only_detectors: list[str] | None = None,
) -> str:
    workdir = tempfile.mkdtemp(prefix="rgb-theme.")
    if openrgb_config_file and os.path.isfile(openrgb_config_file):
        if only_detectors:
            data = json.loads(
                Path(openrgb_config_file).read_text(encoding="utf-8")
            )
            det = data.get("Detectors", {}).get("detectors", {})
            keep = set(only_detectors)
            filtered = {k: (k in keep) for k in det}
            for k in keep:
                filtered[k] = True
            data["Detectors"] = {"detectors": filtered}
            Path(workdir, "OpenRGB.json").write_text(
                json.dumps(data), encoding="utf-8"
            )
        else:
            shutil.copyfile(
                openrgb_config_file, os.path.join(workdir, "OpenRGB.json")
            )
    return workdir


def _device_spec_by_id(cfg: dict[str, Any]) -> dict[str, dict[str, Any]]:
    specs: dict[str, dict[str, Any]] = {}
    for d in cfg.get("openrgbDevices", []):
        specs[d["id"]] = {"backend": "openrgb", **d}
    for d in cfg.get("liquidctlDevices", []):
        specs[d["id"]] = {"backend": "liquidctl", **d}
    return specs


def _match_openrgb_spec(
    dev_name: str, openrgb_specs: list[dict[str, Any]]
) -> dict[str, Any] | None:
    lower = dev_name.lower()
    for spec in openrgb_specs:
        if spec["match"].lower() in lower:
            return spec
    return None


def _apply_liquidctl_device(
    liquidctl_bin: str,
    spec: dict[str, Any],
    rgb: tuple[int, int, int],
    env: dict[str, str],
) -> int:
    hex_str = color_math.rgb_bytes_to_hex(rgb).lower()
    if spec.get("clearFirst"):
        subprocess.run(
            [
                liquidctl_bin,
                "--match",
                spec["match"],
                "set",
                spec["channel"],
                "color",
                "clear",
            ],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
    res = subprocess.run(
        [
            liquidctl_bin,
            "--match",
            spec["match"],
            "set",
            spec["channel"],
            "color",
            "fixed",
            hex_str,
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if res.returncode != 0:
        print(
            f"rgb-theme: liquidctl ({spec['match']}) failed "
            f"({res.returncode}): "
            f"{res.stderr.strip() or res.stdout.strip()}",
            file=sys.stderr,
        )
        return 1
    return 0


def _emit_device_colors(
    cfg: dict[str, Any],
    device_colors: dict[str, tuple[int, int, int]],
    *,
    only_detectors: list[str] | None = None,
    print_emitted: bool = False,
) -> int:
    """Write explicit per-device RGB byte tuples to OpenRGB + liquidctl."""
    openrgb_bin: str = cfg["openrgbBin"]
    openrgb_config_file: str | None = cfg.get("openrgbConfigFile")
    liquidctl_bin: str | None = cfg.get("liquidctlBin")
    openrgb_specs: list[dict[str, Any]] = cfg.get("openrgbDevices", [])
    liquidctl_specs: list[dict[str, Any]] = cfg.get("liquidctlDevices", [])

    env = _clean_env()
    rc = 0

    openrgb_targets = {
        s["id"]: s for s in openrgb_specs if s["id"] in device_colors
    }
    liquidctl_targets = [
        s for s in liquidctl_specs if s["id"] in device_colors
    ]

    if openrgb_targets:
        workdir = _prepare_workdir(
            openrgb_config_file, only_detectors=only_detectors
        )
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
            detected = parse_openrgb_devices(probe.stdout)
            skip_substrings = [
                d["openrgbSkip"].lower()
                for d in liquidctl_specs
                if liquidctl_bin and d.get("openrgbSkip")
            ]

            args: list[str] = []
            seen_ids: set[str] = set()
            for dev in detected:
                name_lower = dev["name"].lower()
                if any(sub in name_lower for sub in skip_substrings):
                    continue
                spec = _match_openrgb_spec(dev["name"], openrgb_specs)
                if spec is None or spec["id"] not in openrgb_targets:
                    continue
                picked = pick_mode(dev)
                if picked is None:
                    continue
                mode, color_count = picked
                rgb = device_colors[spec["id"]]
                hex_str = color_math.rgb_bytes_to_hex(rgb)
                color_arg = ",".join([hex_str] * color_count)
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
                seen_ids.add(spec["id"])

            if args:
                res = subprocess.run(
                    [
                        openrgb_bin,
                        "--config",
                        workdir,
                        "--noautoconnect",
                        *args,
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

            if print_emitted:
                for spec in openrgb_specs:
                    if spec["id"] in seen_ids:
                        rgb = device_colors[spec["id"]]
                        print(f"{spec['id']}: [{rgb[0]}, {rgb[1]}, {rgb[2]}]")
        finally:
            shutil.rmtree(workdir, ignore_errors=True)

    if liquidctl_bin and liquidctl_targets:
        for spec in liquidctl_targets:
            rgb = device_colors[spec["id"]]
            lrc = _apply_liquidctl_device(liquidctl_bin, spec, rgb, env)
            if lrc != 0:
                rc = 1
            elif print_emitted:
                print(f"{spec['id']}: [{rgb[0]}, {rgb[1]}, {rgb[2]}]")

    return rc


def run_theme_action(
    cfg: dict[str, Any], cal: dict[str, Any], action: str
) -> int:
    pgrep_bin: str = cfg["pgrepBin"]
    dim_percent: int = int(cfg["dimPercent"])
    specs = _device_spec_by_id(cfg)
    cal_devices: dict[str, Any] = cal.get("devices", {})
    tp: dict[str, Any] = cal.get("theme_preprocess", {})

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

        scale_linear = 1.0
        if effective == "dim":
            scale_linear = max(0.0, min(1.0, dim_percent / 100.0))
        elif effective == "off":
            scale_linear = 0.0

        def compute_for_all(scale: float) -> dict[str, tuple[int, int, int]]:
            result: dict[str, tuple[int, int, int]] = {}
            for dev_id, spec in specs.items():
                role = spec.get("role", "primary").lower()
                hex_c = raw_secondary if role == "secondary" else raw_primary
                result[dev_id] = color_math.transform_hex_for_device(
                    hex_c,
                    cal_devices.get(dev_id, {}),
                    theme_preprocess=tp,
                    boost=(scale > 0.0),
                    scale_linear=scale,
                )
            return result

        if action == "status":
            full = compute_for_all(1.0)
            dimmed = compute_for_all(dim_percent / 100.0)
            print(
                f"Palette: primary=#{raw_primary} secondary=#{raw_secondary}"
            )
            print(
                f"Preprocess: L_min={tp.get('L_min', color_math.DEFAULT_L_MIN)}"
                f" C_min={tp.get('C_min', color_math.DEFAULT_C_MIN)}"
            )
            print(f"Locked:  {is_screen_locked(pgrep_bin)}")
            print("Devices:")
            for dev_id, spec in specs.items():
                f_rgb = full[dev_id]
                d_rgb = dimmed[dev_id]
                print(
                    f"  {dev_id:10s} ({spec['backend']}, role={spec['role']}): "
                    f"full={list(f_rgb)} dim={list(d_rgb)}"
                )
            return 0

        device_colors = compute_for_all(scale_linear)
        return _emit_device_colors(cfg, device_colors)
    finally:
        _release_lock(lock_fd)


def run_calibrate_raw(
    cfg: dict[str, Any], target: str, r: int, g: int, b: int
) -> int:
    for name, val in (("R", r), ("G", g), ("B", b)):
        if not (0 <= val <= 255):
            print(
                f"rgb-theme: {name} must be in 0..255 (got {val})",
                file=sys.stderr,
            )
            return 2

    specs = _device_spec_by_id(cfg)
    if target == "all":
        target_ids = list(specs.keys())
        only_detectors = None
    else:
        if target not in specs:
            valid = ", ".join(sorted(specs.keys()))
            print(
                f"rgb-theme: unknown device {target!r} (valid: {valid}, all)",
                file=sys.stderr,
            )
            return 2
        target_ids = [target]
        det = specs[target].get("detector")
        only_detectors = [det] if det else None

    device_colors = {dev_id: (r, g, b) for dev_id in target_ids}

    lock_fd = _acquire_lock()
    try:
        return _emit_device_colors(
            cfg,
            device_colors,
            only_detectors=only_detectors,
            print_emitted=True,
        )
    finally:
        _release_lock(lock_fd)


def run_calibrate_preview(
    cfg: dict[str, Any],
    cal: dict[str, Any],
    hex_color: str,
    *,
    no_boost: bool,
    target: str = "all",
) -> int:
    clean = color_math.normalize_hex(hex_color)
    specs = _device_spec_by_id(cfg)
    cal_devices: dict[str, Any] = cal.get("devices", {})
    tp: dict[str, Any] = cal.get("theme_preprocess", {})

    if target == "all":
        target_ids = list(specs.keys())
        only_detectors = None
    else:
        if target not in specs:
            valid = ", ".join(sorted(specs.keys()))
            print(
                f"rgb-theme: unknown device {target!r} (valid: {valid}, all)",
                file=sys.stderr,
            )
            return 2
        target_ids = [target]
        det = specs[target].get("detector")
        only_detectors = [det] if det else None

    device_colors: dict[str, tuple[int, int, int]] = {}
    for dev_id in target_ids:
        device_colors[dev_id] = color_math.transform_hex_for_device(
            clean,
            cal_devices.get(dev_id, {}),
            theme_preprocess=tp,
            boost=not no_boost,
            scale_linear=1.0,
        )

    lock_fd = _acquire_lock()
    try:
        return _emit_device_colors(
            cfg,
            device_colors,
            only_detectors=only_detectors,
            print_emitted=True,
        )
    finally:
        _release_lock(lock_fd)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Apply active theme colors and calibrate RGB peripherals."
    )
    parser.add_argument(
        "--config-json",
        default=os.environ.get("RGB_THEME_CONFIG", ""),
        help="Path to generated NixOS JSON configuration.",
    )
    parser.add_argument(
        "--calibration",
        default=None,
        help="Override path to per-device calibration JSON file.",
    )

    sub = parser.add_subparsers(dest="command")
    for cmd in ("apply", "dim", "sync", "off", "status"):
        sub.add_parser(cmd)

    cal_parser = sub.add_parser(
        "calibrate", help="Live RGB hardware calibration commands."
    )
    cal_sub = cal_parser.add_subparsers(dest="cal_command", required=True)

    raw_p = cal_sub.add_parser(
        "raw", help="Write literal R G B bytes directly to hardware."
    )
    raw_p.add_argument("device", help="Device ID or 'all'.")
    raw_p.add_argument("r", type=int)
    raw_p.add_argument("g", type=int)
    raw_p.add_argument("b", type=int)

    prev_p = cal_sub.add_parser(
        "preview", help="Run calibration pipeline on a hex color and emit."
    )
    prev_p.add_argument("hex_color", help="Target hex color (e.g. #ffffff).")
    prev_p.add_argument(
        "--no-boost",
        action="store_true",
        help="Skip Stage 0 theme aesthetic boost.",
    )
    prev_p.add_argument(
        "--device",
        default="all",
        help="Device ID or 'all' (default: all).",
    )
    prev_p.add_argument(
        "--calibration",
        dest="sub_calibration",
        default=None,
        help="Override path to per-device calibration JSON file.",
    )

    args = parser.parse_args()
    if not args.config_json:
        print(
            "rgb-theme: missing --config-json / RGB_THEME_CONFIG",
            file=sys.stderr,
        )
        return 2

    cfg = json.loads(Path(args.config_json).read_text(encoding="utf-8"))
    cal_path = (
        getattr(args, "sub_calibration", None)
        or args.calibration
        or cfg.get("calibrationFile")
    )
    cal = load_calibration(cal_path)

    command = args.command or "sync"
    if command == "calibrate":
        if args.cal_command == "raw":
            return run_calibrate_raw(cfg, args.device, args.r, args.g, args.b)
        if args.cal_command == "preview":
            return run_calibrate_preview(
                cfg,
                cal,
                args.hex_color,
                no_boost=args.no_boost,
                target=args.device,
            )
        return 2

    return run_theme_action(cfg, cal, command)


if __name__ == "__main__":
    sys.exit(main())
