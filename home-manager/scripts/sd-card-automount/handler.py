import argparse
from collections import deque
import errno
import fnmatch
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import traceback
from typing import Dict, List, Optional, Set, Tuple


EXCLUDED_MEDIA_MIMES: Set[str] = {
    "image/x-icon",
    "image/vnd.microsoft.icon",
    "image/svg+xml",
}

SKIP_DIR_NAMES: Set[str] = {
    "system volume information",
    "$recycle.bin",
}

FATAL_WALK_ERRNOS: Set[int] = {
    errno.EIO,
    errno.ENODEV,
    errno.ESTALE,
    errno.ENXIO,
}

HEX_ESCAPE_RE = re.compile(r"\\x([0-9a-fA-F]{2})")
MOUNTED_AT_RE = re.compile(r"Mounted\s+\S+\s+at\s+(.+?)\.?\s*$")


class SdAutomountError(Exception):
    """Error surfaced to the user via a critical panic notification."""


def _bin(env_name: str, default: str) -> str:
    val = os.environ.get(env_name, "").strip()
    return val or default


def load_config() -> Dict[str, object]:
    return {
        "udevadm": _bin("SD_AUTOMOUNT_UDEVADM", "udevadm"),
        "udisksctl": _bin("SD_AUTOMOUNT_UDISKSCTL", "udisksctl"),
        "systemctl": _bin("SD_AUTOMOUNT_SYSTEMCTL", "systemctl"),
        "systemd_run": _bin("SD_AUTOMOUNT_SYSTEMD_RUN", "systemd-run"),
        "hyprctl": _bin("SD_AUTOMOUNT_HYPRCTL", "hyprctl"),
        "notify": _bin("SD_AUTOMOUNT_NOTIFY", "nixos-notify"),
        "ghostty": _bin("SD_AUTOMOUNT_GHOSTTY", "ghostty"),
        "yazi": _bin("SD_AUTOMOUNT_YAZI", "yazi"),
        "file_bin": _bin("SD_AUTOMOUNT_FILE", "file"),
        "mime_globs2": _bin("SD_AUTOMOUNT_MIME_GLOBS2", "/run/current-system/sw/share/mime/globs2"),
        "icon_normal": _bin("SD_AUTOMOUNT_ICON_NORMAL", "nix-mascot-with-packages"),
        "icon_panicked": _bin("SD_AUTOMOUNT_ICON_PANICKED", "nix-mascot-panicked"),
        "max_walk_depth": int(os.environ.get("SD_AUTOMOUNT_MAX_WALK_DEPTH", "16")),
        "mount_timeout": float(os.environ.get("SD_AUTOMOUNT_MOUNT_TIMEOUT", "15")),
        "no_fs_grace": float(os.environ.get("SD_AUTOMOUNT_NO_FS_GRACE", "3.0")),
    }


def decode_udev_escaped(value: str) -> str:
    """Decode udev's \\xHH hex-escaped strings (e.g. NIKON\\x20Z\\x20F)."""
    raw = bytearray()
    pos = 0
    for match in HEX_ESCAPE_RE.finditer(value):
        raw.extend(value[pos:match.start()].encode("utf-8", errors="surrogateescape"))
        raw.append(int(match.group(1), 16))
        pos = match.end()
    raw.extend(value[pos:].encode("utf-8", errors="surrogateescape"))
    return raw.decode("utf-8", errors="replace")


def is_media_mime(mime_type: Optional[str]) -> bool:
    if not mime_type:
        return False
    normalized = mime_type.strip().lower().split(";", 1)[0].strip()
    if normalized in EXCLUDED_MEDIA_MIMES:
        return False
    return normalized.startswith("image/") or normalized.startswith("video/")


