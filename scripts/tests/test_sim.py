import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


@unittest.skipUnless(shutil.which("zsh"), "sim-test.sh requires zsh")
class SimulatorRunnerTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        root = Path(directory.name)
        self.calls = root / "calls"
        self.env = dict(PATH=f"{root}:/usr/bin:/bin", CALLS=str(self.calls),
                        BITCHORD_SIM_NAME="Phone With Spaces", BITCHORD_SIM_LOCK=str(root / "device lock"))
        for tool, body in {
            "xcodebuild": 'if [ "$1" = build-for-testing ]; then exit "$BUILD"; else exit "$TEST"; fi',
            "lockf": 'shift 3; exec "$@"',
            "xcrun": 'exit "$BOOT"',
        }.items():
            path = root / tool
            path.write_text(f'#!/bin/sh\necho "{tool} $*" >> "$CALLS"\n{body}\n')
            path.chmod(0o755)

    def run_tests(self, **settings):
        env = dict(self.env, BUILD="0", TEST="0", BOOT="0")
        env.update(settings)
        result = subprocess.run(["zsh", "-f", "scripts/sim-test.sh", "-only-testing:Example/Suite"],
                                env=env, capture_output=True, text=True)
        return result.returncode, self.calls.read_text().splitlines()

    def test_default_preserves_name_lock_and_exit(self):
        code, calls = self.run_tests(TEST="65")
        self.assertEqual(code, 65)
        self.assertEqual([c.split()[0] for c in calls], ["xcodebuild", "lockf", "xcodebuild"])
        self.assertIn("name=Phone With Spaces", calls[-1])
        self.assertIn("-only-testing:Example/Suite", calls[-1])

    def test_boots_only_selected_device_inside_lock(self):
        code, calls = self.run_tests(BITCHORD_WARM_SIM_UDID="device-id", TEST="65")
        self.assertEqual(code, 65)
        self.assertEqual([c.split()[0] for c in calls], ["xcodebuild", "lockf", "xcrun", "xcodebuild"])
        self.assertIn("id=device-id", calls[0])
        self.assertEqual(calls[2], "xcrun simctl bootstatus device-id -b")
        self.assertIn("id=device-id", calls[-1])
        self.assertIn("-only-testing:Example/Suite", calls[-1])

    def test_boot_failure_stops_before_testing(self):
        code, calls = self.run_tests(BITCHORD_WARM_SIM_UDID="device-id", BOOT="9")
        self.assertEqual(code, 9)
        self.assertTrue(calls[-1].startswith("xcrun "))

    def test_failed_build_never_boots_or_tests(self):
        code, calls = self.run_tests(BITCHORD_WARM_SIM_UDID="device-id", BUILD="65")
        self.assertEqual(code, 65)
        self.assertEqual(len(calls), 1)
