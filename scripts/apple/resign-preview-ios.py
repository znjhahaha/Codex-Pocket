"""Sign the Pocket device preview on the tester's Mac using registered-device profiles."""
import argparse
import datetime as dt
import hashlib
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile


def profile_settings(profile, group, identity):
    ent = profile["Entitlements"]
    prefix, _, bundle_id = ent["application-identifier"].partition(".")
    team = ent["com.apple.developer.team-identifier"]
    if (prefix not in profile["ApplicationIdentifierPrefix"] or team not in profile["TeamIdentifier"]
            or not re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", bundle_id)):
        raise ValueError("Choose a profile for an explicit app ID belonging to your team")
    if profile["ExpirationDate"] <= dt.datetime.now(dt.timezone.utc).replace(tzinfo=None):
        raise ValueError(f"Expired profile for {bundle_id}")
    if not profile.get("ProvisionedDevices"):
        raise ValueError(f"{bundle_id} needs an iOS Development or Ad Hoc profile for registered devices")
    if identity not in {hashlib.sha1(der).hexdigest().upper() for der in profile["DeveloperCertificates"]}:
        raise ValueError(f"{bundle_id} profile does not authorize the selected signing certificate")
    if group not in ent.get("com.apple.security.application-groups", []):
        raise ValueError(f"Enable {group} on {bundle_id} and regenerate the profile")
    signed = {"application-identifier": ent["application-identifier"],
              "com.apple.developer.team-identifier": team,
              "com.apple.security.application-groups": [group]}
    if ent.get("get-task-allow"):
        signed["get-task-allow"] = True
    return bundle_id, signed


def sign_preview(args, work):
    subprocess.run(["ditto", "-x", "-k", args.ipa, work], check=True)
    app = work / "Payload/CodexPocket.app"
    targets = {"app": app, "widgets": app / "PlugIns/PocketWidgets.appex", "share": app / "PlugIns/PocketShare.appex"}
    if set((app / "PlugIns").iterdir()) != {targets["widgets"], targets["share"]}:
        raise ValueError("Expected the Pocket preview with its widget and share extensions")
    settings = {}
    common_devices = None
    for role, bundle in targets.items():
        path = args.profiles / f"{role}.mobileprovision"
        profile = plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", path]))
        bundle_id, ent = profile_settings(profile, args.group, args.identity)
        devices = set(profile["ProvisionedDevices"])
        common_devices = devices if common_devices is None else common_devices & devices
        info_file = bundle / "Info.plist"
        info = plistlib.loads(info_file.read_bytes())
        suffix = "" if role == "app" else "." + role
        if info["CFBundleIdentifier"] != "dev.codexpocket.ios" + suffix or "PocketPreviewAppGroup" not in info:
            raise ValueError(f"{bundle.name} is not from the Pocket self-sign preview")
        if role == "app":
            main_id = bundle_id
            aps = profile["Entitlements"].get("aps-environment")
            if aps:
                info["PocketAPNsEnvironment"] = {"development": "sandbox", "production": "production"}[aps]
                ent["aps-environment"] = aps
            else:
                info.pop("PocketAPNsEnvironment", None)
        elif bundle_id != main_id + suffix:
            raise ValueError(f"The {role} profile must be for {main_id + suffix}")
        info.update(CFBundleIdentifier=bundle_id, PocketPreviewAppGroup=args.group)
        info_file.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        shutil.copyfile(path, bundle / "embedded.mobileprovision")
        settings[role] = ent
    if not common_devices:
        raise ValueError("The three profiles have no registered device in common")

    for role in ("widgets", "share", "app"):
        bundle = targets[role]
        sign = ["codesign", "--force", "--sign", args.identity]
        frameworks = bundle / "Frameworks"
        for library in [*frameworks.glob("*.framework"), *frameworks.glob("*.dylib")]:
            subprocess.run([*sign, library], check=True)
        ent_file = work / f"{role}.plist"
        ent_file.write_bytes(plistlib.dumps(settings[role]))
        subprocess.run([*sign, "--generate-entitlement-der", "--entitlements", ent_file, bundle], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    ipa = work / "signed.ipa"
    subprocess.run(["ditto", "-c", "-k", "--norsrc", "--keepParent", app.parent, ipa], check=True)
    ipa.replace(args.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=Path)
    parser.add_argument("--identity", required=True, type=str.upper, help="Certificate ID from security find-identity -v -p codesigning")
    parser.add_argument("--profiles", required=True, type=Path, help="Directory with app, widgets and share .mobileprovision files")
    parser.add_argument("--group", required=True, help="App Group registered on all three IDs")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9A-F]{40}", args.identity):
        parser.error("Select the 40-character identity from the macOS keychain")
    if args.ipa.resolve() == args.output.resolve():
        parser.error("Choose a separate output IPA")
    with tempfile.TemporaryDirectory(dir=args.output.resolve().parent, prefix=".pocket-sign-") as tmp:
        sign_preview(args, Path(tmp))
    print(f"Signed device IPA: {args.output}")
