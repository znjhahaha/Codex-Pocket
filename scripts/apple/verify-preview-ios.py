"""Check the device binaries and signed Linux resources unpacked from the preview IPA."""
import importlib.util
from pathlib import Path
import plistlib
import re
import subprocess
import sys

APP_ID = "dev.codexpocket.ios"
EXTENSIONS = {
    "PocketWidgets.appex": (APP_ID + ".widgets", "com.apple.widgetkit-extension"),
    "PocketShare.appex": (APP_ID + ".share", "com.apple.share-services"),
}


def verify_target(bundle, identifier, extension_point, version, build):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    required = {
        "CFBundleIdentifier": identifier,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "CFBundleSupportedPlatforms": ["iPhoneOS"],
        "CFBundlePackageType": "XPC!" if extension_point else "APPL",
        "PocketPreviewAppGroup": "group." + APP_ID,
    }
    for key, expected in required.items():
        if info.get(key) != expected:
            raise ValueError(f"{bundle.name}: {key} is {info.get(key)!r}, expected {expected!r}")
    if extension_point and info.get("NSExtension", {}).get("NSExtensionPointIdentifier") != extension_point:
        raise ValueError(f"Wrong extension point in {bundle.name}")
    if (bundle / "embedded.mobileprovision").exists() or (bundle / "_CodeSignature").exists():
        raise ValueError(f"Unexpected signing material in unsigned {bundle.name}")
    binary = bundle / info["CFBundleExecutable"]
    arch = subprocess.check_output(["xcrun", "lipo", "-archs", binary], text=True).strip()
    commands = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
    platforms = re.findall(r"(?m)^\s*platform\s+(\S+)\s*$", commands.lower())
    if arch != "arm64" or platforms != ["ios"]:
        raise ValueError(f"{bundle.name} must contain an arm64 iOS device executable\n{arch}\n{commands}")
    print(f"{identifier} {version} ({build}), arm64 iPhoneOS")


def verify(payload, version, build):
    app = payload / "CodexPocket.app"
    if set(payload.iterdir()) != {app} or {p.name for p in (app / "PlugIns").iterdir()} != set(EXTENSIONS):
        raise ValueError("Expected CodexPocket.app with PocketWidgets.appex and PocketShare.appex")
    verify_target(app, APP_ID, None, version, build)
    for name, (identifier, point) in EXTENSIONS.items():
        verify_target(app / "PlugIns" / name, identifier, point, version, build)
    spec = importlib.util.spec_from_file_location("runtime", Path(__file__).with_name("stage-linux-runtime.py"))
    runtime = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(runtime)
    for arch, (_, manifest) in runtime.read_bundles(app / "LinuxRuntimes").items():
        if manifest["version"] != version:
            raise ValueError(f"{arch} Linux host reports {manifest['version']}, expected {version}")
        print(f"{arch} Linux host {version}, signed manifest and both executables verified")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), *sys.argv[2:])
