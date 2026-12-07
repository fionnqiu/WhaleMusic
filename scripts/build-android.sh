#!/bin/sh
set -eu

# Generate Kotlin UniFFI bindings, cross-compile Android .so libraries if NDK
# is present, and run Gradle assembleDebug + testDebugUnitTest.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
ANDROID_DIR="$REPO_ROOT/apps/android"
KOTLIN_OUT="$ANDROID_DIR/app/src/main/java"
JNILIBS_DIR="$ANDROID_DIR/app/src/main/jniLibs"

BINDINGS_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --bindings-only) BINDINGS_ONLY=1 ;;
  esac
done

export PATH="$HOME/.cargo/bin:$PATH"
cd "$REPO_ROOT"

if [ ! -f "$REPO_ROOT/core/whale-plugin-runtime/shim/dist/musicfree-shim.js" ]; then
  "$REPO_ROOT/scripts/build-shim.sh"
fi

echo "==> Building host whale-ffi-uniffi to extract Kotlin UniFFI bindings..."
cargo build --release -p whale-ffi-uniffi

mkdir -p "$KOTLIN_OUT"
cargo run --release -p whale-ffi-uniffi --bin uniffi-bindgen -- generate \
  --library "$REPO_ROOT/target/release/libwhale_ffi_uniffi.dylib" \
  --language kotlin \
  --out-dir "$KOTLIN_OUT"

# Check if Android NDK + cargo-ndk are available for native .so compilation.
ANDROID_SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
NDK_DIR=""
if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "${ANDROID_NDK_HOME:-}" ]; then
  NDK_DIR="$ANDROID_NDK_HOME"
elif [ -d "$ANDROID_SDK/ndk" ]; then
  NDK_DIR="$(ls -d "$ANDROID_SDK/ndk/"* 2>/dev/null | sort -V | tail -n 1 || true)"
fi

if [ -n "$NDK_DIR" ] && command -v cargo-ndk >/dev/null 2>&1; then
  echo "==> Cross-compiling Android jniLibs with NDK ($NDK_DIR)..."
  export ANDROID_NDK_HOME="$NDK_DIR"
  mkdir -p "$JNILIBS_DIR"
  cargo ndk -t arm64-v8a -t x86_64 -o "$JNILIBS_DIR" build --release -p whale-ffi-uniffi
else
  echo "==> Note: Android NDK or cargo-ndk not installed; skipping native .so cross-compile (Kotlin bindings + Gradle build still proceed)."
fi

if [ "$BINDINGS_ONLY" -eq 1 ]; then
  echo "==> Android Kotlin bindings ready."
  exit 0
fi

if [ -d "$ANDROID_SDK" ]; then
  export ANDROID_HOME="$ANDROID_SDK"
  echo "sdk.dir=$ANDROID_SDK" > "$ANDROID_DIR/local.properties"
fi

cd "$ANDROID_DIR"
echo "==> Running Gradle assembleDebug testDebugUnitTest..."
./gradlew assembleDebug testDebugUnitTest --no-daemon
