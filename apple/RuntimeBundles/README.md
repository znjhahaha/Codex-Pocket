# Signed Linux installation resources

`linux-runtime.zip` contains the existing project's signed Linux host bundles for
`x86_64` and `aarch64`, version `0.7.1-rc.20261121.47`. These are data uploaded to
the user's SSH host; iPhone never executes them. No signing key is included.

The build runs `scripts/apple/stage-linux-runtime.py`, verifying the original
Ed25519 signature, file sizes, SHA-256 digests and ELF architecture before copying
the four allowed files into the app's `LinuxRuntimes` resource folder. The Rust
client repeats verification before upload. The ZIP is a reproducible snapshot of
the existing Android SSH bundles, rather than a dependency on ignored files on one
developer's machine. APK inputs containing `assets/linux-runtime` are also accepted.

This initial bundle permits installation-path development. **A production iPhone
release requires signed Linux bundles built from that release's source version**;
the older host is not evidence of current feature parity. Build them with the
existing `scripts/linux/build-runtime.ps1` and the release signing identity, then
stage them with `--input <bundle-directory>`. Do not substitute a different trust key.
The archive script checks this version gate before exporting a distributable app.
