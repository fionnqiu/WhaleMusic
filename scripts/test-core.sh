#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"

export PATH="$HOME/.cargo/bin:$PATH"

cd "$REPO_ROOT"

if [ ! -f "$REPO_ROOT/core/whale-plugin-runtime/shim/dist/musicfree-shim.js" ]; then
  "$REPO_ROOT/scripts/build-shim.sh"
fi

cargo test -p whale-plugin-runtime -p whale-core -- --nocapture
