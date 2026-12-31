#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_DIR="$ROOT_DIR/NetSpeedBar.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

swiftc -O -swift-version 5 \
  -framework AppKit \
  -framework Foundation \
  -framework ServiceManagement \
  "$ROOT_DIR/Sources/main.swift" \
  -o "$MACOS_DIR/NetSpeedBar"

cp "$ROOT_DIR/Info.plist" "$CONTENTS_DIR/Info.plist"
if [ -f "$ROOT_DIR/AppIcon.icns" ]; then
  cp "$ROOT_DIR/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
fi
chmod +x "$MACOS_DIR/NetSpeedBar"

# Ad-hoc sign so macOS runs it cleanly without complaint
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
