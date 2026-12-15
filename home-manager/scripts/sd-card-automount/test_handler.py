import errno
import os
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import handler


SAMPLE_GLOBS2 = """\
# freedesktop.org shared-mime-info globs2 sample
50:image/jpeg:*.jpg
50:image/jpeg:*.jpeg
50:image/x-adobe-dng:*.dng
50:image/x-nikon-nef:*.nef
50:image/heif:*.heif
50:image/heif:*.heic
50:video/quicktime:*.mov
50:video/mp4:*.mp4
50:image/x-icon:*.ico
50:image/svg+xml:*.svg
50:application/rdf+xml:*.xmp
50:text/plain:*.txt
"""


class TestDecodingAndMatching(unittest.TestCase):
    def test_decode_udev_escaped(self):
        self.assertEqual(handler.decode_udev_escaped(r"NIKON\x20Z\x20F"), "NIKON Z F")
        self.assertEqual(handler.decode_udev_escaped("PLAIN"), "PLAIN")

    def test_is_sd_tagged(self):
        self.assertTrue(handler.is_sd_tagged({"ID_DRIVE_FLASH_SD": "1"}))
        self.assertTrue(handler.is_sd_tagged({"ID_DRIVE_MEDIA_FLASH_SDXC": "1"}))
        self.assertTrue(handler.is_sd_tagged({"ID_DRIVE_MEDIA_FLASH_SD": "1"}))
        self.assertFalse(handler.is_sd_tagged({"ID_BUS": "usb", "ID_DRIVE_THUMB": "1"}))
        self.assertFalse(handler.is_sd_tagged({"ID_DRIVE_FLASH_MMC": "1"}))
        self.assertFalse(handler.is_sd_tagged({}))

    def test_resolve_parent_disk_fallback(self):
        with tempfile.TemporaryDirectory() as tmp:
            fake_sys = Path(tmp)
            self.assertEqual(handler.resolve_parent_disk("mmcblk0p1", fake_sys), "mmcblk0")
            self.assertEqual(handler.resolve_parent_disk("sda1", fake_sys), "sda")
            self.assertEqual(handler.resolve_parent_disk("mmcblk0", fake_sys), "mmcblk0")

    def test_device_predates_session(self):
        self.assertTrue(handler.device_predates_session({"USEC_INITIALIZED": "2000000"}, 10946756))
        self.assertFalse(handler.device_predates_session({"USEC_INITIALIZED": "34276853567"}, 10946756))
        self.assertFalse(handler.device_predates_session({}, 10946756))

    def test_parse_udisks_info(self):
        sample = """\
/org/freedesktop/UDisks2/block_devices/mmcblk0p1:
  org.freedesktop.UDisks2.Block:
    HintIgnore:                 false
    HintSystem:                 false
    IdLabel:                    NIKON Z F
  org.freedesktop.UDisks2.Filesystem:
    MountPoints:        /run/media/mn/NIKON Z F
    Size:               0
"""
        parsed = handler.parse_udisks_info(sample)
        self.assertFalse(parsed["hint_system"])
        self.assertFalse(parsed["hint_ignore"])
        self.assertEqual(parsed["id_label"], "NIKON Z F")
        self.assertEqual(parsed["mount_points"], ["/run/media/mn/NIKON Z F"])


