import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

spec = importlib.util.spec_from_file_location("runtime", Path(__file__).with_name("stage-linux-runtime.py"))
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.key = Ed25519PrivateKey.generate()
        self.public = self.key.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)
        self.source = self.root / "bundles"
        for arch, machine in runtime.ARCHITECTURES.items():
            folder = self.source / arch
            folder.mkdir(parents=True)
            entries = []
            for name in ("pocket-agent", "pocket-runtime-host"):
                data = bytearray(64)
                data[:6] = b"\x7fELF\x02\x01"
                data[18:20] = machine.to_bytes(2, "little")
                (folder / name).write_bytes(data)
                entries.append({"path": name, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
            self.manifest(folder, {"schema": 1, "product": "Codex Pocket", "version": "1.0.0", "architecture": arch, "files": entries})

    def manifest(self, folder, value):
        data = json.dumps(value).encode()
        (folder / "runtime-manifest.json").write_bytes(data)
        (folder / "runtime-manifest.sig").write_bytes(base64.b64encode(self.key.sign(data)))

    def test_valid_signed_bundle_stages_both_architectures(self):
        destination = self.root / "out"
        self.assertEqual(runtime.stage(self.source, destination, self.public), {a: "1.0.0" for a in runtime.ARCHITECTURES})
        self.assertEqual(len(list(destination.rglob("*"))), 10)

    def test_corrupt_binary_preserves_existing_resources(self):
        destination = self.root / "out"
        runtime.stage(self.source, destination, self.public)
        (self.source / "aarch64/pocket-agent").write_bytes(b"corrupt")
        with self.assertRaises(ValueError):
            runtime.stage(self.source, destination, self.public)
        self.assertEqual((destination / "aarch64/pocket-agent").stat().st_size, 64)

    def test_untrusted_signing_key_is_rejected(self):
        with self.assertRaises(Exception):
            runtime.stage(self.source, self.root / "out")
        self.assertFalse((self.root / "out").exists())

    def test_release_rejects_old_signed_host(self):
        with self.assertRaisesRegex(ValueError, "version 1.0.1"):
            runtime.stage(self.source, self.root / "out", self.public, required_version="1.0.1")
        self.assertFalse((self.root / "out").exists())

    def test_signed_traversal_path_is_rejected(self):
        folder = self.source / "aarch64"
        value = json.loads((folder / "runtime-manifest.json").read_bytes())
        value["files"][0]["path"] = "../../outside"
        self.manifest(folder, value)
        with self.assertRaises(ValueError):
            runtime.stage(self.source, self.root / "out", self.public)

    def test_archive_paths_are_not_extracted(self):
        archive = self.root / "input.zip"
        with zipfile.ZipFile(archive, "w") as output:
            output.writestr("linux-runtime/../../escape", b"bad")
        with self.assertRaises(ValueError):
            runtime.stage(archive, self.root / "out", self.public)
        self.assertFalse((self.root / "escape").exists())

    def test_apk_reads_only_runtime_payload(self):
        archive = self.root / "input.apk"
        with zipfile.ZipFile(archive, "w") as output:
            output.writestr("unrelated.txt", b"ignored")
            for path in self.source.rglob("*"):
                if path.is_file():
                    output.write(path, "assets/linux-runtime/" + path.relative_to(self.source).as_posix())
        runtime.stage(archive, self.root / "out", self.public)
        self.assertFalse((self.root / "out/unrelated.txt").exists())


if __name__ == "__main__":
    unittest.main()
