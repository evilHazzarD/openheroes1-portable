#!/usr/bin/env bash
# Export a single-threaded browser build for a static HTTP server.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

GODOT="${GODOT:-$(command -v godot || true)}"
if [ -z "$GODOT" ] && [ "$(uname -s)" = Darwin ]; then
    GODOT="/Applications/Godot.app/Contents/MacOS/Godot"
fi
if [ ! -x "$GODOT" ]; then
    echo 'Godot executable not found. Set $GODOT to its path.' >&2
    exit 1
fi
BUILD_DIR="$ROOT_DIR/build/homm1-web"
mkdir -p "$BUILD_DIR"
"$GODOT" --headless --path "$ROOT_DIR" --export-release Web "$BUILD_DIR/index.html"

# Bundle a pinned signer locally. The browser never contacts its upstream
# repository or sends the imported data or signing key over the network.
SIGNER_ARCHIVE="apksig-go_v1.1.0_wasm.tar.gz"
SIGNER_SHA256="e864e2b0a04f90e6f813749ebb3fa4d595fe82b8975b707c7f25023b5d83a625"
SIGNER_DIR="$(mktemp -d)"
trap 'rm -f "$SIGNER_DIR/$SIGNER_ARCHIVE"; rmdir "$SIGNER_DIR"' EXIT
curl --fail --location --retry 3 \
    "https://github.com/agusibrahim/apksig-go/releases/download/v1.1.0/$SIGNER_ARCHIVE" \
    --output "$SIGNER_DIR/$SIGNER_ARCHIVE"
printf '%s  %s\n' "$SIGNER_SHA256" "$SIGNER_DIR/$SIGNER_ARCHIVE" | shasum -a 256 -c -
SIGNER_PREFIX="${SIGNER_ARCHIVE%.tar.gz}"
mkdir -p "$BUILD_DIR/android-signer"
tar -xzf "$SIGNER_DIR/$SIGNER_ARCHIVE" -C "$BUILD_DIR/android-signer" --strip-components 1 \
    "$SIGNER_PREFIX/wasm_exec.js" "$SIGNER_PREFIX/apksig.wasm" "$SIGNER_PREFIX/LICENSE" "$SIGNER_PREFIX/NOTICE"
cp "$SCRIPT_DIR/web_android_sign.js" "$BUILD_DIR/android-signer/sign.js"
echo "Browser build: $BUILD_DIR/index.html"
