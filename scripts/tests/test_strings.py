import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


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
