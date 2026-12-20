#!/bin/bash
# Сборка Nosleep.app из main.swift (без Xcode, только Command Line Tools)
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
APP="${1:-/Applications/Nosleep.app}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -framework AppKit -o "$APP/Contents/MacOS/Nosleep" "$SRC/main.swift"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"
cp "$SRC/icon/Nosleep.icns" "$APP/Contents/Resources/Nosleep.icns"
codesign --force --deep -s - "$APP" >/dev/null 2>&1 || true
touch "$APP"
echo "готово: $APP"
