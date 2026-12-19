import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

SHIPPED_LOCALES = [
    "de", "en", "es", "fr", "he", "hi", "id", "it",
    "ja", "pl", "pt", "ru", "th", "tr", "vi", "zh-Hans",
]
CONTROL_CENTER_KEYS = [
    "widget_play_pause",
    "widget_control_play_pause_description",
    "widget_control_next_description",
    "widget_control_like_description",
]


def format_specifiers(text):
    return sorted(re.findall(r"%(?:\d+\$)?(?:lld|@|d|f|s)", text))


class CatalogImportTests(unittest.TestCase):
    def test_import_stages_translations_without_replacing_ios_resources(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / "scripts/convert-strings.py"
            script.parent.mkdir()
            shutil.copyfile(Path(__file__).resolve().parents[1] / "convert-strings.py", script)
            resources = root / "res"
            for locale in ["", "-de", "-es", "-fr", "-he", "-hi", "-id", "-it", "-ja",
                           "-pl", "-pt", "-ru", "-th", "-tr", "-vi", "-zh"]:
                folder = resources / ("values" + locale)
                folder.mkdir(parents=True)
                (folder / "strings.xml").write_text(
                    '<resources><string name="track">Track %1$s</string></resources>'
                )
            subprocess.run([sys.executable, script, resources], check=True, capture_output=True)
            result = json.loads((root / "build/localization/Localizable.xcstrings").read_text())
            locales = result["strings"]["track"]["localizations"]
            self.assertEqual(len(locales), 16)
            self.assertEqual(locales["vi"]["stringUnit"]["value"], "Track %1$@")
            self.assertFalse((root / "App").exists())

    def test_browse_and_control_center_catalogs_cover_all_shipped_locales(self):
        repo_root = Path(__file__).resolve().parents[2]
        browse = json.loads((repo_root / "App/BitChord/Features/Browse/Browse.xcstrings").read_text(encoding="utf-8"))
        browse_strings = browse["strings"]
        self.assertEqual(len(browse_strings), 42)
        for key, entry in browse_strings.items():
            locs = entry["localizations"]
            self.assertEqual(sorted(locs.keys()), SHIPPED_LOCALES, key)
            expected_specs = format_specifiers(locs["en"]["stringUnit"]["value"])
            for locale in SHIPPED_LOCALES:
                unit = locs[locale]["stringUnit"]
                self.assertEqual(unit["state"], "translated", f"{key}:{locale}")
                self.assertTrue(unit["value"].strip(), f"{key}:{locale}")
                self.assertEqual(format_specifiers(unit["value"]), expected_specs, f"{key}:{locale}")

        localizable = json.loads(
            (repo_root / "App/BitChord/Resources/Localizable.xcstrings").read_text(encoding="utf-8")
        )["strings"]
        for key in CONTROL_CENTER_KEYS:
            self.assertIn(key, localizable)
            locs = localizable[key]["localizations"]
            self.assertEqual(sorted(locs.keys()), SHIPPED_LOCALES, key)
            for locale in SHIPPED_LOCALES:
                unit = locs[locale]["stringUnit"]
                self.assertEqual(unit["state"], "translated", f"{key}:{locale}")
                self.assertTrue(unit["value"].strip(), f"{key}:{locale}")
