#!/usr/bin/env bash
# Assemble dist/PTCGOLauncher.app (release build, ad-hoc signed) for local double-click use.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="PTCGOLauncher"
BUNDLE_ID="local.ptcgo.PTCGOLauncher"
VERSION="0.11.0-dev.1"
DISPLAY_NAME="SparkLab's Legacy TCG Launcher" # keep equal to AppInfo.displayName (CoreChecks verifies)

swift build -c release --product "$APP_NAME"
BIN_DIR="$(swift build -c release --product "$APP_NAME" --show-bin-path)"

# Assemble in a temp dir, swap into dist/ only on success.
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/ptcgolauncher-build.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
[ -f Resources/AppIcon.icns ] || { echo "missing Resources/AppIcon.icns (run: swift tools/make-icon.swift)" >&2; exit 1; }
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

rm -rf "dist/$APP_NAME.app"
mkdir -p dist
mv "$APP" "dist/$APP_NAME.app"
# File-provider folders (e.g. ~/Documents) tag moved dirs with FinderInfo, which breaks the signature.
xattr -d com.apple.FinderInfo "dist/$APP_NAME.app" 2>/dev/null || true
codesign --verify --strict "dist/$APP_NAME.app"
echo "Built dist/$APP_NAME.app"
