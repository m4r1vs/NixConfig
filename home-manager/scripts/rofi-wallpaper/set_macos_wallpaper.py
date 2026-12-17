"""Set one image on every Space and display, keeping "Show on all Spaces" on.

Since macOS 14, WallpaperAgent keeps its state in
~/Library/Application Support/com.apple.wallpaper/Store/Index.plist. Every
public way of setting a wallpaper (NSWorkspace, the System Events
AppleScript) switches that store to per-Space mode: it fills the `Spaces`
and `Displays` sections, sets the image only on the active Space, and turns
the "Show on all Spaces" toggle off. The toggle is on when the image lives
in `AllSpacesAndDisplays` (and `SystemDefault`) and both other sections are
empty, so this writes that shape directly and restarts WallpaperAgent, which
reads the store only when it starts.

The format is undocumented. After the restart the store is read back; if the
agent did not keep the change, the backup is restored and the exit status is
1 so the caller can fall back to the AppleScript.
"""

import copy
import datetime
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

STORE = Path.home() / "Library/Application Support/com.apple.wallpaper/Store/Index.plist"
BACKUP = STORE.with_name("Index.plist.rofi-wallpaper.bak")
IMAGE_PROVIDER = "com.apple.wallpaper.choice.image"
SETTLE_SECONDS = 0.75
TIMEOUT_SECONDS = 8.0


def bplist(value):
    return plistlib.dumps(value, fmt=plistlib.FMT_BINARY)


def image_url(choice):
    """Return the file URL of an image choice, or None."""
    if not isinstance(choice, dict) or choice.get("Provider") != IMAGE_PROVIDER:
        return None
    config = choice.get("Configuration")
    if isinstance(config, bytes):
        try:
            relative = plistlib.loads(config).get("url", {}).get("relative")
        except Exception:
            relative = None
        if relative:
            return relative
    files = choice.get("Files") or []
    if files and isinstance(files[0], dict):
        return files[0].get("relative")
    return None


def desktop_choice(section):
    """Return the first Desktop choice of a store section, or None."""
    try:
        return section["Desktop"]["Content"]["Choices"][0]
    except (KeyError, IndexError, TypeError):
        return None


def candidate_sections(store):
    """Yield every section of the store, most general first."""
    for key in ("SystemDefault", "AllSpacesAndDisplays"):
        if isinstance(store.get(key), dict):
            yield store[key]
    for display in (store.get("Displays") or {}).values():
        yield display
    for space in (store.get("Spaces") or {}).values():
        if isinstance(space, dict):
            if isinstance(space.get("Default"), dict):
                yield space["Default"]
            for display in (space.get("Displays") or {}).values():
                yield display


def existing_option_values(store):
    """Reuse the placement/colour options of an existing image Desktop."""
    for section in candidate_sections(store):
        choice = desktop_choice(section)
        if image_url(choice) is None:
            continue
        values = section["Desktop"]["Content"].get("EncodedOptionValues")
        if isinstance(values, bytes):
            return values
    return bplist({"values": {}})


def existing_idle(store):
    """Keep the user's screen saver (Idle) choice."""
    for section in candidate_sections(store):
        idle = section.get("Idle") if isinstance(section, dict) else None
        if isinstance(idle, dict):
            return copy.deepcopy(idle)
    return None


def build_store(store, wallpaper, now):
    url = wallpaper.as_uri()
    desktop = {
        "Content": {
            "Choices": [
                {
                    "Configuration": bplist({"type": "imageFile", "url": {"relative": url}}),
                    "Files": [],
                    "Provider": IMAGE_PROVIDER,
                }
            ],
            "EncodedOptionValues": existing_option_values(store),
            "Shuffle": "$null",
        },
        "LastSet": now,
        "LastUse": now,
    }
    section = {"Desktop": desktop, "Type": "individual"}
    idle = existing_idle(store)
    if idle is not None:
        section["Idle"] = idle

    new = copy.deepcopy(store)
    new["AllSpacesAndDisplays"] = section
    new["SystemDefault"] = copy.deepcopy(section)
    new["Displays"] = {}
    new["Spaces"] = {}
    return new, url


def has_per_space_desktop(store):
    """True if a Space or display section overrides the Desktop."""
    for display in (store.get("Displays") or {}).values():
        if desktop_choice(display) is not None:
            return True
    for space in (store.get("Spaces") or {}).values():
        if not isinstance(space, dict):
            continue
        if desktop_choice(space.get("Default")) is not None:
            return True
        for display in (space.get("Displays") or {}).values():
            if desktop_choice(display) is not None:
                return True
    return False


def store_matches(store, url):
    return (
        image_url(desktop_choice(store.get("AllSpacesAndDisplays"))) == url
        and not has_per_space_desktop(store)
    )


def write_store(data):
    fd, tmp = tempfile.mkstemp(dir=STORE.parent, prefix=".Index.plist.")
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(data)
        os.replace(tmp, STORE)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def agent_running():
    return subprocess.run(
        ["/usr/bin/pgrep", "-x", "WallpaperAgent"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    ).returncode == 0


def restart_agent():
    """Restart WallpaperAgent and wait until the store stops changing."""
    subprocess.run(
        ["/usr/bin/killall", "WallpaperAgent"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    deadline = time.monotonic() + TIMEOUT_SECONDS
    last_change = time.monotonic()
    last_mtime = STORE.stat().st_mtime_ns if STORE.exists() else None
    while time.monotonic() < deadline:
        time.sleep(0.1)
        mtime = STORE.stat().st_mtime_ns if STORE.exists() else None
        if mtime != last_mtime:
            last_mtime = mtime
            last_change = time.monotonic()
        elif agent_running() and time.monotonic() - last_change >= SETTLE_SECONDS:
            return


def main():
    if len(sys.argv) != 2:
        print("usage: set-macos-wallpaper IMAGE", file=sys.stderr)
        return 2
    wallpaper = Path(sys.argv[1]).expanduser().resolve()
    if not wallpaper.is_file():
        print(f"set-macos-wallpaper: no such file: {wallpaper}", file=sys.stderr)
        return 2
    if not STORE.is_file():
        print(f"set-macos-wallpaper: missing store: {STORE}", file=sys.stderr)
        return 1

    original = STORE.read_bytes()
    try:
        store = plistlib.loads(original)
    except Exception as err:
        print(f"set-macos-wallpaper: cannot read store: {err}", file=sys.stderr)
        return 1

    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None, microsecond=0)
    new, url = build_store(store, wallpaper, now)

    shutil.copy2(STORE, BACKUP)
    write_store(bplist(new))
    restart_agent()

    try:
        result = plistlib.loads(STORE.read_bytes())
    except Exception:
        result = {}
    if store_matches(result, url):
        return 0

    print("set-macos-wallpaper: WallpaperAgent rejected the store, restoring backup", file=sys.stderr)
    write_store(original)
    restart_agent()
    return 1


if __name__ == "__main__":
    sys.exit(main())
