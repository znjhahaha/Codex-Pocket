# Preparing the Apple assets for a joint release

## GitHub test release

Use a GitHub prerelease for an iPhone device IPA that testers sign themselves and an unnotarized Apple Silicon DMG. Testers install updates manually.

1. Create a draft prerelease named `v<version>-preview.<number>`. Upload the same-version, signed Linux helper archive as `linux-runtime.zip`. The IPA build verifies the archive using the repository's runtime public key.
2. Push the desired source commit to `codex/preview/<draft-tag>`. The **Apple preview packages** workflow builds both packages and checks their contents. To rebuild just one package, use `codex/preview-iphone/<draft-tag>` or `codex/preview-mac/<draft-tag>`. Download the `iphone-preview` and `mac-preview` artifacts from their successful jobs.
3. Upload the IPA and DMG to the draft, alongside the matching Android APK when included. Link the [iPhone signing instructions](IOS-PREVIEW.md) at the release commit. Remove the staging file `linux-runtime.zip` from the draft and set the release target to the commit used by the successful build.
4. Publish with **Set as a pre-release** selected and **Set as the latest release** cleared.

## Signed distribution

The release owner calls `.github/workflows/apple-distribution.yml` after the Linux runtime producer has uploaded `apple-linux-runtime-1.0.1` in the same workflow run. Pass `version: 1.0.1`. Both macOS runners check out the existing `v1.0.1` tag. The version check reads Cargo, the desktop package, the Apple transport crate and the iPhone project.

```yaml
apple:
  needs: [validate, linux_runtime]
  uses: ./.github/workflows/apple-distribution.yml
  with:
    version: ${{ needs.validate.outputs.version }}
```

Use the actual producer job name for `linux_runtime`. The input artifact contains one `linux-runtime.zip` with `linux-runtime/{aarch64,x86_64}/{runtime-manifest.json,runtime-manifest.sig,pocket-agent,pocket-runtime-host}`. Both manifests must be signed for the requested version using the existing Linux runtime identity. The checked-in fixture is an older release.

## Configure the Apple signing environment

An Apple account administrator supplies the distribution identities in the GitHub Environment `apple-release` and grants the release tag access to it. Each P12 must contain the named certificate and its matching private key. Encode binary inputs as single-line base64.

| Environment secret | Value |
| --- | --- |
| `APPLE_DISTRIBUTION_P12_BASE64`, `APPLE_DISTRIBUTION_P12_PASSWORD` | Apple Distribution P12 and import password |
| `APPLE_PROFILE_APP_BASE64` | App Store profile for `dev.codexpocket.ios`, with production push and App Group |
| `APPLE_PROFILE_WIDGETS_BASE64`, `APPLE_PROFILE_SHARE_BASE64` | App Store profiles for `dev.codexpocket.ios.widgets` and `dev.codexpocket.ios.share` |
| `APPLE_DEVELOPER_ID_P12_BASE64`, `APPLE_DEVELOPER_ID_P12_PASSWORD` | Developer ID Application P12 and import password |
| `APPLE_NOTARY_KEY_BASE64` | App Store Connect team API key (.p8) authorized for notarization |
| `APPLE_SPARKLE_PRIVATE_KEY` | Sparkle signing key in the format accepted by `generate_appcast --ed-key-file` |

| Environment variable | Value |
| --- | --- |
| `APPLE_TEAM_ID` | Pocket's Apple Developer team ID |
| `APPLE_DEVELOPER_ID_IDENTITY` | Full Developer ID Application identity or its certificate fingerprint |
| `APPLE_NOTARY_KEY_ID`, `APPLE_NOTARY_ISSUER_ID` | Key ID and issuer ID of the notarization credential |
| `APPLE_SPARKLE_PUBLIC_KEY` | Base64 public key for Pocket's Sparkle updates |

All three App IDs need `group.dev.codexpocket.ios`. The provisioning profiles must authorize the imported Apple Distribution certificate. The host-side verifier checks the exported app and both extensions, including their signer, version, entitlements, provisioning and the embedded signed Linux resources.

## Consume the verified artifacts

| Workflow artifact | Files and destination |
| --- | --- |
| `apple-ios-1.0.1` | `Codex-Pocket-1.0.1.ipa` for the release owner's App Store Connect or TestFlight upload |
| `apple-macos-1.0.1` | `Codex-Pocket-1.0.1-arm64.dmg` and `appcast.xml` for the GitHub Release |

Select those artifacts by name when assembling the joint release. The runtime ZIP is a build input. The Mac app checks the stable `releases/latest/download/appcast.xml` address. The feed links to the versioned DMG. CI verifies its Ed25519 signature against the configured public key after notarization and stapling.

The iOS build number comes from the calling workflow's run number. A new App Store Connect submission of the same marketing version needs a build number higher than the previous submission.

For a credential-free check, the Apple port workflow runs synthetic distribution tests and checks the effective Release build settings for all three iPhone targets with Xcode 26.2. The protected release jobs exercise the actual identities and Apple notarization service.
