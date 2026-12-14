import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import test_report as report


class ReportTests(unittest.TestCase):
    def test_attempt_after_interleaved_simulator_output(self):
        records = report.attempts([
            "), NSLocalizedDescriptiTest Case '-[A.Clock testStart]' passed (0.000 seconds).",
            "Debug: Test Case '-[A.Clock testOther]' passed unexpectedly",
        ])
        self.assertEqual(records, {"A/Clock/testStart": ["passed"]})

    def test_retries_keep_the_initial_failure(self):
        records = report.attempts([
            "Test Case '-[A.Clock testStart]' started.",
            "Test Case '-[A.Clock testStart]' failed (1.00 seconds).",
            "Test Case '-[A.Clock testStart]' passed (0.01 seconds).",
            "Test Case '-[B.Clock testStart]' skipped (0.01 seconds).",
        ])
        self.assertEqual(records, {"A/Clock/testStart": ["failed", "passed"],
                                   "B/Clock/testStart": ["skipped"]})

    def test_counts_only_cases_and_keeps_skips(self):
        tree = [{"nodeType": "Unit test bundle", "name": "A", "durationInSeconds": 25,
                 "children": [{"nodeType": "Test Suite", "name": "Clock", "children": [
                     {"nodeType": "Test Case", "nodeIdentifier": "Clock/testStart()",
                      "result": "Passed", "duration": "0,2s", "durationInSeconds": 0.2},
                     {"nodeType": "Test Case", "nodeIdentifier": "Clock/testEnd()",
                      "result": "Skipped"}]}]}]
        cases, seconds = report.case_results(tree)
        self.assertEqual(cases, {"A/Clock/testStart": "Passed", "A/Clock/testEnd": "Skipped"})
        self.assertAlmostEqual(seconds, 0.2)

    def test_build_failure_is_not_a_zero_second_test(self):
        summary = report.stage_summary(["build 100 118 65"], [])
        self.assertIn("build | 18s | 65", summary)
        self.assertIn("test | — | —", summary)
        self.assertNotIn("test | 0s", summary)

    def test_first_suite_uses_embedded_timestamp(self):
        import datetime
        start = int(datetime.datetime(2026, 12, 14, 7, 30).timestamp())
        lines = ["Test Suite 'All tests' started at 2026-12-14 07:30:05.600."]
        self.assertIn("5.6s", report.stage_summary([f"test {start} {start+30} 0"], lines))

    def test_queue_and_job_time_include_runner_cleanup(self):
        data = {"createdAt": "2026-12-12T07:58:07Z", "updatedAt": "2026-12-12T08:28:38Z",
                "jobs": [{"startedAt": "2026-12-12T07:58:32Z", "completedAt": "2026-12-12T08:28:37Z",
                          "name": "Build and test", "conclusion": "success"}]}
        result = report.run_summary(data)
        self.assertIn("25s", result)
        self.assertIn("1805s", result)
        self.assertIn("1831s", result)

    def test_comparison_includes_early_boot_time(self):
        import datetime
        start = int(datetime.datetime(2026, 12, 14, 7, 30).timestamp())
        lines = ["Test Suite 'All tests' started at 2026-12-14 07:30:25.600."]
        stages = [f"boot {start} {start+2} 0", f"build {start+2} {start+17} 0",
                  f"test {start+20} {start+40} 0"]
        self.assertIn("25.6s", report.stage_summary(stages, lines))

    def test_incomplete_bundle_cannot_pass_full_gate(self):
        import contextlib
        import io
        import json
        import tempfile
        from unittest.mock import patch

        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "BitChord.xcresult").mkdir()
            nodes = [{"nodeType": "Unit test bundle", "name": "BitChordTests", "children": [
                {"nodeType": "Test Case", "nodeIdentifier": "Example/testA()", "result": "Passed"}
            ]}]
            output = io.StringIO()
            with patch.dict(report.os.environ, RUNNER_TEMP=directory, TEST_OUTCOME="success"), \
                    patch.object(report.subprocess, "check_output", return_value=json.dumps({"testNodes": nodes})), \
                    patch.object(report.sys, "argv", ["test_report.py"]), contextlib.redirect_stdout(output):
                self.assertEqual(report.main(), 1)
            self.assertIn("Missing test targets", output.getvalue())
            self.assertIn("LyricsTests", output.getvalue())

    def test_cancelled_job_does_not_emit_negative_runner_time(self):
        data = {"createdAt": "2026-12-12T07:58:07Z", "updatedAt": "2026-12-12T08:28:38Z",
                "jobs": [{"startedAt": "2026-12-12T07:58:32Z", "completedAt": "0001-01-01T00:00:00Z",
                          "name": "Cancelled", "conclusion": "cancelled"}]}
        self.assertIn("Cancelled | cancelled | 25s | —", report.run_summary(data))

    def test_same_count_skip_swap_changes_only_skip_digest(self):
        cases = {"A/Clock/testOne": "Skipped", "A/Clock/testTwo": "Passed"}
        swapped = {"A/Clock/testOne": "Passed", "A/Clock/testTwo": "Skipped"}
        ids, skipped = report.digests(cases)
        other_ids, other_skipped = report.digests(swapped)
        self.assertEqual(ids, other_ids)
        self.assertNotEqual(skipped, other_skipped)

    def test_incomplete_attempt_log_is_explicit(self):
        cases = {"A/Clock/testOne": "Skipped", "A/Clock/testTwo": "Passed"}
        records = {"A/Clock/testTwo": ["failed", "passed"]}
        self.assertIn("incomplete", report.attempt_warning(cases, records))
        records["A/Clock/testOne"] = ["skipped"]
        self.assertEqual(report.attempt_warning(cases, records), "")
        records["A/Clock/testOne"] = ["passed"]
        self.assertIn("inconsistent", report.attempt_warning(cases, records))
