import json
import tempfile
import unittest
from pathlib import Path
from manifest import REQUIRED, inventory


class PayloadTests(unittest.TestCase):
    def test_real_inventory_binds_component_bytes(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            for name in REQUIRED:
                (folder / name).write_bytes(name.encode())
            before = inventory(folder, "1.0.0", "fixture")
            (folder / "pocket-agent").write_bytes(b"changed")
            after = inventory(folder, "1.0.0", "fixture")
            self.assertNotEqual(before, after)
            self.assertEqual(len(after["files"]), len(REQUIRED))
            self.assertEqual(json.loads(json.dumps(after))["product"], "Codex Pocket")

    def test_missing_native_libraries_never_produce_a_release(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            for name in REQUIRED - {"libpocket-p2p.dylib"}:
                (folder / name).write_bytes(b"fixture")
            with self.assertRaises(ValueError):
                inventory(folder, "1.0.0", "fixture")

    def test_version_and_non_regular_payloads_are_refused(self):
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            for name in REQUIRED:
                (folder / name).write_bytes(b"fixture")
            with self.assertRaises(ValueError):
                inventory(folder, "1.0", "fixture")
            (folder / "unexpected").mkdir()
            with self.assertRaises(ValueError):
                inventory(folder, "1.0.0", "fixture")


if __name__ == "__main__":
    unittest.main()
