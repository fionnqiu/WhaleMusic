#!/bin/sh
set -eu

# Cross-compile whale-ffi-ohos to aarch64-unknown-linux-ohos (.so) using
# DevEco Studio's OpenHarmony LLVM NDK, copy into apps/harmonyos/entry/libs,
# and optionally build the HarmonyOS 7 .hap package with hvigorw.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
OHOS_APP_DIR="$REPO_ROOT/apps/harmonyos"

CORE_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --core-only) CORE_ONLY=1 ;;
  esac
done

export PATH="$HOME/.cargo/bin:$PATH"
DEVECO_ROOT="/Applications/DevEco-Studio.app/Contents"
export DEVECO_SDK_HOME="${DEVECO_SDK_HOME:-$DEVECO_ROOT/sdk}"
OHOS_NATIVE="${OHOS_NDK_HOME:-$DEVECO_SDK_HOME/default/openharmony/native}"
OHOS_CLANG="$OHOS_NATIVE/llvm/bin/clang"
OHOS_AR="$OHOS_NATIVE/llvm/bin/llvm-ar"
OHOS_SYSROOT="$OHOS_NATIVE/sysroot"

if [ ! -x "$OHOS_CLANG" ]; then
  echo "error: OpenHarmony NDK clang not found at $OHOS_CLANG" >&2
  exit 1
fi

if [ ! -f "$REPO_ROOT/core/whale-plugin-runtime/shim/dist/musicfree-shim.js" ]; then
  "$REPO_ROOT/scripts/build-shim.sh"
fi

# Create lightweight clang/ar wrappers for aarch64-unknown-linux-ohos so cc/ring/rquickjs-sys
# receive the exact --target and --sysroot flags without polluting user's global ~/.cargo/config.
WRAP_DIR="$REPO_ROOT/target/ohos-toolchain"
mkdir -p "$WRAP_DIR"

cat > "$WRAP_DIR/aarch64-linux-ohos-clang" << EOF
#!/bin/sh
exec "$OHOS_CLANG" --target=aarch64-linux-ohos --sysroot="$OHOS_SYSROOT" -D__MUSL__ "\$@"
EOF
cat > "$WRAP_DIR/aarch64-linux-ohos-ar" << EOF
#!/bin/sh
exec "$OHOS_AR" "\$@"
EOF
chmod +x "$WRAP_DIR/aarch64-linux-ohos-clang" "$WRAP_DIR/aarch64-linux-ohos-ar"

export CC_aarch64_unknown_linux_ohos="$WRAP_DIR/aarch64-linux-ohos-clang"
export AR_aarch64_unknown_linux_ohos="$WRAP_DIR/aarch64-linux-ohos-ar"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$WRAP_DIR/aarch64-linux-ohos-clang"
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_AR="$WRAP_DIR/aarch64-linux-ohos-ar"
export OHOS_NDK_HOME="$OHOS_NATIVE"
export LIBCLANG_PATH="$OHOS_NATIVE/llvm/lib"
export BINDGEN_EXTRA_CLANG_ARGS="--target=aarch64-linux-ohos --sysroot=$OHOS_SYSROOT -D__MUSL__"

cd "$REPO_ROOT"
echo "==> Cross-compiling whale-ffi-ohos (aarch64-unknown-linux-ohos)..."
cargo build --release -p whale-ffi-ohos --target aarch64-unknown-linux-ohos

SO_SRC="$REPO_ROOT/target/aarch64-unknown-linux-ohos/release/libwhale_ffi_ohos.so"
LIBS_DST="$OHOS_APP_DIR/entry/libs/arm64-v8a"
mkdir -p "$LIBS_DST"
cp "$SO_SRC" "$LIBS_DST/libwhale_ffi_ohos.so"
ls -lh "$LIBS_DST/libwhale_ffi_ohos.so"

if [ "$CORE_ONLY" -eq 1 ]; then
  echo "==> HarmonyOS N-API native .so cross-compile complete."
  exit 0
fi

export PATH="$DEVECO_ROOT/tools/node/bin:$PATH"
OHPM_BIN="$DEVECO_ROOT/tools/ohpm/bin/ohpm"
HVIGOR_BIN="$DEVECO_ROOT/tools/hvigor/bin/hvigorw"

cd "$OHOS_APP_DIR"
echo "==> Installing ohpm dependencies..."
"$OHPM_BIN" install
echo "==> Building HarmonyOS 7 .hap with hvigorw..."
"$HVIGOR_BIN" assembleHap --no-daemon
