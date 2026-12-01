#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
[[ $(uname -s) == Darwin ]] || { echo 'Apple SDKs and Xcode on macOS are required.' >&2; exit 1; }
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$root/.local/apple-target}"
export CARGO_PROFILE_RELEASE_DEBUG=0 CARGO_INCREMENTAL=0
manifest="$root/crates/apple-client/Cargo.toml"
output="$root/apple/Transport"
mkdir -p "$output/Generated" "$root/.local/apple-headers"
python3 native/p2p/prepare.py

# Generate bindings using a host library; cross-compiled Mach-O files need not
# execute on the build host. Failures are fatal, never replaced with mock APIs.
cargo build --locked --manifest-path "$manifest" --release --features bindgen
"$CARGO_TARGET_DIR/release/pocket-bindgen" generate --library "$CARGO_TARGET_DIR/release/libpocket_apple_client.dylib" --language swift --config crates/apple-client/uniffi.toml --out-dir "$output/Generated"
cp "$output/Generated/PocketWireFFI.h" "$root/.local/apple-headers/"
cp "$output/Generated/PocketWireFFI.modulemap" "$root/.local/apple-headers/module.modulemap"
mkdir -p "$output/Generated/Licenses"
cp native/p2p/licenses/*.txt "$output/Generated/Licenses/"
cp native/p2p/dependencies.lock.json "$output/Generated/Licenses/P2P-Sources.json"

if [[ $(uname -m) == arm64 ]]; then simulator=aarch64-apple-ios-sim; simarch=arm64; else simulator=x86_64-apple-ios; simarch=x86_64; fi
rustup target add aarch64-apple-ios "$simulator"
for target in aarch64-apple-ios "$simulator"; do
  if [[ "$target" == aarch64-apple-ios ]]; then sdk=iphoneos; arch=arm64; else sdk=iphonesimulator; arch=$simarch; fi
  native="$root/.local/apple-native/$target"
  cmake -S native/p2p -B "$native" -G Ninja \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES="$arch" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=18.0 -DCMAKE_BUILD_TYPE=Release \
    -DPOCKET_P2P_DEPS="$root/.local/p2p" -DPOCKET_P2P_STATIC=ON
  cmake --build "$native" --target pocket-p2p --parallel 3
  SDKROOT=$(xcrun --sdk "$sdk" --show-sdk-path) IPHONEOS_DEPLOYMENT_TARGET=18.0 \
    cargo rustc --locked --manifest-path "$manifest" --lib --crate-type staticlib --release --target "$target" --features static-p2p
  # Cargo's staticlib leaves the adapter's C symbols for final linking. Merge
  # its pinned C/C++ dependencies into the library consumed by Xcode.
  libraries=()
  # A restored build directory also contains our previous merged archive.
  # Feeding that output back into libtool duplicates every object on each run.
  while IFS= read -r -d '' library; do libraries+=("$library"); done < <(find "$native" -type f -name '*.a' ! -name 'libPocketWire.a' ! -name 'libPocketWire.next.a' -print0)
  [[ ${#libraries[@]} -gt 3 ]] || { echo 'Pinned P2P static archives are missing.' >&2; exit 1; }
  xcrun libtool -static -o "$native/libPocketWire.next.a" "$CARGO_TARGET_DIR/$target/release/libpocket_apple_client.a" "${libraries[@]}"
  mv -f -- "$native/libPocketWire.next.a" "$native/libPocketWire.a"
done

# Replacing only this script's explicit generated framework is safe and leaves
# source, caches and signing configuration outside the deletion target.
if [[ -e "$output/PocketWire.xcframework" ]]; then
  [[ ! -L "$output/PocketWire.xcframework" ]] || { echo 'Refusing a linked output framework.' >&2; exit 1; }
  rm -rf -- "$output/PocketWire.xcframework"
fi
xcodebuild -create-xcframework \
  -library "$root/.local/apple-native/aarch64-apple-ios/libPocketWire.a" -headers "$root/.local/apple-headers" \
  -library "$root/.local/apple-native/$simulator/libPocketWire.a" -headers "$root/.local/apple-headers" \
  -output "$output/PocketWire.xcframework"
