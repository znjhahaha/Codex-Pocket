# Shared Apple Silicon build and app layout. Signing and distribution belong to the caller.
configure_macos_build() {
  export MACOSX_DEPLOYMENT_TARGET=14.0 CARGO_INCREMENTAL=0
  # ssh2/OpenSSL must not retain links into the build machine's Homebrew prefix.
  export OPENSSL_STATIC=1
  export OPENSSL_DIR="${OPENSSL_DIR:-$(brew --prefix openssl@3)}"
  test -f "$OPENSSL_DIR/lib/libssl.a" && test -f "$OPENSSL_DIR/lib/libcrypto.a"
  unset LIBSSH2_SYS_USE_PKG_CONFIG
  export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.local/apple-target}"
  export POCKET_BUILD_ID="${POCKET_BUILD_ID:-$(git rev-parse --short=12 HEAD)}"
}

build_macos_bundle() {
  local app="$1" out="$2"
  local contents="$app/Contents" payload="$app/Contents/Resources/runtime"
  local native name channel old iconset size double actual
  python3 native/p2p/prepare.py
  native="$CARGO_TARGET_DIR/p2p-macos"
  cmake -S native/p2p -B "$native" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 -DPOCKET_P2P_DEPS="$PWD/.local/p2p"
  cmake --build "$native" --config Release --parallel 4
  ctest --test-dir "$native" --output-on-failure
  cargo build --locked --release -p pocket-agent -p pocket-bridge
  cargo build --locked --release --manifest-path crates/runtime-host/Cargo.toml --bin pocket-runtime-host
  (cd desktop; npm ci --no-audit --no-fund; npm run build; cargo build --locked --release --features pocket-desktop/custom-protocol \
    -p pocket-desktop -p pocket-desktop-runtime --bin pocket-desktop --bin pocket-supervisor --bin pocket-upgrade --bin pocket-launcher)
  mkdir -p "$contents/MacOS" "$payload" "$contents/Frameworks" "$contents/Library/LaunchAgents"
  cp "$CARGO_TARGET_DIR/release/pocket-desktop" "$contents/MacOS/"
  for name in pocket-agent pocket-bridge pocket-supervisor pocket-upgrade pocket-runtime-host pocket-launcher; do
    cp "$CARGO_TARGET_DIR/release/$name" "$payload/$name"
  done
  cp "$native/libpocket-p2p.dylib" "$payload/"
  # libdatachannel uses a versioned real file. Flatten to the loader's fixed name.
  channel="$(find "$native/libdatachannel" -type f -name 'libdatachannel*.dylib' | head -n 1)"
  test -n "$channel"; cp "$channel" "$payload/libdatachannel.dylib"
  install_name_tool -id '@loader_path/libdatachannel.dylib' "$payload/libdatachannel.dylib"
  old="$(otool -L "$payload/libpocket-p2p.dylib" | awk '/libdatachannel/{print $1}')"
  test -n "$old"; install_name_tool -change "$old" '@loader_path/libdatachannel.dylib' "$payload/libpocket-p2p.dylib"
  install_name_tool -id '@loader_path/libpocket-p2p.dylib' "$payload/libpocket-p2p.dylib"
  cp native/p2p/dependencies.lock.json "$payload/P2P-THIRD-PARTY.txt"
  mkdir -p "$contents/Resources/licenses"
  cp native/p2p/licenses/*.txt "$contents/Resources/licenses/"
  # Supply Finder and Dock icons from the existing Pocket artwork.
  iconset="$out/Pocket.iconset"; mkdir "$iconset"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" desktop/src-tauri/icons/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" desktop/src-tauri/icons/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$iconset" -o "$contents/Resources/Pocket.icns"
  # Optional tunnel binary must be an explicit, verified arm64 distribution.
  if [[ -n "${POCKET_CLOUDFLARED:-}" ]]; then
    : "${POCKET_CLOUDFLARED_SHA256:?Verified cloudflared distribution digest required}"
    actual="$(shasum -a 256 "$POCKET_CLOUDFLARED" | cut -d ' ' -f 1)"
    [[ "$actual" == "$POCKET_CLOUDFLARED_SHA256" ]] || exit 1
    cp "$POCKET_CLOUDFLARED" "$payload/cloudflared"
  fi
  xcrun swiftc -parse-as-library -O -target arm64-apple-macos14.0 apple/macos/Login/main.swift -o "$contents/MacOS/pocket-login"
  xcrun swiftc -O -target arm64-apple-macos14.0 apple/macos/LoginHelper/main.swift -o "$contents/MacOS/pocket-login-helper"
  cp apple/macos/dev.codexpocket.login.plist "$contents/Library/LaunchAgents/"
}
