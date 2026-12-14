import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class CIStageTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.env = dict(os.environ, PATH=f"{self.root}:/usr/bin:/bin", RUNNER_TEMP=temp.name,
                        SIM_UDID="test-device", XCB_FLAGS="-scheme BitChord")
        for tool in ["brew", "sudo", "sleep", "SwitchAudioSource", "xcbeautify", "system_profiler", "xcrun"]:
            self.stub(tool, 'echo "$0 $*" >> "$RUNNER_TEMP/calls"')

    def stub(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/bash\n" + body + "\n")
        path.chmod(0o755)

    def run_stage(self, name):
        return subprocess.run(["bash", "scripts/ci-test.sh", name], env=self.env,
                              capture_output=True, text=True)

    def test_audio_already_present(self):
        self.stub("system_profiler", 'echo "Default Output Device: Yes"')
        self.assertEqual(self.run_stage("audio").returncode, 0)
        self.assertFalse((self.root / "calls").exists())

    def test_fallback_is_verified(self):
        self.stub("system_profiler", 'if [[ -f "$RUNNER_TEMP/selected" ]]; then echo "Default Output Device: Yes"; fi')
        self.stub("SwitchAudioSource", 'touch "$RUNNER_TEMP/selected"')
        self.assertEqual(self.run_stage("audio").returncode, 0)
        self.assertIn("fallback", (self.root / "stages.txt").read_text())

    def test_missing_output_fails_setup(self):
        result = self.run_stage("audio")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No default audio output", result.stderr)

    def test_failed_build_survives_formatter(self):
        self.stub("xcodebuild", "exit 65")
        self.assertEqual(self.run_stage("build").returncode, 65)
        self.assertRegex((self.root / "stages.txt").read_text(), r"build \d+ \d+ 65")

    def test_wait_uses_selected_device(self):
        self.assertEqual(self.run_stage("ready").returncode, 0)
        self.assertIn("bootstatus test-device -b", (self.root / "calls").read_text())
