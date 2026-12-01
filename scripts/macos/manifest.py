"""Build a signed-bundle inventory. Refuse missing native payloads and symlinks."""
import hashlib
import json
import re
import sys
from pathlib import Path

REQUIRED = {"pocket-agent", "pocket-supervisor", "pocket-upgrade", "pocket-bridge", "pocket-launcher",
            "pocket-runtime-host", "libpocket-p2p.dylib", "libdatachannel.dylib", "P2P-THIRD-PARTY.txt"}


def inventory(folder, version, build_id):
    if not re.fullmatch(r"\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?", version):
        raise ValueError("Three-component version required")
    entries = []
    for path in sorted(folder.iterdir()):
        if path.name == "runtime-manifest.json":
            continue
        if not path.is_file() or path.is_symlink() or not re.fullmatch(r"[A-Za-z0-9_.-]+", path.name):
            raise ValueError("Payload must contain only regular flat files")
        content = path.read_bytes()
        if not content:
            raise ValueError("Empty payload component")
        entries.append({"path": path.name, "bytes": len(content), "sha256": hashlib.sha256(content).hexdigest()})
    if not REQUIRED.issubset({entry["path"] for entry in entries}):
        raise ValueError("Incomplete native macOS payload")
    return {"schema": 1, "product": "Codex Pocket", "version": version, "buildId": build_id, "files": entries}


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    data = inventory(folder, sys.argv[2], sys.argv[3])
    (folder / "runtime-manifest.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
