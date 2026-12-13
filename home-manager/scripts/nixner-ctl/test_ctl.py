import importlib.util
import io
import json
import subprocess
import unittest
from pathlib import Path
from unittest import mock


def _load_ctl():
    path = Path(__file__).with_name("ctl.py")
    spec = importlib.util.spec_from_file_location("nixner_ctl", path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ctl = _load_ctl()


SAMPLE_STATUS_RAW = """
=== HOST ===
nixner.niveri.dev
=== UPTIME ===
 19:00:00 up 4 days,  2:15,  0 users,  load average: 0.12, 0.08, 0.05
=== KERNEL ===
6.12.10
=== BOOT ===
booted_kernel=/nix/store/aaa-linux/bzImage
current_kernel=/nix/store/bbb-linux/bzImage
booted_initrd=/nix/store/aaa-initrd/initrd
current_initrd=/nix/store/bbb-initrd/initrd
=== MEMORY ===
               total        used        free
Mem:           3.8Gi       1.2Gi       1.9Gi
=== DISK ===
Filesystem      Size  Used Avail Use% Mounted on
/dev/sda2        49G   18G   29G  39% /
=== FAILED ===
=== UNITS ===
nginx.service=active
bind.service=active
postgresql.service=active
comin.service=active
fail2ban.service=active
sshd.service=active
site-homepage.service=active
site-josis-art.service=active
site-terratracker.service=active
=== COMIN ===
{"builder":{"is_evaluating":false,"is_building":false,"generation":{"eval_err":"","build_err":"hash mismatch","source":{"git":{"selected_commit_id":"abcdef1234567890"}}}},"deployer":{"is_deploying":false,"deployment":{"status":"done","error_msg":"","generation":{"source":{"git":{"selected_commit_id":"1234567890abcdef"}}}}},"fetcher":{"git_repository_status":{"remotes":[]}}}
"""


class NixnerCtlTests(unittest.TestCase):
    def test_validate_unit(self):
        self.assertEqual(ctl.validate_unit("site-terratracker.service"), "site-terratracker.service")
        self.assertEqual(ctl.validate_unit("gcp-alert-unit-failed@nginx.service"), "gcp-alert-unit-failed@nginx.service")
        with self.assertRaises(RuntimeError):
            ctl.validate_unit("nginx; rm -rf /")
        with self.assertRaises(RuntimeError):
            ctl.validate_unit("")

    def test_parse_status_output(self):
        parsed = ctl.parse_status_output(SAMPLE_STATUS_RAW)
        self.assertEqual(parsed["host"], "nixner.niveri.dev")
        self.assertTrue(parsed["reboot_needed"])
        self.assertEqual(parsed["failed_units"], [])
        self.assertEqual(parsed["units"]["nginx.service"], "active")
        self.assertEqual(parsed["comin"]["build_err"], "hash mismatch")
        self.assertEqual(parsed["comin"]["deployed_commit"], "1234567890abcdef")

    def test_cli_status_json_and_text(self):
        with mock.patch.object(ctl, "require_ssh", return_value=SAMPLE_STATUS_RAW):
            buf_json = io.StringIO()
            with mock.patch("sys.stdout", buf_json):
                rc = ctl.main(["status", "--json"])
            self.assertEqual(rc, 0)
            data = json.loads(buf_json.getvalue())
            self.assertEqual(data["host"], "nixner.niveri.dev")
            self.assertTrue(data["reboot_needed"])

            buf_txt = io.StringIO()
            with mock.patch("sys.stdout", buf_txt):
                rc2 = ctl.main(["status"])
            self.assertEqual(rc2, 0)
            self.assertIn("hash mismatch", buf_txt.getvalue())
            self.assertIn("all 9 active", buf_txt.getvalue())

    def test_timeout_reports_1password_hint(self):
        with mock.patch.object(
            subprocess,
            "run",
            side_effect=subprocess.TimeoutExpired(cmd=["ssh"], timeout=5),
        ):
            with self.assertRaises(RuntimeError) as ctx:
                ctl.run_ssh("nixner", "true", timeout=5)
        self.assertIn("1Password", str(ctx.exception))


if __name__ == "__main__":
    unittest.main()
