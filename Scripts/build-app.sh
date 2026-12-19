#!/bin/bash
# Builds the app and wraps the executable in an .app bundle with an ad-hoc
# signature. Good enough for a tool used on your own Macs; distributing outside
# the Mac App Store to others would need a Developer ID and notarisation.
#
# Environment:
#   CONFIGURATION  debug | release            (default release)
#   ARCHS          space-separated, e.g. "arm64 x86_64" for a universal build
#   APP_NAME       display and bundle name    (default "MP3 Cutter")
#   BUNDLE_ID      reverse-DNS identifier     (default com.vitaly.mp3cutter)
#   BUILD_DIR      output folder, relative to the project or absolute (default build)

set -euo pipefail

APP_NAME="${APP_NAME:-MP3 Cutter}"
BUNDLE_ID="${BUNDLE_ID:-com.vitaly.mp3cutter}"
BUILD_DIR="${BUILD_DIR:-build}"
CONFIGURATION="${CONFIGURATION:-Release}"
ARCHS="${ARCHS:-$(uname -m)}"
VERSION="${VERSION:-1.0}"
# Recent toolchains only accept the configuration in lower case.
CONFIGURATION="$(printf "%s" "$CONFIGURATION" | tr "[:upper:]" "[:lower:]")"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# A relative BUILD_DIR is looked up inside the project.
case "$BUILD_DIR" in /*) ;; *) BUILD_DIR="$ROOT/$BUILD_DIR" ;; esac

ARCH_FLAGS=()
for arch in $ARCHS; do
    ARCH_FLAGS+=(--arch "$arch")
done

swift build -c "$CONFIGURATION" "${ARCH_FLAGS[@]}"
BIN_DIR="$(swift build -c "$CONFIGURATION" "${ARCH_FLAGS[@]}" --show-bin-path)"

APP="$BUILD_DIR/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MP3Cutter" "$APP/Contents/MacOS/MP3Cutter"

if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ru</string>
    <key>CFBundleExecutable</key>
    <string>MP3Cutter</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>ru</string>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>MP3 audio</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.mp3</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
EOF
echo -n "APPL????" > "$APP/Contents/PkgInfo"

codesign --force --sign - --identifier "$BUNDLE_ID" "$APP" >/dev/null
echo "Built $APP ($CONFIGURATION, $ARCHS)"
