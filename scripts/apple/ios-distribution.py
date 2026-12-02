"""Prepare manual App Store signing profiles, then verify the exported IPA."""
import base64
import datetime as dt
import importlib.util
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import uuid

APP = "dev.codexpocket.ios"
GROUP = "group.dev.codexpocket.ios"
TARGETS = {"APP": APP, "WIDGETS": APP + ".widgets", "SHARE": APP + ".share"}


def check_entitlements(entitlements, bundle, team, prefixes):
    if entitlements.get("application-identifier") not in {f"{p}.{bundle}" for p in prefixes}:
        raise ValueError(f"Wrong application identifier for {bundle}")
    if entitlements.get("com.apple.developer.team-identifier") != team or entitlements.get("get-task-allow"):
        raise ValueError(f"Wrong distribution team or debugging entitlement for {bundle}")
    if GROUP not in entitlements.get("com.apple.security.application-groups", []):
        raise ValueError(f"App Group missing on {bundle}")
    if bundle == APP and entitlements.get("aps-environment") != "production":
        raise ValueError("Production push entitlement missing")


def decode_profile(path):
    return plistlib.loads(subprocess.check_output(["security", "cms", "-D", "-i", str(path)]))


def check_profile(profile, bundle, team):
    if (team not in profile["TeamIdentifier"] or profile.get("ProvisionedDevices")
            or profile.get("ProvisionsAllDevices") or profile["ExpirationDate"] <= dt.datetime.now(dt.timezone.utc).replace(tzinfo=None)):
        raise ValueError(f"Expected a current App Store profile for {bundle}")
    check_entitlements(profile["Entitlements"], bundle, team, profile["ApplicationIdentifierPrefix"])
    return str(uuid.UUID(profile["UUID"])).upper()


def prepare(team, options):
    if not re.fullmatch("[A-Z0-9]{10}", team):
        raise ValueError("Invalid Apple team")
    directory = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    directory.mkdir(parents=True, exist_ok=True)
    profiles = {}
    for name, bundle in TARGETS.items():
        with tempfile.NamedTemporaryFile() as temporary:
            temporary.write(base64.b64decode(os.environ[f"APPLE_PROFILE_{name}_BASE64"], validate=True))
            temporary.flush()
            profile_id = check_profile(decode_profile(temporary.name), bundle, team)
            temporary.seek(0)
            (directory / (profile_id + ".mobileprovision")).write_bytes(temporary.read())
        profiles[bundle] = profile_id
        with open(os.environ["GITHUB_ENV"], "a") as env:
            env.write(f"POCKET_PROFILE_{name}={profile_id}\n")
    with options.open("xb") as out:
        plistlib.dump(dict(method="app-store-connect", destination="export", teamID=team,
                           signingStyle="manual", signingCertificate="Apple Distribution",
                           manageAppVersionAndBuildNumber=False, provisioningProfiles=profiles), out)


def verify(ipa, team, version, build):
    spec = importlib.util.spec_from_file_location("linux_runtime", Path(__file__).with_name("stage-linux-runtime.py"))
    runtime = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(runtime)
    with tempfile.TemporaryDirectory() as scratch:
        subprocess.run(["ditto", "-x", "-k", ipa, scratch], check=True)
        app, = (Path(scratch) / "Payload").glob("*.app")
        targets = [app, *app.glob("PlugIns/*.appex")]
        found = []
        for target in targets:
            info = plistlib.loads((target / "Info.plist").read_bytes())
            bundle = info["CFBundleIdentifier"]
            if (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != (version, build):
                raise ValueError(f"Export version/build mismatch on {bundle}")
            profile = decode_profile(target / "embedded.mobileprovision")
            check_profile(profile, bundle, team)
            requirement = f'anchor apple generic and certificate leaf[subject.OU] = "{team}"'
            subprocess.run(["codesign", "--verify", "--strict", "-R", "=" + requirement, str(target)], check=True)
            prefix = str(Path(scratch) / f"signer-{bundle}-")
            subprocess.run(["codesign", "-d", f"--extract-certificates={prefix}", str(target)], check=True)
            if Path(prefix + "0").read_bytes() not in profile["DeveloperCertificates"]:
                raise ValueError(f"Signer differs from distribution profile on {bundle}")
            ent = subprocess.check_output(["codesign", "-d", "--entitlements", "-", str(target)])
            check_entitlements(plistlib.loads(ent), bundle, team, profile["ApplicationIdentifierPrefix"])
            found.append(bundle)
        if sorted(found) != sorted(TARGETS.values()):
            raise ValueError("Export must contain the app and both extensions")
        hosts = runtime.read_bundles(app / "LinuxRuntimes")
        if any(metadata["version"] != version for _, metadata in hosts.values()):
            raise ValueError("Exported Linux hosts do not match the release")


if __name__ == "__main__":
    if sys.argv[1] == "prepare" and len(sys.argv) == 4:
        prepare(sys.argv[2], Path(sys.argv[3]))
    elif sys.argv[1] == "verify" and len(sys.argv) == 6:
        verify(*sys.argv[2:])
    else:
        sys.exit("Use prepare TEAM OPTIONS or verify IPA TEAM VERSION BUILD")
