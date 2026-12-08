# Release workflows

## Everyday checks

Pushes to `main` and `codex/*`, and pull requests, run the lightweight **Checks**
workflow. Documentation-only changes do not start it. Its two jobs cover:

- Windows: locked Rust compilation, core tests, frontend tests and build, and
  release routing/signing fixtures. Rust check output is cached across runs.
- Android: Kotlin compilation, wire tests, and the repository/settings/reconnect
  tests for messaging and recovery. No native P2P rebuild or screenshot suite.

Run **Full checks** manually from Actions when a change needs broader validation.
It retains the previous Windows integration and browser tests, Android full unit
suite and lint, native P2P fixtures, installer checks, and relay container build.
These checks are no longer repeated on every push or inside release packaging.

## Build and publish

Push a version tag to build a full release draft. The tag must match the versions
in `Cargo.toml` and `desktop/package.json`. Review the resulting assets before
publishing the draft.

An already published release is immutable. The **Release draft** workflow checks
its metadata and exits without rebuilding or replacing its assets. This also
supports component releases uploaded and published outside that workflow.
To inspect an existing release with the current workflow, run **Release draft**
from `main` and supply its version tag. A new or draft release builds the selected
tag's source. CD passes `-SkipTests` to `scripts/ci-release.ps1`: it builds the
release binaries, signs and packages them without repeating CI's test suites.
Direct script callers retain the original full-test behavior unless they also
select `-SkipTests`.

The full draft includes the signed ARM64 APK, Windows installer and update package,
source archive, and relay image archive. The Android package retains the on-demand
phone environment: CI stages only the bootstrap, licenses and download metadata
from the pinned RC55 APK. The metadata still points to the original RC55 environment
assets; the environment's native binaries keep their actual version. Releasing the
app does not rebuild or relabel those binaries.

A green routing check for an already published version does not validate packaging.
Full CD acceptance requires the `windows_android`, `relay`, and `draft` jobs to
succeed for a new tag, followed by actual relay publication after the draft is
published. Version consistency, the original APK signing identity, APK runtime
contents, Windows update signatures and package inventories are still checked.
No phone or emulator is started by these workflows.

**Publish approved relay** runs after publication. It publishes the versioned
relay archive only when both `codex-pocket-<version>-relay-amd64.tar.gz` and
`relay-SHA256SUMS.txt` are present and uploaded. A release without either asset
has no relay component; a release with only one of them fails. The workflow also
accepts a published tag through manual dispatch from `main`. Stable image tags
are updated only for non-prereleases.

## Signing configuration

The GitHub `release` environment stores the original signing identities:

- Secrets: `POCKET_SIGNING_KEY_BASE64`, `POCKET_SIGNING_PASSWORD`,
  `POCKET_UPDATE_PRIVATE_KEY_PEM`.
- Variables: `POCKET_EXPECTED_SIGNER`, `POCKET_UPDATE_TRUST_JSON`. Repository-level
  variables may provide these values when the environment does not override them.

The Windows private key must match the public key in the update trust policy.
The workflow derives each signed download URL from the selected version tag.
Pocket's installed Windows policy discovers updates through
`releases/latest/download/windows-update.json`, retaining the approved public key
and allowed hosts. Existing Pocket policies pinned to an older version use this
same stable discovery address in memory; custom policies keep their original URL.
An older signed published version is treated as no available update and is never
staged as a downgrade. Equal versions must still identify the same signed build.

Android checks `releases/latest/download/release-manifest.json`, avoiding the
anonymous API quota. Keep the existing schema/product/version/files inventory,
including the APK's basename, bytes and SHA-256. Optional `release.title` and
`release.notes` fields supply the update dialog's text. The legacy GitHub JSON
parser remains available to existing callers. Download and APK identity checks
still apply. Publish the manifest and `SHA256SUMS.txt` with the matching APK.
Packaging includes `.github/release-notes/<version>.md` in those fields when
present, so phones can read the release notes without another API request.

Run `python -m unittest discover -s scripts -p test_release_state.py` to check
release routing. The ordinary **Checks** workflow runs these tests; the relay
container build runs in **Full checks** and in release packaging.
