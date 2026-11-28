#!/usr/bin/env bash
# Stage asset-free native runtimes next to the GitHub Pages converter.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

GODOT="${GODOT:-$(command -v godot || echo /Applications/Godot.app/Contents/MacOS/Godot)}"
export GODOT
NATIVE="$ROOT_DIR/build/homm1-web/native"
mkdir -p "$NATIVE"

"$GODOT" --headless --path "$ROOT_DIR" --export-release "macOS Portable" "$NATIVE/OpenHeroes1-macOS.zip"
unzip -tq "$NATIVE/OpenHeroes1-macOS.zip"

LINUX_EXPORT="$ROOT_DIR/build/linux-portable"
mkdir -p "$LINUX_EXPORT"
"$GODOT" --headless --path "$ROOT_DIR" --export-release "Linux Portable" "$LINUX_EXPORT/OpenHeroes1.x86_64"
chmod +x "$LINUX_EXPORT/OpenHeroes1.x86_64"
(cd "$LINUX_EXPORT" && zip -q "$NATIVE/OpenHeroes1-Linux.zip" OpenHeroes1.x86_64 OpenHeroes1.pck)
unzip -tq "$NATIVE/OpenHeroes1-Linux.zip"

WINDOWS_EXPORT="$ROOT_DIR/build/windows-portable"
mkdir -p "$WINDOWS_EXPORT"
"$GODOT" --headless --path "$ROOT_DIR" --export-release "Windows Portable" "$WINDOWS_EXPORT/OpenHeroes1.exe"
(cd "$WINDOWS_EXPORT" && zip -q "$NATIVE/OpenHeroes1-Windows.zip" OpenHeroes1.exe OpenHeroes1.pck)
unzip -tq "$NATIVE/OpenHeroes1-Windows.zip"

"$SCRIPT_DIR/build_android.sh" --portable
