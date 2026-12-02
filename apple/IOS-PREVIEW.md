# Install the GitHub preview on your iPhone

Download `Codex-Pocket-1.0.1-iphoneos-unsigned.ipa` from the preview release, or unzip the `iphone-preview` Actions artifact to get it. To install it on an iPhone running iOS 18 or later, sign the app, widget, and share extension together on a Mac. The [signing helper](../scripts/apple/resign-preview-ios.py) uses Xcode's tools and your Mac's keychain. Keep the certificate's private key and the three device profiles on your Mac.

## Set up three profiles for your phone

Use an Apple Developer Program team that can register App Groups. Pocket opens its notes database in the shared container at startup. The same container lets the share extension save a note and the widget read it. A free Personal Team or a signing service that strips the App Group cannot run this full preview.

1. Register your iPhone's UDID with the team. Choose a new explicit app ID you own, for example `com.example.pockettest`. Also register `com.example.pockettest.widgets` and `com.example.pockettest.share`, keeping these suffixes.
2. Register one App Group, for example `group.com.example.pockettest`, and enable it on all three IDs. To test remote notifications, also enable **Push Notifications** on the main app ID before generating the profiles.
3. Generate one iOS App Development profile per ID using the same Apple Development certificate and iPhone. Alternatively, use three Ad Hoc profiles and the same Apple Distribution certificate. Include the iPhone in all three. Install the matching signing identity on the Mac and save the profiles in one directory as `app.mobileprovision`, `widgets.mobileprovision`, and `share.mobileprovision`. [Apple's registered-device distribution guide](https://developer.apple.com/documentation/xcode/distributing-your-app-to-registered-devices)

## Sign the downloaded IPA and install it

In Terminal, list the valid signing identities and select the 40-character certificate ID for the identity used in the profiles.

```sh
security find-identity -v -p codesigning
```

From the repository root, run the helper with that ID, your profile directory, and the exact registered group. The helper also works as a standalone Python 3 script. It takes the bundle IDs from your profiles, writes your group into all three bundles, and signs the extensions before their containing app.

```sh
python3 scripts/apple/resign-preview-ios.py \
  "$HOME/Downloads/Codex-Pocket-1.0.1-iphoneos-unsigned.ipa" \
  --identity YOUR_40_CHARACTER_CERTIFICATE_ID \
  --profiles "$HOME/Downloads/pocket-profiles" \
  --group group.com.example.pockettest \
  --output "$HOME/Downloads/Pocket-test-signed.ipa"
```

Connect the iPhone, trust the Mac, and select the phone's identifier from `xcrun devicectl list devices`. Use it in the install command below. If iOS asks for Developer Mode, enable it in **Settings → Privacy & Security → Developer Mode**, restart, and confirm on the phone.

```sh
xcrun devicectl list devices
install_dir=$(mktemp -d)
ditto -x -k "$HOME/Downloads/Pocket-test-signed.ipa" "$install_dir"
xcrun devicectl device install app --device YOUR_DEVICE_IDENTIFIER "$install_dir/Payload/CodexPocket.app"
```

Open Pocket and pair the test installation. Share a short text note to Pocket, then look for it in the app and in the Pocket inbox widget. This exercises shared storage under your team's identity.

**Push notifications.** The helper maps a development push profile to Pocket's sandbox setting and an Ad Hoc production push profile to production. Delivery also requires a Pocket push provider configured for your team's APNs topic (the new main bundle ID) and the same environment. With a profile that omits push, leave remote notifications off while testing the app. [Apple's push entitlement reference](https://developer.apple.com/documentation/bundleresources/entitlements/aps-environment)

## Build the preview in CI

On the macOS 15 runner, select Xcode 26.2 and Rust 1.93.1. Supply XcodeGen, Ninja, and Python with `cryptography`, as in the Apple release build. From the checkout, run

```sh
VERSION=1.0.1 BUILD_NUMBER="$GITHUB_RUN_NUMBER" \
POCKET_LINUX_RUNTIME_INPUT="$RUNNER_TEMP/linux-input/linux-runtime.zip" \
POCKET_PREVIEW_OUT="$RUNNER_TEMP/iphone" \
bash scripts/apple/package-preview-ios.sh
```

The ZIP must contain both signed Linux hosts for `VERSION`. The packager reopens the finished IPA, checks the app and both extensions for the arm64 iOS device platform and requested version/build, and verifies the embedded Linux manifests and executables. On success, upload `$POCKET_PREVIEW_OUT/Codex-Pocket-$VERSION-iphoneos-unsigned.ipa`. For the signed App Store build, use the [distribution guide](DISTRIBUTION.md).
