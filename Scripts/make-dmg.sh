#!/bin/bash
# Packs the .app from `make app` into a compressed disk image in dist/, with
# an /Applications shortcut next to it for drag-and-drop installs.
#
# Environment:
#   APP_NAME   bundle name                (default "MP3 Cutter")
#   VERSION    version in the file name   (default 1.0)
#   BUILD_DIR  folder holding the .app    (default build)

set -euo pipefail

APP_NAME="${APP_NAME:-MP3 Cutter}"
VERSION="${VERSION:-1.0}"
BUILD_DIR="${BUILD_DIR:-build}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/$BUILD_DIR/$APP_NAME.app"
DIST="$ROOT/dist"
DMG="$DIST/$APP_NAME $VERSION.dmg"

if [ ! -d "$APP" ]; then
    echo "No $APP — run 'make app' first" >&2
    exit 1
fi

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/mp3cutter-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT

cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
rm -f "$DMG"
mkdir -p "$DIST"

hdiutil create -quiet \
    -volname "$APP_NAME $VERSION" \
    -srcfolder "$STAGING" \
    -format UDZO \
    -ov "$DMG"

echo "Created $DMG"
