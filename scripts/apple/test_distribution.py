"""Signing and export checks using only synthetic profiles and update bytes."""
import base64
import datetime as dt
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey


def module(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


ios = module("ios-distribution")
release = module("distribution-check")


class DistributionTests(unittest.TestCase):
    def test_joint_version_rejects_each_product_drifting_independently(self):
        files = {
            "Cargo.toml": '[workspace.package]\nversion = "1.0.4"\n',
            "desktop/Cargo.toml": '[workspace.package]\nversion = "1.0.4"\n',
            "crates/apple-client/Cargo.toml": '[package]\nversion = "1.0.4"\n',
            "crates/runtime-host/Cargo.toml": '[package]\nversion = "1.0.4"\n',
            "desktop/package.json": '{"version":"1.0.4"}',
            "desktop/package-lock.json": json.dumps({"version": "1.0.4", "packages": {"": {"version": "1.0.4"}}}),
            "desktop/src-tauri/tauri.conf.json": '{"version":"1.0.4"}',
            "apple/project.yml": 'settings:\n  base:\n    MARKETING_VERSION: "1.0.4"\n',
            "android/app/build.gradle.kts": 'android {\n    defaultConfig {\n        versionName = "1.0.4"\n    }\n}\n',
        }
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for name, body in files.items():
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(body, encoding="utf-8")
            release.verify_version("1.0.4", root)
            for name, body in files.items():
                with self.subTest(source=name):
                    (root / name).write_text(body.replace("1.0.4", "1.0.1", 1), encoding="utf-8")
                    with self.assertRaisesRegex(ValueError, "expected 1.0.4"):
                        release.verify_version("1.0.4", root)
                    (root / name).write_text(body, encoding="utf-8")
            lock = json.loads(files["desktop/package-lock.json"])
            lock["packages"][""]["version"] = "1.0.1"
            (root / "desktop/package-lock.json").write_text(json.dumps(lock), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "expected 1.0.4"):
                release.verify_version("1.0.4", root)

    def test_profiles_must_authorize_the_exact_app_and_extensions(self):
        for bundle in ios.TARGETS.values():
            entitlements = {"application-identifier": "PREFIX." + bundle, "com.apple.developer.team-identifier": "TEAM",
                            "com.apple.security.application-groups": [ios.GROUP], "aps-environment": "production"}
            profile = {"Entitlements": entitlements, "ApplicationIdentifierPrefix": ["PREFIX"], "TeamIdentifier": ["TEAM"],
                       "ExpirationDate": dt.datetime(2099, 1, 1), "UUID": "048398A6-7011-4FA4-9E0A-F1F9F56A83C9"}
            self.assertEqual(ios.check_profile(profile, bundle, "TEAM"), profile["UUID"])
            for different in [{"ProvisionedDevices": ["device"]}, {"ProvisionsAllDevices": True},
                              {"ExpirationDate": dt.datetime(2020, 1, 1)}, {"TeamIdentifier": ["OTHER"]},
                              {"Entitlements": dict(entitlements, **{"get-task-allow": True})},
                              {"Entitlements": dict(entitlements, **{"application-identifier": "PREFIX.*"})},
                              {"Entitlements": dict(entitlements, **{"com.apple.security.application-groups": []})}]:
                with self.assertRaises(ValueError):
                    ios.check_profile(dict(profile, **different), bundle, "TEAM")
            if bundle == ios.APP:
                with self.assertRaises(ValueError):
                    ios.check_entitlements(dict(entitlements, **{"aps-environment": "development"}), bundle, "TEAM", ["PREFIX"])

    def test_feed_binds_the_signed_dmg_and_versioned_asset_url(self):
        key = Ed25519PrivateKey.generate()
        public = base64.b64encode(key.public_key().public_bytes_raw()).decode()
        base = "https://updates.example.test/v1.0.1"
        version = "1.0.1"
        with tempfile.TemporaryDirectory() as tmp:
            feed = Path(tmp)
            dmg = feed / f"Codex-Pocket-{version}-arm64.dmg"
            dmg.write_bytes(b"fixture")
            sig = base64.b64encode(key.sign(dmg.read_bytes())).decode()
            body = (f'<rss xmlns:s="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>'
                    f'<s:shortVersionString>{version}</s:shortVersionString>'
                    f'<enclosure url="{base}/{dmg.name}" length="7" s:edSignature="{sig}"/>'
                    '</item></channel></rss>')
            (feed / "appcast.xml").write_text(body)
            release.verify_appcast(version, feed, base, public)
            with self.assertRaises(ValueError):
                release.verify_appcast(version, feed, base + "/wrong", public)
            dmg.write_bytes(b"changed")
            with self.assertRaises(InvalidSignature):
                release.verify_appcast(version, feed, base, public)
