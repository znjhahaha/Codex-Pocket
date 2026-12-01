"""Validate signed Linux hosts, then stage data resources for the iPhone app.

Accepts an Android APK, a bundle ZIP, or a local architecture directory tree.
Only the four named files are read; archive paths are never extracted.
"""
import argparse
import base64
import hashlib
import json
from pathlib import Path
import stat
import tempfile
import zipfile

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey

PUBLIC_KEY = base64.b64decode("BYQSPxB4SIYDiqclmPaERfItHjDK4FP63vncq8usSgQ=")
ARCHITECTURES = {"x86_64": 62, "aarch64": 183}
LIMITS = {"runtime-manifest.json": 65536, "runtime-manifest.sig": 256,
          "pocket-agent": 128 * 1024 * 1024, "pocket-runtime-host": 128 * 1024 * 1024}


def validate(files, architecture, public_key=PUBLIC_KEY):
    manifest = files["runtime-manifest.json"]
    signature = base64.b64decode(files["runtime-manifest.sig"].strip(), validate=True)
    Ed25519PublicKey.from_public_bytes(public_key).verify(signature, manifest)
    value = json.loads(manifest)
    if (value.get("schema") != 1 or value.get("product") != "Codex Pocket"
            or value.get("architecture") != architecture):
        raise ValueError("Runtime identity or architecture differs")
    entries = value.get("files", [])
    if len(entries) != 2 or {x.get("path") for x in entries} != {"pocket-agent", "pocket-runtime-host"}:
        raise ValueError("Runtime manifest contains unexpected paths")
    for entry in entries:
        data = files[entry["path"]]
        if entry.get("bytes") != len(data) or entry.get("sha256") != hashlib.sha256(data).hexdigest():
            raise ValueError("Runtime differs from signed manifest")
        if (len(data) < 20 or data[:6] != b"\x7fELF\x02\x01"
                or int.from_bytes(data[18:20], "little") != ARCHITECTURES[architecture]):
            raise ValueError("Runtime ELF architecture differs")
    return value


def read_bundles(source, public_key=PUBLIC_KEY):
    source = Path(source)
    bundles = {}
    archive = None if source.is_dir() else zipfile.ZipFile(source)
    try:
        if archive:
            names = archive.namelist()
            if len(names) != len(set(names)):
                raise ValueError("Archive has duplicate names")
            prefix = "assets/linux-runtime/" if source.suffix.lower() == ".apk" else "linux-runtime/"
            allowed = {f"{prefix}{arch}/{name}" for arch in ARCHITECTURES for name in LIMITS}
            for name in names:
                if name.startswith(prefix) and not name.endswith("/") and name not in allowed:
                    raise ValueError("Unexpected runtime archive path")
        for architecture in ARCHITECTURES:
            files = {}
            for name, limit in LIMITS.items():
                if archive:
                    info = archive.getinfo(f"{prefix}{architecture}/{name}")
                    if stat.S_ISLNK(info.external_attr >> 16) or not 0 < info.file_size <= limit:
                        raise ValueError("Unsafe runtime archive entry")
                    data = archive.read(info)
                else:
                    directory = source / architecture
                    path = directory / name
                    if source.is_symlink() or directory.is_symlink() or path.is_symlink() or not path.is_file():
                        raise ValueError("Runtime input must be regular files")
                    if not 0 < path.stat().st_size <= limit:
                        raise ValueError("Invalid runtime size")
                    data = path.read_bytes()
                if not 0 < len(data) <= limit:
                    raise ValueError("Invalid runtime size")
                files[name] = data
            metadata = validate(files, architecture, public_key)
            bundles[architecture] = (files, metadata)
    finally:
        if archive:
            archive.close()
    return bundles


def stage(source, output, public_key=PUBLIC_KEY, required_version=None):
    # Validate both architectures before creating or replacing any resources.
    bundles = read_bundles(source, public_key)
    if required_version and any(metadata["version"] != required_version for _, metadata in bundles.values()):
        raise ValueError(f"Release requires signed Linux hosts at version {required_version}")
    output = Path(output)
    if output.is_symlink():
        raise ValueError("Refusing a linked output directory")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".linux-runtime-", dir=output.parent) as scratch:
        staged = Path(scratch) / "LinuxRuntimes"
        staged.mkdir()
        for architecture, (files, _) in bundles.items():
            directory = staged / architecture
            directory.mkdir()
            for name, data in files.items():
                (directory / name).write_bytes(data)
        # Refuse user content at the generated destination; preserve it on error.
        if output.exists():
            expected = {Path(a) / n for a in ARCHITECTURES for n in LIMITS}
            for path in output.rglob("*"):
                if path.is_symlink() or (path.is_file() and path.relative_to(output) not in expected):
                    raise ValueError("Output contains non-generated content")
            output.rename(Path(scratch) / "previous")
        staged.rename(output)
    return {a: metadata["version"] for a, (_, metadata) in bundles.items()}


def main():
    root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=root / "apple/RuntimeBundles/linux-runtime.zip")
    parser.add_argument("--output", type=Path, default=root / "apple/ios/Resources/LinuxRuntimes")
    parser.add_argument("--required-version", help="Fail before staging when a release's host version differs")
    args = parser.parse_args()
    versions = stage(args.input, args.output, required_version=args.required_version)
    print("Verified and staged: " + ", ".join(f"{arch} {version}" for arch, version in versions.items()))


if __name__ == "__main__":
    main()