class TestMimeAndWalk(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.globs2 = self.root / "globs2"
        self.globs2.write_text(SAMPLE_GLOBS2, encoding="utf-8")
        self.classifier = handler.MimeClassifier(str(self.globs2), file_bin="file")

    def tearDown(self):
        self.tmp.cleanup()

    def test_known_media_extensions_case_insensitive(self):
        for name in [
            "DSC_0001.JPG",
            "photo.jpeg",
            "raw.DNG",
            "DSC_0002.NEF",
            "clip.MOV",
            "movie.mp4",
            "img.HEIF",
            "img.heic",
        ]:
            self.assertTrue(self.classifier.classify_by_name(name), f"Expected media for {name}")

    def test_non_media_and_excluded_icons(self):
        for name in ["autorun.ico", "logo.svg", "DSC_0001.xmp", "readme.txt"]:
            self.assertFalse(self.classifier.classify_by_name(name), f"Expected non-media for {name}")

    def test_unknown_extension_falls_back_to_file_sniff(self):
        mystery = self.root / "DSC_0001.DNF"
        mystery.write_bytes(b"fake-content")
        with mock.patch.object(self.classifier, "sniff_mime", return_value="image/tiff") as sniff:
            self.assertTrue(self.classifier.is_media_file(mystery))
            sniff.assert_called_once_with(mystery)

    def test_bfs_finds_nikon_dcim_subdir(self):
        card = self.root / "card"
        (card / "NCFL").mkdir(parents=True)
        (card / "NCFL" / "meta.txt").write_text("info", encoding="utf-8")
        (card / ".Trashes").mkdir()
        (card / ".Trashes" / "deleted.jpg").write_bytes(b"1234")
        (card / "System Volume Information").mkdir()
        (card / "System Volume Information" / "thumb.jpg").write_bytes(b"1234")
        # AppleDouble hidden sidecar at root must be ignored
        (card / "._DSC_0001.NEF").write_bytes(b"1234")
        # Empty 0-byte file at root must be ignored
        (card / "empty.jpg").write_bytes(b"")
        # Icon at root must be ignored
        (card / "autorun.ico").write_bytes(b"1234")

        dcim_100 = card / "DCIM" / "100NCZ_F"
        dcim_101 = card / "DCIM" / "101NCZ_F"
        dcim_100.mkdir(parents=True)
        dcim_101.mkdir(parents=True)
        (dcim_100 / "DSC_0001.NEF").write_bytes(b"rawdata")
        (dcim_101 / "DSC_0002.NEF").write_bytes(b"rawdata")

        found = handler.find_first_media_dir(card, self.classifier)
        self.assertEqual(found, dcim_100)

    def test_bfs_prefers_shallower_directory(self):
        card = self.root / "shallow_card"
        deep = card / "A" / "B"
        shallow = card / "Z"
        deep.mkdir(parents=True)
        shallow.mkdir(parents=True)
        (deep / "deep.jpg").write_bytes(b"123")
        (shallow / "shallow.mov").write_bytes(b"123")

        found = handler.find_first_media_dir(card, self.classifier)
        self.assertEqual(found, shallow)

    def test_bfs_returns_none_when_no_media(self):
        card = self.root / "empty_card"
        (card / "DCIM" / "100NCZ_F").mkdir(parents=True)
        (card / "NIKON001.txt").write_text("camera", encoding="utf-8")

        found = handler.find_first_media_dir(card, self.classifier)
        self.assertIsNone(found)

    def test_bfs_raises_on_io_error(self):
        card = self.root / "broken_card"
        card.mkdir()
        with mock.patch("os.scandir", side_effect=OSError(errno.EIO, "Input/output error")):
            with self.assertRaises(handler.SdAutomountError):
                handler.find_first_media_dir(card, self.classifier)


class TestEndToEndHandlers(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.globs2 = self.root / "globs2"
        self.globs2.write_text(SAMPLE_GLOBS2, encoding="utf-8")
        self.env_patch = mock.patch.dict(os.environ, {"XDG_RUNTIME_DIR": str(self.root)})
        self.env_patch.start()
        self.cfg = {
            "udevadm": "udevadm",
            "udisksctl": "udisksctl",
            "systemctl": "systemctl",
            "systemd_run": "systemd-run",
            "hyprctl": "hyprctl",
            "notify": "nixos-notify",
            "ghostty": "ghostty",
            "yazi": "yazi",
            "file_bin": "file",
            "mime_globs2": str(self.globs2),
            "icon_normal": "nix-mascot-with-packages",
            "icon_panicked": "nix-mascot-panicked",
            "max_walk_depth": 16,
            "mount_timeout": 15.0,
            "no_fs_grace": 0.05,
        }

    def tearDown(self):
        self.env_patch.stop()
        self.tmp.cleanup()

    def test_filesystem_mounts_walks_and_opens_yazi(self):
        mount_dir = self.root / "NIKON Z F"
        photos = mount_dir / "DCIM" / "100NCZ_F"
        photos.mkdir(parents=True)
        (photos / "DSC_0001.NEF").write_bytes(b"nef-bytes")

        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "ID_FS_USAGE": "filesystem",
            "ID_FS_LABEL_ENC": r"NIKON\x20Z\x20F",
            "DISKSEQ": "42",
            "USEC_INITIALIZED": "50000000",
        }
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "NIKON Z F", "mount_points": []}

        with (
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10000000)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "mount_device", return_value=mount_dir) as m_mount,
            mock.patch.object(handler, "open_in_floating_yazi") as m_yazi,
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_filesystem(self.cfg, "mmcblk0p1")

        self.assertEqual(rc, 0)
        m_mount.assert_called_once()
        m_yazi.assert_called_once_with(self.cfg, "mmcblk0p1", photos)
        self.assertEqual(m_notify.call_count, 2)
        self.assertEqual(m_notify.call_args_list[0].args[2], "SD Card Inserted")
        self.assertEqual(m_notify.call_args_list[1].args[2], "SD Card Ready")

    def test_filesystem_skips_yazi_when_no_media(self):
        mount_dir = self.root / "EMPTY_CARD"
        mount_dir.mkdir()

        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "ID_FS_USAGE": "filesystem",
            "DISKSEQ": "43",
            "USEC_INITIALIZED": "50000000",
        }
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "EMPTY_CARD", "mount_points": []}

        with (
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10000000)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "mount_device", return_value=mount_dir),
            mock.patch.object(handler, "open_in_floating_yazi") as m_yazi,
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_filesystem(self.cfg, "mmcblk0p1")

        self.assertEqual(rc, 0)
        m_yazi.assert_not_called()
        self.assertEqual(m_notify.call_args_list[-1].args[2], "SD Card Mounted")
        self.assertIn("no images or videos found", m_notify.call_args_list[-1].args[3])

    def test_mount_failure_triggers_panic_via_main(self):
        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "ID_FS_USAGE": "filesystem",
            "DISKSEQ": "44",
            "USEC_INITIALIZED": "50000000",
        }
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "BROKEN", "mount_points": []}

        with (
            mock.patch.object(handler, "load_config", return_value=self.cfg),
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10000000)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "mount_device", side_effect=handler.SdAutomountError("corrupt exfat")),
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.main(["--filesystem", "mmcblk0p1"])

        self.assertEqual(rc, 1)
        panic_call = m_notify.call_args_list[-1]
        self.assertEqual(panic_call.args[2], "SD Card Error")
        self.assertEqual(panic_call.kwargs["urgency"], "critical")
        self.assertTrue(panic_call.kwargs["panicked"])

    def test_disk_without_filesystem_panics_after_grace(self):
        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "DEVTYPE": "disk",
            "DISKSEQ": "45",
            "USEC_INITIALIZED": "50000000",
        }
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "", "mount_points": []}

        with (
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10000000)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "disk_has_filesystem_partition", return_value=False),
            mock.patch.object(Path, "exists", return_value=True),
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_disk(self.cfg, "mmcblk0")

        self.assertEqual(rc, 1)
        self.assertEqual(m_notify.call_args_list[0].args[2], "SD Card Inserted")
        self.assertEqual(m_notify.call_args_list[-1].args[2], "SD Card Error")
        self.assertTrue(m_notify.call_args_list[-1].kwargs["panicked"])

    def test_card_present_at_boot_is_ignored(self):
        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "ID_FS_USAGE": "filesystem",
            "DISKSEQ": "1",
            "USEC_INITIALIZED": "2000000",
        }
        with (
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10946756)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "mount_device") as m_mount,
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_filesystem(self.cfg, "mmcblk0p1")

        self.assertEqual(rc, 0)
        m_mount.assert_not_called()
        m_notify.assert_not_called()

    def test_duplicate_uevent_for_same_diskseq_does_not_remount(self):
        mount_dir = self.root / "NIKON Z F"
        photos = mount_dir / "DCIM" / "100NCZ_F"
        photos.mkdir(parents=True)
        (photos / "DSC_0001.NEF").write_bytes(b"nef-bytes")

        props = {
            "ID_DRIVE_FLASH_SD": "1",
            "ID_FS_USAGE": "filesystem",
            "DISKSEQ": "99",
            "USEC_INITIALIZED": "50000000",
        }
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "NIKON Z F", "mount_points": []}

        with (
            mock.patch.object(handler, "query_graphical_session", return_value=(True, 10000000)),
            mock.patch.object(handler, "query_udev_properties", return_value=props),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "mount_device", return_value=mount_dir) as m_mount,
            mock.patch.object(handler, "open_in_floating_yazi") as m_yazi,
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc1 = handler.handle_filesystem(self.cfg, "mmcblk0p1")
            rc2 = handler.handle_filesystem(self.cfg, "mmcblk0p1")

        self.assertEqual(rc1, 0)
        self.assertEqual(rc2, 0)
        m_mount.assert_called_once()
        m_yazi.assert_called_once()
        self.assertEqual(m_notify.call_count, 2)

    def test_open_in_floating_yazi_wires_unmount_hooks(self):
        target = self.root / "NIKON Z F" / "DCIM" / "100NCZ_F"
        target.mkdir(parents=True)
        with (
            mock.patch.object(handler, "resolve_hyprland_env", return_value=("wayland-1", "sig123")),
            mock.patch.object(handler.subprocess, "run", return_value=mock.Mock(returncode=0, stdout="", stderr="")) as m_run,
        ):
            handler.open_in_floating_yazi(self.cfg, "mmcblk0p1", target)

        cmd = m_run.call_args.args[0]
        self.assertIn("--property=OnSuccess=sd-card-automount-unmount@mmcblk0p1.service", cmd)
        self.assertIn("--property=OnFailure=sd-card-automount-unmount@mmcblk0p1.service", cmd)
        self.assertIn("--gtk-single-instance=false", cmd)
        self.assertIn("--class=ghostty.yazi", cmd)
        self.assertEqual(cmd[-1], str(target))

    def test_unmount_handler_notifies_on_success(self):
        udisks_info = {"hint_system": False, "hint_ignore": False, "id_label": "NIKON Z F", "mount_points": ["/run/media/mn/NIKON Z F"]}
        with (
            mock.patch.object(handler, "query_udev_properties", return_value={}),
            mock.patch.object(handler, "query_udisks_info", return_value=udisks_info),
            mock.patch.object(handler, "unmount_device", return_value=True) as m_unmount,
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_unmount(self.cfg, "mmcblk0p1")

        self.assertEqual(rc, 0)
        m_unmount.assert_called_once_with(self.cfg, "/dev/mmcblk0p1", "NIKON Z F")
        m_notify.assert_called_once()
        self.assertEqual(m_notify.call_args.args[2], "SD Card Unmounted")
        self.assertIn("NIKON Z F", m_notify.call_args.args[3])

    def test_unmount_handler_skips_notify_when_already_unmounted(self):
        with (
            mock.patch.object(handler, "query_udev_properties", return_value={}),
            mock.patch.object(handler, "query_udisks_info", return_value={"id_label": "NIKON Z F", "mount_points": []}),
            mock.patch.object(handler, "unmount_device", return_value=False),
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.handle_unmount(self.cfg, "mmcblk0p1")

        self.assertEqual(rc, 0)
        m_notify.assert_not_called()

    def test_unmount_retries_on_transient_busy(self):
        mounted_info = {"hint_system": False, "hint_ignore": False, "id_label": "NIKON Z F", "mount_points": ["/run/media/mn/NIKON Z F"]}
        busy_proc = mock.Mock(returncode=1, stderr="Error unmounting /dev/mmcblk0p1: target is busy", stdout="")
        ok_proc = mock.Mock(returncode=0, stderr="", stdout="Unmounted /dev/mmcblk0p1.\n")
        with (
            mock.patch.object(Path, "exists", return_value=True),
            mock.patch.object(handler, "query_udisks_info", return_value=mounted_info),
            mock.patch.object(handler.subprocess, "run", side_effect=[busy_proc, ok_proc]) as m_run,
            mock.patch.object(handler.time, "sleep") as m_sleep,
        ):
            did_unmount = handler.unmount_device(self.cfg, "/dev/mmcblk0p1", "NIKON Z F", retries=3, retry_delay=0.01)

        self.assertTrue(did_unmount)
        self.assertEqual(m_run.call_count, 2)
        m_sleep.assert_called_once_with(0.01)

    def test_unmount_persistent_busy_panics_via_main(self):
        mounted_info = {"hint_system": False, "hint_ignore": False, "id_label": "NIKON Z F", "mount_points": ["/run/media/mn/NIKON Z F"]}
        busy_proc = mock.Mock(returncode=1, stderr="Error unmounting /dev/mmcblk0p1: target is busy", stdout="")
        with (
            mock.patch.object(handler, "load_config", return_value=self.cfg),
            mock.patch.object(Path, "exists", return_value=True),
            mock.patch.object(handler, "query_udev_properties", return_value={}),
            mock.patch.object(handler, "query_udisks_info", return_value=mounted_info),
            mock.patch.object(handler.subprocess, "run", return_value=busy_proc),
            mock.patch.object(handler.time, "sleep"),
            mock.patch.object(handler, "send_notify") as m_notify,
        ):
            rc = handler.main(["--unmount", "mmcblk0p1"])

        self.assertEqual(rc, 1)
        panic_call = m_notify.call_args_list[-1]
        self.assertEqual(panic_call.args[2], "SD Card Error")
        self.assertEqual(panic_call.kwargs["urgency"], "critical")
        self.assertTrue(panic_call.kwargs["panicked"])


if __name__ == "__main__":
    unittest.main()
