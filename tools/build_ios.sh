#!/usr/bin/env bash
# Export an iOS Xcode project. Open the resulting project in Xcode to select a
# signing team and deploy it to an iPhone, iPad, or Simulator.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

die() { echo "Error: $*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] \
    || die "iOS exports require macOS with Xcode installed."

GODOT="${GODOT:-$(command -v godot 2>/dev/null || echo "/Applications/Godot.app/Contents/MacOS/Godot")}"
[ -x "$GODOT" ] || die "Godot executable not found at '$GODOT'. Set \$GODOT."
command -v xcodebuild >/dev/null || die "Xcode is not installed. Install it from the Mac App Store and run it once."
[ -d assets/art ] || die "No game data in assets/. Build it first (section 3 of docs/mac.md)."

BUILD_DIR="$ROOT_DIR/build/homm1-ios"
PROJECT="$BUILD_DIR/homm1.xcodeproj"
echo "==> Building HOMM1 Godot for iOS..."
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

echo "==> Exporting iOS Xcode project..."
"$GODOT" --headless --path "$ROOT_DIR" --export-debug "iOS" "$BUILD_DIR/homm1.ipa"
[ -d "$PROJECT" ] || die "Godot finished without creating '$PROJECT'. Read the errors above."

echo ""
echo "=========================================================="
echo "✅ iOS Xcode project complete!"
echo "Project: $PROJECT"
echo "Open it in Xcode, select your signing team, then Run."
echo "=========================================================="
