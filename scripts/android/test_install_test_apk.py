"""Installation guards; no Android device or signing key required."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("install-test-apk.sh")
MOCK = r'''#!/usr/bin/env python3
import json, os, pathlib, sys
tool = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
with open(os.environ['CALL_LOG'], 'a') as log:
    log.write(json.dumps([tool, *args]) + '\n')
if tool == 'aapt':
    package = 'other.application' if os.environ.get('BAD_PACKAGE') else 'cl.gournet.kiosk'
    print("package: name='%s' versionCode='%s' versionName='test'" %
          (package, os.environ.get('CANDIDATE_VERSION', '1000006')))
elif tool == 'apksigner':
    if os.environ.get('VERIFY_FAIL'):
        sys.exit(1)
    installed = pathlib.Path(args[-1]).name == 'installed.apk'
    digest = 'b' * 64 if installed and os.environ.get('MISMATCH') else 'a' * 64
    prefix = 'V2 Signer:' if installed else 'V3.0 Signer:'
    if os.environ.get('LEGACY_SIGNER'):
        prefix = 'Signer #1'
    if not os.environ.get('NO_CERTIFICATE'):
        print(prefix + ' certificate SHA-256 digest: ' + digest)
elif tool == 'adb':
    assert args[:2] == ['-s', 'TOTEM-SERIAL'], args
    args = args[2:]
    if args == ['get-state']:
        print('unauthorized' if os.environ.get('DISCONNECTED') else 'device')
    elif args[:2] == ['shell', 'getprop']:
        print('K2')
    elif args[0] == 'shell' and args[1].startswith('pidof '):
        if os.environ.get('PID_QUERY_FAIL'):
            sys.exit(1)
        calls = [json.loads(line) for line in pathlib.Path(os.environ['CALL_LOG']).read_text().splitlines()]
        count = sum(call[0] == 'adb' and any(arg.startswith('pidof ') for arg in call) for call in calls)
        if os.environ.get('RUNNING') or (os.environ.get('REOPENED') and count > 1):
            print('1234')
    elif args[:3] == ['shell', 'pm', 'path']:
        if not os.environ.get('NOT_INSTALLED'):
            print('package:/data/app/cl.gournet.kiosk-1/base.apk')
    elif args[:3] == ['shell', 'dumpsys', 'package']:
        print('    versionCode=%s minSdk=24' % os.environ.get('INSTALLED_VERSION', '1'))
    elif args[0] == 'pull':
        pathlib.Path(args[-1]).write_bytes(b'installed APK')
    elif args[0] == 'install':
        if os.environ.get('INSTALL_FAIL'):
            sys.exit(1)
        print('Success')
    elif args[:3] != ['shell', 'am', 'start']:
        raise AssertionError(args)
'''


class InstallGuardsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="gournet install tests ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.log = self.root / "calls.jsonl"
        self.apk = self.root / "candidate with spaces.apk"
        self.apk.write_bytes(b"candidate APK")
        self.env = dict(os.environ, CALL_LOG=str(self.log), TMPDIR=str(self.root))
        for tool, variable in [("adb", "ADB_BIN"), ("aapt", "AAPT_BIN"), ("apksigner", "APKSIGNER_BIN")]:
            path = self.root / tool
            path.write_text(MOCK)
            path.chmod(0o755)
            self.env[variable] = str(path)

    def run_installer(self, **overrides):
        result = subprocess.run(
            ["bash", str(SCRIPT), "TOTEM-SERIAL", str(self.apk)],
            env={**self.env, **overrides}, capture_output=True, text=True,
        )
        self.calls = [json.loads(line) for line in self.log.read_text().splitlines()] if self.log.exists() else []
        self.installs = [call for call in self.calls if call[0] == "adb" and call[3:4] == ["install"]]
        self.starts = [call for call in self.calls if call[0] == "adb" and call[3:6] == ["shell", "am", "start"]]
        # The installer never kills apps, uninstalls, clears data or enables downgrades.
        for call in self.calls:
            if call[0] == "adb":
                self.assertFalse(set(call[3:]) & {"uninstall", "clear", "force-stop", "kill", "-d"})
        self.assertFalse(list(self.root.glob("gournet-apk-check.*")))
        return result

    def assert_blocked(self, **overrides):
        result = self.run_installer(**overrides)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.installs, [])
        self.assertEqual(self.starts, [])
        return result

    def test_installs_matching_signature_as_data_preserving_update(self):
        result = self.run_installer()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.installs, [["adb", "-s", "TOTEM-SERIAL", "install", "-r", "--no-streaming", str(self.apk)]])
        self.assertEqual(len(self.starts), 1)

    def test_accepts_legacy_apksigner_output(self):
        result = self.run_installer(LEGACY_SIGNER="1")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_allows_same_version_for_test_update(self):
        result = self.run_installer(INSTALLED_VERSION="1000006")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_blocks_signature_mismatch(self):
        result = self.assert_blocked(MISMATCH="1")
        self.assertIn("firma candidata no coincide", result.stderr)

    def test_blocks_apk_signature_verification_failure(self):
        self.assert_blocked(VERIFY_FAIL="1")

    def test_blocks_unknown_certificate_output(self):
        self.assert_blocked(NO_CERTIFICATE="1")

    def test_blocks_another_application(self):
        self.assert_blocked(BAD_PACKAGE="1")

    def test_blocks_downgrade(self):
        result = self.assert_blocked(INSTALLED_VERSION="1000007")
        self.assertIn("downgrade", result.stderr)

    def test_blocks_missing_existing_installation(self):
        self.assert_blocked(NOT_INSTALLED="1")

    def test_blocks_invalid_installed_version(self):
        self.assert_blocked(INSTALLED_VERSION="unknown")

    def test_blocks_running_application(self):
        self.assert_blocked(RUNNING="1")

    def test_blocks_when_adb_cannot_check_app_process(self):
        self.assert_blocked(PID_QUERY_FAIL="1")

    def test_rechecks_application_before_install(self):
        result = self.assert_blocked(REOPENED="1")
        self.assertIn("volvió a abrirse", result.stderr)

    def test_blocks_unauthorized_device(self):
        self.assert_blocked(DISCONNECTED="1")

    def test_does_not_start_after_failed_install(self):
        result = self.run_installer(INSTALL_FAIL="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.installs), 1)
        self.assertEqual(self.starts, [])

    def test_requires_explicit_serial_and_apk(self):
        result = subprocess.run(["bash", str(SCRIPT)], env=self.env, capture_output=True)
        self.assertEqual(result.returncode, 2)
        self.assertFalse(self.log.exists())


if __name__ == "__main__":
    unittest.main()
