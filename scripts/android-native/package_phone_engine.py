"""Package the five staged engine files without the Linux image. Offline QA only."""
import argparse
import base64
import hashlib
import json
import re
import tempfile
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec

from package_agent import MANIFEST, FILES, official
from package_on_demand import RUNTIME


def digest(path):
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def package(staged: Path, output: Path, abi: str, base: str, rootfs: str, minimum: int,
            serial: int, notes: str, key, lock=official.LOCK):
    url = urlsplit(base)
    if url.scheme != "https" or not url.hostname or url.username is not None or url.query or url.fragment:
        raise ValueError("Use an HTTPS asset directory")
    if not isinstance(key, ec.EllipticCurvePrivateKey) or key.curve.name != "secp256r1":
        raise ValueError("Expected a QA ECDSA P-256 key")
    if (abi not in lock["abis"] or not 1 <= minimum <= 2147483647 or not 1 <= serial <= 2**63-1
            or not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9._-]{0,95}", rootfs)
            or not notes.strip() or len(notes) > 4096):
        raise ValueError("Invalid release metadata")
    target = lock["abis"][abi]
    folder = staged / "jniLibs" / abi
    files = {}
    for name in RUNTIME:
        path = folder / name
        if not path.is_file() or path.is_symlink():
            raise ValueError("Missing regular file: " + name)
        if name != MANIFEST:
            official.inspect_static_elf(path, target["machine"], target["require_16k_pages"])
        files[name] = digest(path)
    for name in ("codex", "codex-code-mode-host"):
        component = lock["components"][name]
        if files[component["packaged"]] != component["assets"][abi]["binary_sha256"]:
            raise ValueError("Official Codex component differs from lock")
    inventory = json.loads((folder / MANIFEST).read_bytes())
    if (inventory["schema"] != 1 or inventory["product"] != "Codex Pocket"
            or inventory["architecture"] != target["triple"].split("-")[0]
            or not re.fullmatch(r"[0-9][A-Za-z0-9.+_-]{0,95}", inventory["version"])
            or {f["path"]: (f["sha256"], f["bytes"]) for f in inventory["files"]}
            != {name: (files[name], (folder / name).stat().st_size) for name in FILES}):
        raise ValueError("Helper and runtime host do not match the inventory")
    if output.exists():
        raise FileExistsError(output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        result = Path(temporary) / "engine"
        result.mkdir()
        archive = result / f"phone-engine-{serial}-{abi}.zip"
        with zipfile.ZipFile(archive, "x", zipfile.ZIP_DEFLATED) as bundle:
            for name in RUNTIME:
                bundle.write(folder / name, name)
        payload = {
            "schema": 1, "product": "codex-pocket-phone-engine", "abi": abi,
            "minimumClient": minimum, "serial": serial, "protocol": 1, "rootfsRevision": rootfs,
            "revision": f"engine-{serial}", "codex": lock["codex"]["version"], "agent": inventory["version"],
            "notes": notes, "files": files, "archiveBytes": archive.stat().st_size,
            "archiveSha256": digest(archive), "entryCount": len(files),
            "unpackedBytes": sum((folder / name).stat().st_size for name in files),
            "executables": [name for name in files if name != MANIFEST], "links": [],
            "url": base.rstrip("/") + "/" + archive.name,
        }
        raw = json.dumps(payload, separators=(",", ":"), ensure_ascii=False).encode()
        signature = key.sign(raw, ec.ECDSA(hashes.SHA256()))
        encode = lambda value: base64.b64encode(value).decode("ascii")
        index = result / f"engine-{abi}.json"
        index.write_text(json.dumps({"payload": encode(raw), "signature": encode(signature)}), encoding="utf-8")
        der = key.public_key().public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
        (result / "engine-feed.json").write_text(json.dumps({
            "schema": 1, "publicKey": encode(der), "url": base.rstrip("/") + "/" + index.name
        }), encoding="utf-8")
        result.rename(output)
    return payload


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("staged", "output", "notes", "qa-key"):
        parser.add_argument("--" + name, type=Path, required=True)
    for name in ("abi", "base", "rootfs"):
        parser.add_argument("--" + name, required=True)
    for name in ("minimum", "serial"):
        parser.add_argument("--" + name, type=int, required=True)
    args = parser.parse_args()
    signing_key = serialization.load_pem_private_key(args.qa_key.read_bytes(), password=None)
    package(args.staged, args.output, args.abi, args.base, args.rootfs, args.minimum, args.serial,
            args.notes.read_text(encoding="utf-8"), signing_key)
