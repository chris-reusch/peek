#!/bin/sh
# Builds Peek.app at build/Peek.app (Apple Silicon). Installs nothing.
#
# Signing: a stable identity keeps the Accessibility and Screen Recording
# permissions across rebuilds; an ad-hoc signature changes with every
# build, so macOS treats each build as a new app.
#   PEEK_SIGN_IDENTITY=<name>   sign with this identity
#   PEEK_SIGN_KEYCHAIN=<path>   ... found in this keychain
#   PEEK_SIGN_IDENTITY=-        sign ad hoc
# Without PEEK_SIGN_IDENTITY, the first Apple Development identity in your
# keychain is used, or ad hoc if there is none. The app is signed with the
# hardened runtime, so other programs can't load code into it and borrow
# its permissions.
#   PEEK_BUILD_CONFIG=debug     a debug build, with the PEEK_DEV_FIFO test pipe
set -eu

cd "$(dirname "$0")/.."

IDENTITY="${PEEK_SIGN_IDENTITY:-}"
KEYCHAIN="${PEEK_SIGN_KEYCHAIN:-}"
VERSION=$(cat VERSION)
CONFIG="${PEEK_BUILD_CONFIG:-release}"

swift build -c "$CONFIG" --arch arm64

APP="build/Peek.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Redraw with: swift Icon/make-icon.swift Icon/AppIcon.icns
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp "$(swift build -c "$CONFIG" --arch arm64 --show-bin-path)/Peek" "$APP/Contents/MacOS/Peek"
# Release builds drop the linker's debug map: it names every object file by
# its full path on the Mac that built it, home folder included.
if [ "$CONFIG" = release ]; then
    strip -S "$APP/Contents/MacOS/Peek"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Peek</string>
    <key>CFBundleDisplayName</key><string>Peek</string>
    <key>CFBundleIdentifier</key><string>app.peek.dock</string>
    <key>CFBundleExecutable</key><string>Peek</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSScreenCaptureUsageDescription</key><string>Peek shows snapshots of an app's windows when you hover its Dock icon.</string>
</dict>
</plist>
PLIST

if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
fi
if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
    echo "Signing ad hoc (permissions won't survive rebuilds)." >&2
    codesign --force --sign - --options runtime --timestamp=none "$APP"
elif [ -n "$KEYCHAIN" ]; then
    codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --options runtime --timestamp=none "$APP"
else
    codesign --force --sign "$IDENTITY" --options runtime --timestamp=none "$APP"
fi
codesign --verify --verbose=1 "$APP"
echo "Built: $APP"
