import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import focus_tests as focus


class FocusTests(unittest.TestCase):
    def test_one_command_per_batch(self):
        command = focus.command("sim", ["AppTests/Feed", "AppTests/Search"])
        self.assertEqual(command, ["scripts/sim-test.sh", "-only-testing:AppTests/Feed",
                                   "-only-testing:AppTests/Search"])
        command = focus.command("kit", ["ATests/Feed", "BTests/Queue/testNext"])
        self.assertEqual(command[:2], ["scripts/kit-test.sh", "--filter"])
        self.assertRegex("ATests.Feed/testLoad", command[2])
        self.assertRegex("BTests.Queue/testNext", command[2])
        self.assertNotRegex("ATests.FeedMore/testLoad", command[2])
        self.assertNotRegex("BTests.Queue/testNextItem", command[2])

    def test_no_match_or_skipped_only_never_counts_as_verification(self):
        records = {"AppTests/Feed/testLoad": ["passed"], "AppTests/Live/testRemote": ["skipped"]}
        self.assertTrue(focus.verified(records, "AppTests/Feed"))
        self.assertFalse(focus.verified(records, "AppTests/Live"))
        self.assertFalse(focus.verified(records, "AppTests/Fe"))
        self.assertFalse(focus.verified({}, "AppTests"))

    def test_failure_survives_successful_retry(self):
        self.assertFalse(focus.verified({"AppTests/Feed/testLoad": ["failed", "passed"]}, "AppTests"))
