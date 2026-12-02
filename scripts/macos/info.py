import os
import plistlib

def bundle_info(version, preview=False):
    identifier = "dev.codexpocket.desktop.preview" if preview else "dev.codexpocket.desktop"
    name = "Codex Pocket Preview" if preview else "Codex Pocket"
    info = {
        "CFBundleIdentifier": identifier, "CFBundleName": name,
        "CFBundleDisplayName": name, "CFBundleExecutable": "pocket-desktop",
        "CFBundlePackageType": "APPL", "CFBundleIconFile": "Pocket.icns", "CFBundleShortVersionString": version,
        "CFBundleVersion": os.environ.get("POCKET_BUNDLE_BUILD", version),
        "LSMinimumSystemVersion": "14.0", "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "NSLocalNetworkUsageDescription": "Codex Pocket connects your paired phone to this Mac on your local network.",
        "NSBonjourServices": ["_codex-pocket._tcp"],
    }
    if not preview:
        info.update({
            "SUFeedURL": os.environ.get("POCKET_SPARKLE_FEED_URL") or os.environ["POCKET_UPDATE_BASE_URL"].rstrip("/") + "/appcast.xml",
            "SUPublicEDKey": os.environ["POCKET_SPARKLE_PUBLIC_KEY"],
            "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": True,
            "SUVerifyUpdateBeforeExtraction": True,
        })
    return info


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("output")
    parser.add_argument("version")
    parser.add_argument("--preview", action="store_true")
    args = parser.parse_args()
    with open(args.output, "wb") as output:
        plistlib.dump(bundle_info(args.version, args.preview), output)
