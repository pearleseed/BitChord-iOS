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

    def test_only_full_plan_runs_and_test_exit_survives_both_pipes(self):
        products = self.root / ".derived-ci/Build/Products"
        products.mkdir(parents=True)
        (products / "BitChord_BitChord_iphonesimulator.xctestrun").touch()
        (products / "BitChord_BitChordE2E_iphonesimulator.xctestrun").touch()
        self.stub("xcodebuild", 'echo "$*" > "$RUNNER_TEMP/args"; echo "first attempt"; exit 65')
        self.stub("xcbeautify", "cat")
        result = subprocess.run(["bash", Path("scripts/ci-test.sh").resolve(), "test"],
                                env=self.env, cwd=self.root, capture_output=True, text=True)
        self.assertEqual(result.returncode, 65)
        args = (self.root / "args").read_text()
        self.assertIn("BitChord_BitChord_iphonesimulator.xctestrun", args)
        self.assertNotIn("-retry-tests-on-failure", args)
        self.assertIn("-collect-test-diagnostics on-failure", args)
        self.assertNotIn("E2E", args)
        self.assertNotIn("-only-testing", args)
        self.assertNotIn("-skip-testing", args)
        self.assertIn("first attempt", (self.root / "xctest.log").read_text())

    def test_offline_and_sanitizer_jobs_use_the_workspace_and_selected_xcode(self):
        workflow = Path(".github/workflows/tests.yml").read_text()
        offline, sanitizer = workflow.split("  ui-tests-offline:")[1].split("  sanitizers:")
        for job, plan in [(offline, "BitChordE2E"), (sanitizer, "BitChordSanitizers")]:
            self.assertIn("runs-on: xcode-27", job)
            self.assertIn("-workspace BitChord.xcworkspace", job)
            self.assertIn(f"-testPlan {plan}", job)
        self.assertIn("--sanitize=thread", sanitizer)
        self.assertIn("-enableThreadSanitizer YES", sanitizer)

    def test_both_startup_orders_share_the_same_full_test_step(self):
        workflow = Path(".github/workflows/tests.yml").read_text()
        self.assertIn("scripts/lint.sh", workflow)
        self.assertIn("scripts/tests", workflow)
        self.assertIn("scripts/kit-test.sh", workflow)
        self.assertIn("default: serial", workflow)
        self.assertIn("max-parallel: 1", workflow)
        self.assertIn("fail-fast: false", workflow)
        before, after = workflow.split("run: bash scripts/ci-test.sh build")
        self.assertIn("if: env.STARTUP == 'overlap'", before)
        self.assertIn("if: env.STARTUP == 'serial'", after)
        self.assertEqual(before.count("run: bash scripts/ci-test.sh boot"), 1)
        self.assertEqual(after.count("run: bash scripts/ci-test.sh boot"), 1)
        self.assertEqual(workflow.count("run: bash scripts/ci-test.sh test"), 1)
        self.assertLess(after.index("ci-test.sh audio"), after.index("ci-test.sh ready"))
        self.assertLess(after.index("ci-test.sh ready"), after.index("ci-test.sh test"))
