#!/bin/sh
set -eu

# Bundle the MusicFree JS compatibility shim into a single IIFE script embedded
# into `whale-plugin-runtime` via `include_str!`.
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
SHIM_DIR="$REPO_ROOT/core/whale-plugin-runtime/shim"

cd "$SHIM_DIR"

if command -v npm >/dev/null 2>&1; then
  npm install --no-audit --no-fund --silent
elif command -v pnpm >/dev/null 2>&1; then
  pnpm install --silent
else
  echo "error: neither npm nor pnpm found in PATH" >&2
  exit 1
fi

mkdir -p "$SHIM_DIR/dist"
"$SHIM_DIR/node_modules/.bin/esbuild" "$SHIM_DIR/src/index.js" \
  --bundle \
  --format=iife \
  --platform=browser \
  --target=es2020 \
  --outfile="$SHIM_DIR/dist/musicfree-shim.js"

ls -lh "$SHIM_DIR/dist/musicfree-shim.js"
