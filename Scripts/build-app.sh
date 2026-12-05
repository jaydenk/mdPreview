#!/bin/sh
# Builds mdPreview.app. Usage: Scripts/build-app.sh [debug|release]
set -eu

config="${1:-debug}"
case "$config" in
  debug) configuration=Debug ;;
  release) configuration=Release ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

xcodegen generate --spec App/project.yml
xcodebuild \
  -project App/mdPreview.xcodeproj \
  -scheme mdPreview \
  -configuration "$configuration" \
  -destination 'platform=macOS' \
  -derivedDataPath .build/app \
  build

echo "$root/.build/app/Build/Products/$configuration/mdPreview.app"
