#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
staging=$(mktemp -d "$PWD/dist/build.XXXXXXXX")
trap 'rm -rf "$staging"' EXIT
app="$staging/WindowHarbor.app"
mkdir -p "$app/Contents/MacOS"
MACOSX_DEPLOYMENT_TARGET=14.0 xcrun swiftc -module-cache-path dist/module-cache -O Sources/WindowHarbor.swift -o "$staging/WindowHarbor"
cp Info.plist "$app/Contents/Info.plist"
mv "$staging/WindowHarbor" "$app/Contents/MacOS/WindowHarbor"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ -e dist/WindowHarbor.app ]]; then mv dist/WindowHarbor.app "$staging/previous.app"; fi
mv "$app" dist/WindowHarbor.app
echo "dist/WindowHarbor.app"
