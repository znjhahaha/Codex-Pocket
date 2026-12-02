"""Check the mounted preview and start its manager from a copy, as a tester would."""
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time

from manifest import REQUIRED, inventory


def verify_payload(app, version, build):
    contents = app / "Contents"
    runtime = contents / "Resources/runtime"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    if (info["CFBundleIdentifier"], info["CFBundleShortVersionString"]) != ("dev.codexpocket.desktop.preview", version):
        raise ValueError("Incorrect preview app identity or version")
    if any(key.startswith("SU") for key in info) or (contents / "Frameworks/Sparkle.framework").exists():
        raise ValueError("Preview has an updater")
    login = plistlib.loads((contents / "Library/LaunchAgents/dev.codexpocket.login.plist").read_bytes())
    if login["Label"] != "dev.codexpocket.desktop.preview.login":
        raise ValueError("Preview login item shares the official identifier")
    manifest = (runtime / "runtime-manifest.json").read_bytes()
    if json.loads(manifest) != inventory(runtime, version, build):
        raise ValueError("Mounted runtime differs from its installed-generation inventory")
    binaries = [contents / "MacOS" / name for name in ("pocket-desktop", "pocket-login", "pocket-login-helper")]
    binaries += [runtime / name for name in sorted(REQUIRED - {"P2P-THIRD-PARTY.txt"})]
    if (runtime / "cloudflared").exists():
        binaries.append(runtime / "cloudflared")
    for path in binaries:
        if not os.access(path, os.X_OK) or path.is_symlink():
            raise ValueError(f"Missing executable in mounted app: {path}")
        subprocess.run(["lipo", path, "-verify_arch", "arm64"], check=True)
        subprocess.run(["codesign", "--verify", "--strict", path], check=True)
        signature = subprocess.check_output(["codesign", "-dv", path], stderr=subprocess.STDOUT, text=True)
        if "Signature=adhoc" not in signature.splitlines():
            raise ValueError(f"Expected ad-hoc signature: {path}")
    for binary in ("pocket-supervisor", "pocket-agent"):
        reported = json.loads(subprocess.check_output([runtime / binary, "--build-info"], timeout=10))
        if reported != {"version": version, "buildId": build}:
            raise ValueError(f"{binary} reports a different build: {reported}")
    # dyld must resolve libdatachannel from its packaged neighbour.
    adapter = ctypes.CDLL(str(runtime / "libpocket-p2p.dylib"))
    adapter.p2p_status.argtypes = [ctypes.c_uint64]
    if adapter.p2p_status(0) != 4:  # P2P_END for an absent peer in pocket_p2p.h
        raise ValueError("Unexpected packaged P2P status for an absent peer")
    print(f"Mounted {app.name}: {len(binaries)} ARM64 binaries verified; P2P adapter loaded; build {build}", flush=True)
    seal = subprocess.check_output(["/usr/bin/codesign", "-dv", "--verbose=3", app],
                                   stderr=subprocess.STDOUT, text=True)
    cdhash = re.search(r"^CDHash=([0-9a-f]{40})$", seal, re.MULTILINE)
    if not cdhash:
        raise ValueError("Mounted preview has no code directory hash")
    return hashlib.sha256(manifest).hexdigest(), cdhash[1]


def check_install(root, generation, app, cdhash):
    record = json.loads((root / "desktop-install.json").read_bytes())
    manager = json.loads((root / "macos-manager.json").read_bytes())
    if (record.get("installRoot"), record.get("stateDirectory"), record.get("generation")) != (
            str(root), str(root / "agent"), generation) or Path(manager["bundle"]).resolve() != app.resolve():
        raise ValueError("Preview installation does not refer to the tested app and generation")
    if manager.get("cdhash") != cdhash:
        raise ValueError("Relaunch record differs from the mounted app signature")
    return root / "bin" / generation / "pocket-agent"


def exercise_manager(mounted, work, generation, cdhash):
    import pwd
    support = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve() / "Library/Application Support"
    root = support / "CodexPocketPreview"
    if root.exists() or (support / "CodexPocket").exists():
        raise RuntimeError("Run the first-launch check in a fresh runner account")
    copied = work / mounted.name
    subprocess.run(["ditto", mounted, copied], check=True)
    manager_log = work / "manager.log"
    env = os.environ.copy()
    env.pop("POCKET_MACOS_PREVIEW", None)  # A tester launches without any build environment.
    with manager_log.open("wb") as log:
        manager = subprocess.Popen([copied / "Contents/MacOS/pocket-desktop"], stdout=log, stderr=log, env=env)
        try:
            deadline = time.monotonic() + 90
            while time.monotonic() < deadline:
                if manager.poll() is not None:
                    raise RuntimeError(f"Manager exited {manager.returncode}; see {manager_log}")
                if (root / "desktop-install.json").is_file():
                    agent = check_install(root, generation, copied, cdhash)
                    try:
                        status = subprocess.run([agent, "health", "--state", root / "agent", "--json"],
                                                capture_output=True, timeout=6)
                    except subprocess.TimeoutExpired:
                        continue
                    if status.returncode == 0:
                        result = json.loads(status.stdout)
                        if result.get("protocol") != 1 or result.get("helperRuntime", {}).get("generation") != generation:
                            raise ValueError("Health reports a different protocol or installed generation")
                        config = json.loads((root / "agent/config.json").read_bytes())
                        if config.get("runtimeDirectories") != [str(root / "runtimes")] or (support / "CodexPocket").exists():
                            raise ValueError("Preview startup used another installation's directories")
                        print(f"Preview manager started and installed generation {generation}; helper answered authenticated health", flush=True)
                        return
                time.sleep(1)
            raise RuntimeError(f"Manager did not prepare a healthy preview backend within 90s; see {manager_log}")
        finally:
            if manager.poll() is None:
                manager.terminate()
                try:
                    manager.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    manager.kill()
                    manager.wait()


if __name__ == "__main__":
    app_path, work_path, package_version, build_id = sys.argv[1:]
    mounted = Path(app_path)
    generation, cdhash = verify_payload(mounted, package_version, build_id)
    exercise_manager(mounted, Path(work_path), generation, cdhash)
