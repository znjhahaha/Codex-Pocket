"""Exercise preview-only device checks and registered-device signing without credentials."""
import datetime as dt
import hashlib
import importlib.util
from pathlib import Path
import plistlib
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


preview = load("verify-preview-ios")
signer = load("resign-preview-ios")


class PreviewTests(unittest.TestCase):
    def test_arm64_simulator_extension_with_device_plist_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            bundle = Path(tmp) / "PocketWidgets.appex"
            bundle.mkdir()
            bundle_id, point = preview.EXTENSIONS[bundle.name]
            info = dict(CFBundleIdentifier=bundle_id, CFBundleShortVersionString="1.0.1", CFBundleVersion="17",
                        CFBundleExecutable="PocketWidgets", CFBundleSupportedPlatforms=["iPhoneOS"],
                        CFBundlePackageType="XPC!", PocketPreviewAppGroup="group." + preview.APP_ID,
                        NSExtension={"NSExtensionPointIdentifier": point})
            (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
            for platform in ["IOS", "IOSSIMULATOR"]:
                with self.subTest(platform=platform), patch("subprocess.check_output", side_effect=[
                        "arm64\n", f"      cmd LC_BUILD_VERSION\n platform {platform}\n    minos 18.0\n"]):
                    if platform == "IOS":
                        preview.verify_target(bundle, bundle_id, point, "1.0.1", "17")
                    else:
                        with self.assertRaisesRegex(ValueError, "device executable"):
                            preview.verify_target(bundle, bundle_id, point, "1.0.1", "17")

    def test_device_profile_authorizes_signer_and_exact_shared_container(self):
        group = "group.org.example.qa"
        identity = hashlib.sha1(b"fixture").hexdigest().upper()
        ent = {"application-identifier": "PREFIX.org.example.qa.widgets",
               "com.apple.developer.team-identifier": "TEAM",
               "com.apple.security.application-groups": [group, "group.other"]}
        profile = dict(Entitlements=ent, ExpirationDate=dt.datetime(2099, 1, 1),
                       ApplicationIdentifierPrefix=["PREFIX"], TeamIdentifier=["TEAM"],
                       DeveloperCertificates=[b"fixture"], ProvisionedDevices=["synthetic-device"])
        identifier, signed = signer.profile_settings(profile, group, identity)
        self.assertEqual(identifier, "org.example.qa.widgets")
        self.assertEqual(signed["com.apple.security.application-groups"], [group])
        for changed, selected in [(dict(ProvisionedDevices=[]), group), (dict(DeveloperCertificates=[]), group),
                                  ({}, "group.unavailable")]:
            with self.assertRaises(ValueError):
                signer.profile_settings(dict(profile, **changed), selected, identity)

    def test_resign_updates_all_containers_and_selects_the_profiles_push_environment(self):
        identity = hashlib.sha1(b"fixture").hexdigest().upper()
        group = "group.org.example.pocket"
        for aps, environment in (("development", "sandbox"), ("production", "production"), (None, None)):
            with self.subTest(aps=aps), tempfile.TemporaryDirectory() as tmp:
                work = Path(tmp)
                app = work / "Payload/CodexPocket.app"
                targets = {}
                for role, folder in (("app", app), ("widgets", app / "PlugIns/PocketWidgets.appex"),
                                     ("share", app / "PlugIns/PocketShare.appex")):
                    suffix = "" if role == "app" else "." + role
                    targets[role] = folder
                    folder.mkdir(parents=True)
                    (folder / "Info.plist").write_bytes(plistlib.dumps(dict(
                        CFBundleIdentifier=preview.APP_ID + suffix, PocketPreviewAppGroup="group." + preview.APP_ID,
                        PocketAPNsEnvironment="production")))
                    ent = {"application-identifier": "PREFIX.org.example.pocket" + suffix,
                           "com.apple.developer.team-identifier": "TEAM", "com.apple.security.application-groups": [group]}
                    if role == "app" and aps:
                        ent["aps-environment"] = aps
                    (work / f"{role}.mobileprovision").write_bytes(plistlib.dumps(dict(
                        Entitlements=ent, ExpirationDate=dt.datetime(2099, 1, 1), ApplicationIdentifierPrefix=["PREFIX"],
                        TeamIdentifier=["TEAM"], ProvisionedDevices=["device"], DeveloperCertificates=[b"fixture"])))
                args = SimpleNamespace(ipa=work / "source.ipa", output=work / "output.ipa",
                                       identity=identity, profiles=work, group=group)
                # Stand in only for the macOS tools. Exercise the actual profile/Info.plist writes.
                with patch("subprocess.check_output", side_effect=lambda cmd: cmd[-1].read_bytes()), \
                        patch("subprocess.run") as run:
                    (work / "signed.ipa").touch()
                    signer.sign_preview(args, work)
                signing = [c.args[0][-1] for c in run.call_args_list if "--entitlements" in c.args[0]]
                self.assertEqual(signing, [targets["widgets"], targets["share"], app])
                for role, folder in targets.items():
                    info = plistlib.loads((folder / "Info.plist").read_bytes())
                    self.assertEqual(info["PocketPreviewAppGroup"], group)
                    signed = plistlib.loads((work / f"{role}.plist").read_bytes())
                    self.assertEqual(signed.get("aps-environment"), aps if role == "app" else None)
                    self.assertEqual("PREFIX." + info["CFBundleIdentifier"], signed["application-identifier"])
                self.assertEqual(plistlib.loads((app / "Info.plist").read_bytes()).get("PocketAPNsEnvironment"), environment)


if __name__ == "__main__":
    unittest.main()
