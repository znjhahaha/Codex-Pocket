"""Synthetic ELF fixtures, ephemeral test keys. No network or device."""
import base64
import copy
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import package_agent
import package_phone_engine as engine
from test_fetch_official import elf


def fixture(root):
    abi = "arm64-v8a"
    lock = copy.deepcopy(package_agent.official.LOCK)
    target = root / "target/aarch64-unknown-linux-musl/release"
    target.mkdir(parents=True)
    for name in package_agent.FILES.values():
        (target / name).write_bytes(elf() + name.encode())
    package_agent.stage(root / "target", root, "1.0.9", [abi])
    for name in ("codex", "codex-code-mode-host"):
        component = lock["components"][name]
        file = root / "jniLibs" / abi / component["packaged"]
        file.write_bytes(elf() + name.encode())
        component["assets"][abi]["binary_sha256"] = engine.digest(file)
    return dict(staged=root, output=root / "feed", abi=abi, base="https://engine.invalid/release",
                rootfs="ubuntu", minimum=99, serial=41, notes="Fixture notes",
                key=engine.ec.generate_private_key(engine.ec.SECP256R1()), lock=lock)


class PackageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.args = fixture(Path(self.tmp.name))

    def test_only_engine_and_bound_signature(self):
        payload = engine.package(**self.args)
        folder = self.args["output"]
        with zipfile.ZipFile(next(folder.glob("*.zip"))) as archive:
            self.assertEqual(set(engine.RUNTIME), set(archive.namelist()))
        envelope = json.loads((folder / "engine-arm64-v8a.json").read_text())
        data = base64.b64decode(envelope["payload"])
        self.assertEqual(json.loads(data), payload)
        self.args["key"].public_key().verify(base64.b64decode(envelope["signature"]), data,
                                               engine.ec.ECDSA(engine.hashes.SHA256()))
        with self.assertRaises(FileExistsError):
            engine.package(**self.args)

    def test_helper_mismatch(self):
        with (self.args["staged"] / "jniLibs/arm64-v8a/libpocket-agent.so").open("ab") as stream:
            stream.write(b"changed")
        with self.assertRaisesRegex(ValueError, "inventory"):
            engine.package(**self.args)

    def test_component_mismatch(self):
        with (self.args["staged"] / "jniLibs/arm64-v8a/libcodex-code-mode-host.so").open("ab") as stream:
            stream.write(b"changed")
        with self.assertRaisesRegex(ValueError, "component"):
            engine.package(**self.args)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--fixture":
        engine.package(**fixture(Path(sys.argv[2])))
    else:
        unittest.main()
