import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from info import bundle_info

spec = importlib.util.spec_from_file_location("preview", Path(__file__).with_name("verify-preview.py"))
preview = importlib.util.module_from_spec(spec)
spec.loader.exec_module(preview)


class PreviewTests(unittest.TestCase):
    def test_preview_has_distinct_identity_and_no_feed_even_in_release_environment(self):
        with patch.dict(os.environ, {"POCKET_SPARKLE_FEED_URL": "https://updates.example.test/feed",
                                     "POCKET_SPARKLE_PUBLIC_KEY": "test-public-key"}, clear=True):
            info = bundle_info("1.0.1", preview=True)
            self.assertEqual("dev.codexpocket.desktop.preview", info["CFBundleIdentifier"])
            self.assertFalse(any(key.startswith("SU") for key in info))
            official = bundle_info("1.0.1")
            self.assertEqual("dev.codexpocket.desktop", official["CFBundleIdentifier"])
            self.assertEqual("test-public-key", official["SUPublicEDKey"])
            self.assertEqual("https://updates.example.test/feed", official["SUFeedURL"])
            self.assertTrue(official["SUVerifyUpdateBeforeExtraction"])

    def test_official_metadata_requires_update_credentials(self):
        with patch.dict(os.environ, {}, clear=True), self.assertRaises(KeyError):
            bundle_info("1.0.1")

    def test_acceptance_matches_installed_generation_and_source_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "Preview.app"
            record = {"stateDirectory": str(root / "agent"), "installRoot": str(root), "generation": "candidate"}
            (root / "desktop-install.json").write_text(json.dumps(record))
            (root / "macos-manager.json").write_text(json.dumps({"bundle": str(app), "cdhash": "a" * 40}))
            self.assertEqual(root / "bin/candidate/pocket-agent", preview.check_install(root, "candidate", app, "a" * 40))
            with self.assertRaises(ValueError):
                preview.check_install(root, "previous", app, "a" * 40)
            with self.assertRaises(ValueError):
                preview.check_install(root, "candidate", root / "Other.app", "a" * 40)
            with self.assertRaises(ValueError):
                preview.check_install(root, "candidate", app, "b" * 40)
