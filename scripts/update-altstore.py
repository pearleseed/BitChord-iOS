"""Refresh source.json using GitHub's latest stable release and its signed IPA (macOS)."""

import hashlib
import json
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "source.json"


def number(value):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", value):
        raise ValueError("Expected a numeric BitChord version or build")
    parts = list(map(int, value.split(".")))
    return tuple(parts + [0] * (3 - len(parts)))


def inspect_ipa(ipa, executable):
    privacy = {}
    entitlements = set()
    with zipfile.ZipFile(ipa) as archive:
        roots = [n for n in archive.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info.plist", n)]
        if len(roots) != 1:
            raise ValueError("Expected one app in Payload")
        root = roots[0].removesuffix("Info.plist")
        extensions = [n for n in archive.namelist()
                      if n.startswith(root + "PlugIns/") and n.endswith(".appex/Info.plist")]
        for name in roots + extensions:
            info = plistlib.loads(archive.read(name))
            if name == roots[0]:
                app = info
            privacy.update({k: v for k, v in info.items() if k.endswith("UsageDescription")})
            # Read only the signed binary, never extract archive paths or run the app.
            executable.write_bytes(archive.read(name.removesuffix("Info.plist") + info["CFBundleExecutable"]))
            data = subprocess.check_output(
                ["codesign", "-d", "--entitlements", "-", "--xml", str(executable)]
            )
            if data:
                entitlements.update(plistlib.loads(data))
    entitlements -= {"application-identifier", "com.apple.developer.team-identifier"}
    return app, {"entitlements": sorted(entitlements), "privacy": privacy}


def update(source, release, directory):
    if release["draft"] or release["prerelease"]:
        raise ValueError("Expected a stable release")
    assets = [a for a in release["assets"] if a["name"].lower().endswith(".ipa")]
    if len(assets) != 1 or assets[0]["state"] != "uploaded":
        raise ValueError("Attach one complete IPA to the release, then rerun the workflow")
    asset = assets[0]
    url = asset["browser_download_url"]
    if not url.startswith(source["website"] + "/releases/download/"):
        raise ValueError("Unexpected IPA repository")
    ipa = directory / "release.ipa"
    subprocess.run(["curl", "-fsSL", "--retry", "3", "--proto", "=https", "-o", str(ipa), url],
                   check=True)
    if ipa.stat().st_size != asset["size"] or "sha256:" + hashlib.sha256(ipa.read_bytes()).hexdigest() != asset["digest"]:
        raise ValueError("IPA size or checksum mismatch")
    info, permissions = inspect_ipa(ipa, directory / "binary")
    app, = source["apps"]
    if info["CFBundleIdentifier"] != app["bundleIdentifier"]:
        raise ValueError("IPA bundle identifier does not match the source")

    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    versions = app["versions"]
    current = versions[0]
    key = number(version), number(build)
    if key < (number(current["version"]), number(current.get("buildVersion", "0"))):
        raise ValueError("Refusing to downgrade the AltStore source")
    # The original 1.1.0 entry had no build number. Upgrade it in place.
    same = current["version"] == version and (
        current.get("buildVersion") == build or
        ("buildVersion" not in current and current["downloadURL"] == url)
    )
    if not same:
        versions.insert(0, {"localizedDescription": (release.get("body") or "").strip()[:2000]
                            or f"BitChord {version} ({build})"})
    versions[0].update(version=version, buildVersion=build, date=release["published_at"],
                       downloadURL=url, size=asset["size"], minOSVersion=info["MinimumOSVersion"])
    app["appPermissions"] = permissions
    print(f"Verified BitChord {version} ({build}), {asset['size']} bytes")


if __name__ == "__main__":
    source = json.loads(SOURCE.read_text())
    with tempfile.TemporaryDirectory() as tmp:
        update(source, json.loads(Path(sys.argv[1]).read_text()), Path(tmp))
    SOURCE.write_text(json.dumps(source, indent=2, ensure_ascii=False) + "\n")
