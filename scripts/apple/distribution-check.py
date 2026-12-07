"""Verify the joint release version or the final Sparkle update enclosure."""
import base64
import json
import os
from pathlib import Path
import re
import sys
import tomllib
import xml.etree.ElementTree as ET


def verify_version(version, root):
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ValueError("Expected a stable three-component version")
    lock = json.loads((root / "desktop/package-lock.json").read_text(encoding="utf-8"))
    sources = {
        "Cargo.toml": tomllib.loads((root / "Cargo.toml").read_text())["workspace"]["package"]["version"],
        "desktop/Cargo.toml": tomllib.loads((root / "desktop/Cargo.toml").read_text())["workspace"]["package"]["version"],
        "desktop/package.json": json.loads((root / "desktop/package.json").read_text())["version"],
        "desktop/package-lock.json": lock["version"],
        "desktop/package-lock.json packages root": lock["packages"][""]["version"],
        "desktop/src-tauri/tauri.conf.json": json.loads((root / "desktop/src-tauri/tauri.conf.json").read_text())["version"],
        "crates/apple-client/Cargo.toml": tomllib.loads((root / "crates/apple-client/Cargo.toml").read_text())["package"]["version"],
        "crates/runtime-host/Cargo.toml": tomllib.loads((root / "crates/runtime-host/Cargo.toml").read_text())["package"]["version"],
        "apple/project.yml": re.search(r'(?m)^    MARKETING_VERSION: "([^"]+)"$', (root / "apple/project.yml").read_text(encoding="utf-8")).group(1),
        "android/app/build.gradle.kts": re.search(r'(?m)^\s+versionName = "([^"]+)"$', (root / "android/app/build.gradle.kts").read_text(encoding="utf-8")).group(1),
    }
    for source, actual in sources.items():
        if actual != version:
            raise ValueError(f"{source} reports {actual}, expected {version}")


def verify_appcast(version, feed, base, public_key):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    name = f"Codex-Pocket-{version}-arm64.dmg"
    ns = {"s": "http://www.andymatuschak.org/xml-namespaces/sparkle"}
    items = ET.parse(feed / "appcast.xml").findall("./channel/item")
    matches = [item for item in items if item.findtext("s:shortVersionString", namespaces=ns) == version]
    if len(matches) != 1:
        raise ValueError("Expected one update for the packaged marketing version")
    enclosure, = matches[0].findall("enclosure")
    data = (feed / name).read_bytes()
    if enclosure.get("url") != base.rstrip("/") + "/" + name or int(enclosure.get("length", -1)) != len(data):
        raise ValueError("Feed does not point to the packaged DMG")
    signature = base64.b64decode(enclosure.attrib["{" + ns["s"] + "}edSignature"], validate=True)
    Ed25519PublicKey.from_public_bytes(base64.b64decode(public_key, validate=True)).verify(signature, data)


if __name__ == "__main__":
    if sys.argv[1] == "version":
        verify_version(sys.argv[2], Path(__file__).resolve().parents[2])
    elif sys.argv[1] == "appcast":
        verify_appcast(sys.argv[2], Path(sys.argv[3]), os.environ["POCKET_UPDATE_BASE_URL"], os.environ["POCKET_SPARKLE_PUBLIC_KEY"])
    else:
        sys.exit("Use version VERSION or appcast VERSION FEED_DIRECTORY")
