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
echo "Browser build: $BUILD_DIR/index.html"