class MimeClassifier:
    """Classifies files as image/video using freedesktop shared-mime-info globs2 + file fallback."""

    def __init__(self, globs2_path: str, file_bin: str = "file") -> None:
        self.file_bin = file_bin
        self.media_exts: Set[str] = set()
        self.known_exts: Set[str] = set()
        self.media_globs: List[str] = []
        self.known_globs: List[str] = []
        self._load_globs2(globs2_path)

    def _load_globs2(self, globs2_path: str) -> None:
        path = Path(globs2_path)
        if not path.is_file():
            return
        with path.open("r", encoding="utf-8", errors="replace") as handle:
            for raw_line in handle:
                line = raw_line.strip()
                if not line or line.startswith("#"):
                    continue
                parts = line.split(":")
                if len(parts) < 3:
                    continue
                mime_type = parts[1].strip().lower()
                pattern = parts[2].strip().lower()
                if not pattern:
                    continue
                media = is_media_mime(mime_type)
                if pattern.startswith("*.") and not any(ch in pattern[2:] for ch in "*?[]"):
                    ext = pattern[1:]  # includes leading dot, e.g. ".nef"
                    self.known_exts.add(ext)
                    if media:
                        self.media_exts.add(ext)
                else:
                    self.known_globs.append(pattern)
                    if media:
                        self.media_globs.append(pattern)

    def classify_by_name(self, filename: str) -> Optional[bool]:
        """Return True (media), False (known non-media), or None (unknown, needs magic sniff)."""
        lower = filename.lower()
        dot = lower.rfind(".")
        if dot > 0:
            ext = lower[dot:]
            if ext in self.media_exts:
                return True
            if ext in self.known_exts:
                return False
        for pattern in self.media_globs:
            if fnmatch.fnmatchcase(lower, pattern):
                return True
        for pattern in self.known_globs:
            if fnmatch.fnmatchcase(lower, pattern):
                return False
        return None

    def sniff_mime(self, path: Path) -> Optional[str]:
        try:
            proc = subprocess.run(
                [self.file_bin, "--brief", "--mime-type", "--", str(path)],
                capture_output=True,
                text=True,
                timeout=5,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            return None
        if proc.returncode != 0:
            return None
        return proc.stdout.strip().splitlines()[0] if proc.stdout.strip() else None

    def is_media_file(self, path: Path) -> bool:
        by_name = self.classify_by_name(path.name)
        if by_name is not None:
            return by_name
        return is_media_mime(self.sniff_mime(path))


def find_first_media_dir(
    mount_point: Path,
    classifier: MimeClassifier,
    max_depth: int = 16,
) -> Optional[Path]:
    """Breadth-first walk returning the first directory containing at least one image/video."""
    queue: deque[Tuple[Path, int]] = deque([(mount_point, 0)])

    while queue:
        current, depth = queue.popleft()
        try:
            entries = list(os.scandir(current))
        except OSError as exc:
            if current == mount_point or exc.errno in FATAL_WALK_ERRNOS:
                raise SdAutomountError(f"Failed reading {current}: {exc.strerror or exc}") from exc
            continue

        entries.sort(key=lambda e: (e.name.lower(), e.name))
        subdirs: List[Path] = []

        for entry in entries:
            name = entry.name
            if name.startswith("."):
                continue
            try:
                if entry.is_symlink():
                    continue
                if entry.is_dir(follow_symlinks=False):
                    if name.lower() not in SKIP_DIR_NAMES:
                        subdirs.append(Path(entry.path))
                    continue
                if not entry.is_file(follow_symlinks=False):
                    continue
                if entry.stat(follow_symlinks=False).st_size <= 0:
                    continue
            except OSError as exc:
                if exc.errno in FATAL_WALK_ERRNOS:
                    raise SdAutomountError(f"I/O error accessing {entry.path}: {exc.strerror or exc}") from exc
                continue

            if classifier.is_media_file(Path(entry.path)):
                return current

        if depth < max_depth:
            for subdir in subdirs:
                queue.append((subdir, depth + 1))

    return None


def resolve_parent_disk(kname: str, sys_block_root: Path = Path("/sys/class/block")) -> str:
    sys_entry = sys_block_root / kname
    part_marker = sys_entry / "partition"
    if part_marker.exists():
        try:
            parent_name = sys_entry.resolve().parent.name
            if parent_name and parent_name != "block":
                return parent_name
        except OSError:
            pass
    # Fallback name parsing when sysfs is unavailable
    mmc_match = re.match(r"^((?:mmcblk|nvme\d+n)\d+)p\d+$", kname)
    if mmc_match:
        return mmc_match.group(1)
    sd_match = re.match(r"^((?:sd|vd|hd)[a-z]+)\d+$", kname)
    if sd_match:
        return sd_match.group(1)
    return kname


def query_udev_properties(udevadm_bin: str, dev_path: str) -> Dict[str, str]:
    try:
        proc = subprocess.run(
            [udevadm_bin, "info", "--query=property", f"--name={dev_path}"],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return {}
    if proc.returncode != 0:
        return {}
    props: Dict[str, str] = {}
    for line in proc.stdout.splitlines():
        if "=" in line:
            key, val = line.split("=", 1)
            props[key.strip()] = val.strip()
    return props


def is_sd_tagged(props: Dict[str, str]) -> bool:
    if props.get("ID_DRIVE_FLASH_SD") == "1":
        return True
    for key, val in props.items():
        if key.startswith("ID_DRIVE_MEDIA_FLASH_SD") and val == "1":
            return True
    return False


def parse_udisks_info(text: str) -> Dict[str, object]:
    """Parse key fields from `udisksctl info -b <dev>` output."""
    info: Dict[str, object] = {
        "hint_system": False,
        "hint_ignore": False,
        "id_label": "",
        "mount_points": [],
    }
    in_mount_points = False
    mount_points: List[str] = []

    for line in text.splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        if in_mount_points:
            # Continuation lines of MountPoints are indented further and contain no ':' key
            if line.startswith(" " * 20) and not re.match(r"^\s+[A-Za-z0-9]+:\s*", line):
                mount_points.append(stripped)
                continue
            in_mount_points = False

        if stripped.startswith("HintSystem:"):
            info["hint_system"] = stripped.split(":", 1)[1].strip().lower() == "true"
        elif stripped.startswith("HintIgnore:"):
            info["hint_ignore"] = stripped.split(":", 1)[1].strip().lower() == "true"
        elif stripped.startswith("IdLabel:"):
            info["id_label"] = stripped.split(":", 1)[1].strip()
        elif stripped.startswith("MountPoints:"):
            val = stripped.split(":", 1)[1].strip()
            if val:
                mount_points.append(val)
            in_mount_points = True

    info["mount_points"] = mount_points
    return info


def query_udisks_info(udisksctl_bin: str, dev_path: str) -> Dict[str, object]:
    try:
        proc = subprocess.run(
            [udisksctl_bin, "info", "-b", dev_path],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return {"hint_system": False, "hint_ignore": False, "id_label": "", "mount_points": []}
    if proc.returncode != 0:
        return {"hint_system": False, "hint_ignore": False, "id_label": "", "mount_points": []}
    return parse_udisks_info(proc.stdout)


def query_graphical_session(systemctl_bin: str) -> Tuple[bool, Optional[int]]:
    """Return (is_active, active_enter_monotonic_usec) for graphical-session.target."""
    try:
        proc = subprocess.run(
            [
                systemctl_bin,
                "--user",
                "show",
                "graphical-session.target",
                "-p",
                "ActiveState",
                "-p",
                "ActiveEnterTimestampMonotonic",
                "--value",
            ],
            capture_output=True,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False, None
    if proc.returncode != 0:
        return False, None
    lines = [line.strip() for line in proc.stdout.splitlines()]
    if not lines:
        return False, None
    active = lines[0] == "active"
    ts_usec: Optional[int] = None
    if len(lines) >= 2 and lines[1].isdigit():
        ts_usec = int(lines[1])
    return active, ts_usec


def device_predates_session(props: Dict[str, str], session_enter_usec: Optional[int]) -> bool:
    if session_enter_usec is None or session_enter_usec <= 0:
        return False
    usec_str = props.get("USEC_INITIALIZED", "")
    if not usec_str.isdigit():
        return False
    return int(usec_str) < session_enter_usec


def state_dir() -> Path:
    base = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / "sd-card-automount"
    base.mkdir(parents=True, exist_ok=True, mode=0o700)
    return base


def read_stamp(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8").strip()
    except OSError:
        return ""


def write_stamp(path: Path, token: str) -> None:
    try:
        path.write_text(token + "\n", encoding="utf-8")
    except OSError:
        pass


def claim_stamp(path: Path, token: str) -> bool:
    """Atomically claim `token` for `path`; returns True if newly claimed, False if already set."""
    if read_stamp(path) == token:
        return False
    tmp = path.with_name(f"{path.name}.{os.getpid()}.tmp")
    try:
        tmp.write_text(token + "\n", encoding="utf-8")
        # Use a simple lockfile next to the stamp to avoid races between simultaneous partitions
        lock_path = path.with_suffix(path.suffix + ".lock")
        fd = None
        for _ in range(20):
            try:
                fd = os.open(str(lock_path), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
                break
            except FileExistsError:
                time.sleep(0.02)
        try:
            if read_stamp(path) == token:
                return False
            os.replace(tmp, path)
            return True
        finally:
            if fd is not None:
                os.close(fd)
                try:
                    lock_path.unlink()
                except OSError:
                    pass
    except OSError:
        return True
    finally:
        if tmp.exists():
            try:
                tmp.unlink()
            except OSError:
                pass


def send_notify(
    cfg: Dict[str, object],
    disk_name: str,
    title: str,
    body: str,
    *,
    urgency: str = "normal",
    expire_ms: Optional[int] = 4000,
    transient: bool = True,
    panicked: bool = False,
) -> None:
    icon = str(cfg["icon_panicked"] if panicked else cfg["icon_normal"])
    cmd = [
        str(cfg["notify"]),
        "-u",
        urgency,
        "-n",
        icon,
        "-h",
        f"string:synchronous:sd-automount-{disk_name}",
    ]
    if transient:
        cmd.append("-e")
    if expire_ms is not None:
        cmd.extend(["-t", str(expire_ms)])
    cmd.extend([title, body])
    try:
        subprocess.run(cmd, check=False, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        pass


def send_panic(cfg: Dict[str, object], disk_name: str, message: str) -> None:
    print(f"sd-card-automount panic ({disk_name}): {message}", file=sys.stderr)
    send_notify(
        cfg,
        disk_name,
        "SD Card Error",
        message,
        urgency="critical",
        expire_ms=0,
        transient=False,
        panicked=True,
    )


def friendly_label(props: Dict[str, str], udisks_info: Dict[str, object], kname: str) -> str:
    udisks_label = str(udisks_info.get("id_label") or "").strip()
    if udisks_label:
        return udisks_label
    label_enc = props.get("ID_FS_LABEL_ENC", "").strip()
    if label_enc:
        return decode_udev_escaped(label_enc)
    label = props.get("ID_FS_LABEL", "").strip()
    if label:
        return label
    model = props.get("ID_MODEL", "").strip() or props.get("ID_NAME", "").strip()
    if model:
        return model.replace("_", " ")
    return kname


def mount_device(cfg: Dict[str, object], dev_path: str, udisks_info: Dict[str, object]) -> Path:
    existing = udisks_info.get("mount_points") or []
    if existing:
        mp = Path(str(existing[0]))
        if mp.is_dir():
            return mp

    udisksctl = str(cfg["udisksctl"])
    timeout = float(cfg["mount_timeout"])
    try:
        proc = subprocess.run(
            [udisksctl, "mount", "--no-user-interaction", "-b", dev_path],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired as exc:
        raise SdAutomountError(f"Timed out mounting {dev_path} after {int(timeout)}s.") from exc
    except OSError as exc:
        raise SdAutomountError(f"Failed to invoke udisksctl for {dev_path}: {exc}") from exc

    if proc.returncode != 0:
        # Handle race where another process mounted it simultaneously
        refreshed = query_udisks_info(udisksctl, dev_path)
        refreshed_mps = refreshed.get("mount_points") or []
        if refreshed_mps and Path(str(refreshed_mps[0])).is_dir():
            return Path(str(refreshed_mps[0]))
        err_text = (proc.stderr or proc.stdout or f"exit code {proc.returncode}").strip()
        first_line = err_text.splitlines()[0] if err_text else f"exit code {proc.returncode}"
        raise SdAutomountError(f"Failed to mount {dev_path}: {first_line}")

    refreshed = query_udisks_info(udisksctl, dev_path)
    refreshed_mps = refreshed.get("mount_points") or []
    if refreshed_mps:
        mp = Path(str(refreshed_mps[0]))
        if mp.is_dir():
            return mp

    match = MOUNTED_AT_RE.search(proc.stdout or "")
    if match:
        mp = Path(match.group(1).strip())
        if mp.is_dir():
            return mp

    raise SdAutomountError(f"Mounted {dev_path}, but could not determine its mount point.")


def resolve_hyprland_env(hyprctl_bin: str) -> Tuple[str, str]:
    sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE", "")
    wl = os.environ.get("WAYLAND_DISPLAY", "")
    try:
        proc = subprocess.run(
            [hyprctl_bin, "instances", "-j"],
            capture_output=True,
            text=True,
            timeout=3,
            check=False,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            instances = json.loads(proc.stdout)
            if isinstance(instances, list) and instances:
                chosen = None
                for inst in instances:
                    if sig and inst.get("instance") == sig:
                        chosen = inst
                        break
                if chosen is None and wl:
                    for inst in instances:
                        if inst.get("wl_socket") == wl:
                            chosen = inst
                            break
                if chosen is None:
                    chosen = instances[0]
                sig = chosen.get("instance") or sig
                wl = chosen.get("wl_socket") or wl
    except (OSError, subprocess.TimeoutExpired, ValueError):
        pass
    return wl or "wayland-1", sig


def open_in_floating_yazi(cfg: Dict[str, object], kname: str, target_dir: Path) -> None:
    wl_display, hypr_sig = resolve_hyprland_env(str(cfg["hyprctl"]))
    unit_name = f"sd-card-yazi-{kname}-{int(time.time() * 1000)}"
    unmount_unit = f"sd-card-automount-unmount@{kname}.service"
    # OnSuccess / OnFailure fire only after systemd kills and reaps every
    # remaining child process in Ghostty/Yazi's cgroup (e.g. RAW previewers),
    # so the mount point is no longer busy when --unmount runs.
    cmd = [
        str(cfg["systemd_run"]),
        "--user",
        "--quiet",
        "--collect",
        "--no-block",
        f"--unit={unit_name}",
        "--property=PartOf=graphical-session.target",
        f"--property=OnSuccess={unmount_unit}",
        f"--property=OnFailure={unmount_unit}",
        f"--setenv=WAYLAND_DISPLAY={wl_display}",
    ]
    if hypr_sig:
        cmd.append(f"--setenv=HYPRLAND_INSTANCE_SIGNATURE={hypr_sig}")
    cmd.extend([
        "--",
        str(cfg["ghostty"]),
        "--gtk-single-instance=false",
        "--class=ghostty.yazi",
        "-e",
        str(cfg["yazi"]),
        "--",
        str(target_dir),
    ])
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=10, check=False)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise SdAutomountError(f"Failed to launch Yazi for {target_dir}: {exc}") from exc
    if proc.returncode != 0:
        err = (proc.stderr or proc.stdout or f"exit code {proc.returncode}").strip()
        raise SdAutomountError(f"Failed to launch Yazi for {target_dir}: {err}")


def unmount_device(
    cfg: Dict[str, object],
    dev_path: str,
    label: str,
    *,
    retries: int = 5,
    retry_delay: float = 0.5,
) -> bool:
    """Unmount dev_path if still mounted. Returns True if unmounted, False if already unmounted/gone."""
    if not Path(dev_path).exists():
        return False

    udisksctl = str(cfg["udisksctl"])
    info = query_udisks_info(udisksctl, dev_path)
    if not (info.get("mount_points") or []):
        return False

    timeout = float(cfg["mount_timeout"])
    last_err = ""
    for attempt in range(max(1, retries)):
        try:
            proc = subprocess.run(
                [udisksctl, "unmount", "--no-user-interaction", "-b", dev_path],
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        except subprocess.TimeoutExpired as exc:
            raise SdAutomountError(f"Timed out unmounting {label} after {int(timeout)}s.") from exc
        except OSError as exc:
            raise SdAutomountError(f"Failed to invoke udisksctl unmount for {label}: {exc}") from exc

        if proc.returncode == 0:
            return True

        # Check if device was already unmounted or physically removed in the meantime
        if not Path(dev_path).exists():
            return False
        refreshed = query_udisks_info(udisksctl, dev_path)
        if not (refreshed.get("mount_points") or []):
            return False

        err_text = (proc.stderr or proc.stdout or f"exit code {proc.returncode}").strip()
        last_err = err_text.splitlines()[0] if err_text else f"exit code {proc.returncode}"
        is_busy = "busy" in err_text.lower()
        if is_busy and attempt + 1 < retries:
            time.sleep(retry_delay)
            continue
        break

    raise SdAutomountError(f"Failed to unmount {label}: {last_err}")


def handle_unmount(cfg: Dict[str, object], kname: str) -> int:
    """Unmount an SD card filesystem after its Yazi window closes."""
    dev_path = f"/dev/{kname}"
    disk_name = resolve_parent_disk(kname)
    props = query_udev_properties(str(cfg["udevadm"]), dev_path)
    udisks_info = query_udisks_info(str(cfg["udisksctl"]), dev_path)
    label = friendly_label(props, udisks_info, kname)

    if unmount_device(cfg, dev_path, label):
        send_notify(
            cfg,
            disk_name,
            "SD Card Unmounted",
            f"Safe to remove {label}",
            urgency="low",
            expire_ms=4000,
            transient=True,
        )
    return 0


def disk_has_filesystem_partition(udevadm_bin: str, disk_name: str, sys_block_root: Path = Path("/sys/class/block")) -> bool:
    disk_sys = sys_block_root / disk_name
    if not disk_sys.is_dir():
        return False
    for child in disk_sys.iterdir():
        if not (child / "partition").exists():
            continue
        props = query_udev_properties(udevadm_bin, f"/dev/{child.name}")
        if props.get("ID_FS_USAGE") == "filesystem":
            return True
    return False


def handle_disk(cfg: Dict[str, object], kname: str, force: bool = False) -> int:
    dev_path = f"/dev/{kname}"
    active, session_usec = query_graphical_session(str(cfg["systemctl"]))
    if not active:
        return 0

    props = query_udev_properties(str(cfg["udevadm"]), dev_path)
    if not props:
        return 0
    if not force and device_predates_session(props, session_usec):
        return 0
    if not is_sd_tagged(props):
        return 0

    udisks_info = query_udisks_info(str(cfg["udisksctl"]), dev_path)
    if udisks_info.get("hint_system") or udisks_info.get("hint_ignore"):
        return 0

    # If the whole disk itself is a filesystem, --filesystem handles it directly
    if props.get("ID_FS_USAGE") == "filesystem":
        return 0

    token = props.get("DISKSEQ") or props.get("USEC_INITIALIZED") or kname
    sdir = state_dir()
    handled_stamp = sdir / f"{kname}.handled"
    notified_stamp = sdir / f"{kname}.notified"

    if read_stamp(handled_stamp) == token:
        return 0

    if claim_stamp(notified_stamp, token):
        label = friendly_label(props, udisks_info, kname)
        send_notify(
            cfg,
            kname,
            "SD Card Inserted",
            f"Detecting filesystem on {label}…",
            urgency="normal",
            expire_ms=4000,
            transient=True,
        )

    deadline = time.monotonic() + float(cfg["no_fs_grace"])
    while time.monotonic() < deadline:
        if read_stamp(handled_stamp) == token:
            return 0
        if not Path(dev_path).exists():
            return 0
        time.sleep(0.15)

    if read_stamp(handled_stamp) == token or not Path(dev_path).exists():
        return 0

    # If udev found a filesystem partition whose unit is still starting, give it a brief extra moment
    if disk_has_filesystem_partition(str(cfg["udevadm"]), kname):
        extra_deadline = time.monotonic() + 2.0
        while time.monotonic() < extra_deadline:
            if read_stamp(handled_stamp) == token or not Path(dev_path).exists():
                return 0
            time.sleep(0.15)
        if read_stamp(handled_stamp) == token:
            return 0

    send_panic(cfg, kname, f"No readable filesystem found on {dev_path}.")
    return 1


def handle_filesystem(cfg: Dict[str, object], kname: str, force: bool = False) -> int:
    dev_path = f"/dev/{kname}"
    disk_name = resolve_parent_disk(kname)

    active, session_usec = query_graphical_session(str(cfg["systemctl"]))
    if not active:
        return 0

    props = query_udev_properties(str(cfg["udevadm"]), dev_path)
    if not props:
        send_panic(cfg, disk_name, f"Device {dev_path} disappeared before mounting.")
        return 1

    if not force and device_predates_session(props, session_usec):
        return 0

    if not is_sd_tagged(props):
        parent_props = query_udev_properties(str(cfg["udevadm"]), f"/dev/{disk_name}") if disk_name != kname else {}
        if not is_sd_tagged(parent_props):
            return 0

    udisks_info = query_udisks_info(str(cfg["udisksctl"]), dev_path)
    if udisks_info.get("hint_system") or udisks_info.get("hint_ignore"):
        return 0

    token = props.get("DISKSEQ") or props.get("USEC_INITIALIZED") or kname
    sdir = state_dir()
    part_handled_stamp = sdir / f"{kname}.part.handled"
    disk_handled_stamp = sdir / f"{disk_name}.handled"
    notified_stamp = sdir / f"{disk_name}.notified"
    opened_stamp = sdir / f"{disk_name}.opened"

    # Never re-mount the same physical card insertion on subsequent uevents
    # (e.g. kernel/udev watch change events triggered by unmounting).
    if not force and not claim_stamp(part_handled_stamp, token):
        return 0
    if force:
        write_stamp(part_handled_stamp, token)

    write_stamp(disk_handled_stamp, token)
    label = friendly_label(props, udisks_info, kname)

    first_notify = claim_stamp(notified_stamp, token)
    send_notify(
        cfg,
        disk_name,
        "SD Card Inserted",
        f"Mounting {label}…",
        urgency="normal" if first_notify else "low",
        expire_ms=4000,
        transient=True,
    )

    mount_point = mount_device(cfg, dev_path, udisks_info)

    classifier = MimeClassifier(str(cfg["mime_globs2"]), file_bin=str(cfg["file_bin"]))
    media_dir = find_first_media_dir(mount_point, classifier, max_depth=int(cfg["max_walk_depth"]))

    if media_dir is None:
        send_notify(
            cfg,
            disk_name,
            "SD Card Mounted",
            f"{label} mounted at {mount_point} (no images or videos found)",
            urgency="low",
            expire_ms=5000,
            transient=True,
        )
        return 0

    rel = "mount root" if media_dir == mount_point else str(media_dir.relative_to(mount_point))
    if claim_stamp(opened_stamp, token):
        open_in_floating_yazi(cfg, kname, media_dir)
        send_notify(
            cfg,
            disk_name,
            "SD Card Ready",
            f"Opening {rel} on {label}",
            urgency="low",
            expire_ms=4000,
            transient=True,
        )
    return 0


def parse_args(argv: Optional[List[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Automount SD cards and open media in floating Yazi.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--filesystem", metavar="KNAME", help="Mount filesystem block device (e.g. mmcblk0p1)")
    group.add_argument("--disk", metavar="KNAME", help="Handle raw SD disk insertion (e.g. mmcblk0)")
    group.add_argument("--unmount", metavar="KNAME", help="Unmount SD card filesystem after Yazi closes")
    parser.add_argument("--force", action="store_true", help="Bypass boot/login timestamp guard")
    return parser.parse_args(argv)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(argv)
    cfg = load_config()
    kname = args.filesystem or args.disk or args.unmount
    disk_name = resolve_parent_disk(kname) if (args.filesystem or args.unmount) else kname
    try:
        if args.filesystem:
            return handle_filesystem(cfg, args.filesystem, force=args.force)
        if args.unmount:
            return handle_unmount(cfg, args.unmount)
        return handle_disk(cfg, args.disk, force=args.force)
    except SdAutomountError as exc:
        send_panic(cfg, disk_name, str(exc))
        return 1
    except Exception as exc:  # noqa: BLE001
        traceback.print_exc(file=sys.stderr)
        send_panic(cfg, disk_name, f"Unexpected error handling /dev/{kname}: {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
