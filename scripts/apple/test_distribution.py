"""Signing and export checks using only synthetic profiles and update bytes."""
import base64
import datetime as dt
import importlib.util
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
