#!/bin/sh
set -eu

# Build whale-ffi-uniffi for macOS arm64, generate Swift bindings + XCFramework,
# and build/test (or package) the native macOS SwiftUI client.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
MACOS_DIR="$REPO_ROOT/apps/macos"
BINDINGS_DIR="$MACOS_DIR/Sources/WhaleCoreBindings"
GENERATED_DIR="$REPO_ROOT/target/uniffi-swift"
XCFRAMEWORK_DIR="$MACOS_DIR/Frameworks/WhaleCoreFFI.xcframework"

BINDINGS_ONLY=0
PACKAGE_DMG=0
for arg in "$@"; do
  case "$arg" in
    --bindings-only) BINDINGS_ONLY=1 ;;
    --package) PACKAGE_DMG=1 ;;
  esac
done

export PATH="$HOME/.cargo/bin:$PATH"
cd "$REPO_ROOT"

if [ ! -f "$REPO_ROOT/core/whale-plugin-runtime/shim/dist/musicfree-shim.js" ]; then
  "$REPO_ROOT/scripts/build-shim.sh"
fi

echo "==> Building whale-ffi-uniffi (release, arm64-apple-darwin)..."
cargo build --release -p whale-ffi-uniffi --target aarch64-apple-darwin

rm -rf "$GENERATED_DIR"
mkdir -p "$GENERATED_DIR" "$BINDINGS_DIR" "$MACOS_DIR/Frameworks"

echo "==> Generating Swift UniFFI bindings..."
cargo run --release -p whale-ffi-uniffi --bin uniffi-bindgen -- generate \
  --library "$REPO_ROOT/target/aarch64-apple-darwin/release/libwhale_ffi_uniffi.dylib" \
  --language swift \
  --out-dir "$GENERATED_DIR"

cp "$GENERATED_DIR/whale_ffi_uniffi.swift" "$BINDINGS_DIR/whale_ffi_uniffi.swift"

HEADERS_STAGE="$REPO_ROOT/target/uniffi-swift-headers"
rm -rf "$HEADERS_STAGE"
mkdir -p "$HEADERS_STAGE"
cp "$GENERATED_DIR/whale_ffi_uniffiFFI.h" "$HEADERS_STAGE/"
cp "$GENERATED_DIR/whale_ffi_uniffiFFI.modulemap" "$HEADERS_STAGE/module.modulemap"

echo "==> Creating WhaleCoreFFI.xcframework..."
rm -rf "$XCFRAMEWORK_DIR"
xcodebuild -create-xcframework \
  -library "$REPO_ROOT/target/aarch64-apple-darwin/release/libwhale_ffi_uniffi.a" \
  -headers "$HEADERS_STAGE" \
  -output "$XCFRAMEWORK_DIR"

if [ "$BINDINGS_ONLY" -eq 1 ]; then
  echo "==> macOS bindings and XCFramework ready."
  exit 0
fi

cd "$MACOS_DIR"
echo "==> Building & testing macOS SwiftUI app..."
swift build -c release
swift test

if [ "$PACKAGE_DMG" -eq 1 ]; then
  APP_BUNDLE="$MACOS_DIR/build/WhaleMusic.app"
  BIN_PATH="$MACOS_DIR/.build/release/WhaleMusic"
  rm -rf "$APP_BUNDLE" "$MACOS_DIR/build/WhaleMusic.dmg"
  mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
  cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/WhaleMusic"
  if [ -f "$MACOS_DIR/Resources/AppIcon.icns" ]; then
    cp "$MACOS_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
  fi
  cat > "$APP_BUNDLE/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>WhaleMusic</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>app.whalemusic.macos</string>
  <key>CFBundleName</key><string>WhaleMusic</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
  hdiutil create -volname "WhaleMusic" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$MACOS_DIR/build/WhaleMusic.dmg"
  echo "==> Packaged DMG at $MACOS_DIR/build/WhaleMusic.dmg"
fi
