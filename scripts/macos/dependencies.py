"""Reject release executables linked against build-machine/Homebrew libraries."""
import subprocess
import sys
from pathlib import Path

for path in Path(sys.argv[1]).rglob("*"):
    if not path.is_file() or path.is_symlink():
        continue
    kind = subprocess.check_output(["file", "-b", str(path)], text=True)
    if "Mach-O" not in kind:
        continue
    if "arm64" not in kind:
        raise SystemExit(f"Missing Apple Silicon architecture: {path}")
    lines = subprocess.check_output(["otool", "-L", str(path)], text=True).splitlines()[1:]
    for line in lines:
        library = line.strip().split(" (", 1)[0]
        if not library.startswith(("/usr/lib/", "/System/Library/", "@loader_path/", "@rpath/", "@executable_path/")):
            raise SystemExit(f"Unbundled dependency: {path.name}: {library}")
