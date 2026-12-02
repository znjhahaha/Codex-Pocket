import os
import plistlib
import sys

with open(sys.argv[1], "wb") as output:
    plistlib.dump({
        "CFBundleIdentifier": "dev.codexpocket.desktop", "CFBundleName": "Codex Pocket",
        "CFBundleDisplayName": "Codex Pocket", "CFBundleExecutable": "pocket-desktop",
        "CFBundlePackageType": "APPL", "CFBundleIconFile": "Pocket.icns", "CFBundleShortVersionString": sys.argv[2],
        "CFBundleVersion": os.environ.get("POCKET_BUNDLE_BUILD", sys.argv[2]),
        "LSMinimumSystemVersion": "14.0", "LSUIElement": True,
        "NSHighResolutionCapable": True,
        "NSLocalNetworkUsageDescription": "Codex Pocket connects your paired phone to this Mac on your local network.",
        "NSBonjourServices": ["_codex-pocket._tcp"],
        "SUFeedURL": os.environ.get("POCKET_SPARKLE_FEED_URL") or os.environ["POCKET_UPDATE_BASE_URL"].rstrip("/") + "/appcast.xml",
        "SUPublicEDKey": os.environ["POCKET_SPARKLE_PUBLIC_KEY"],
        "SUEnableAutomaticChecks": True, "SUAutomaticallyUpdate": True,
        "SUVerifyUpdateBeforeExtraction": True,
    }, output)
