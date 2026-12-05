#!/usr/bin/env bash
#
# make-app.sh
#
# Builds the CommsDeck executable in release mode and packages it as
# CommsDeck.app, so it can be opened from Finder or the Dock.
#
# Usage:  scripts/make-app.sh
# Output: build/CommsDeck.app
#
# The app is signed ad hoc (no developer certificate). That is enough to run
# it on this Mac. Distribution outside this Mac needs a real signing identity.

set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="CommsDeck"
BUNDLE_ID="local.commsdeck.mac"
OUT_DIR="build"
APP_DIR="${OUT_DIR}/${APP_NAME}.app"

# The version is the VERSION file, bumped by hand for a release. The build number is the
# number of commits, so each commit makes a new build with nothing to edit.
APP_VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"

# Extra flags for SwiftPM, for example SWIFTPM_FLAGS="--disable-sandbox" when
# building inside another sandbox. Empty by default.
SWIFTPM_FLAGS="${SWIFTPM_FLAGS:-}"

echo "Building ${APP_NAME} (release)..."
# shellcheck disable=SC2086  # SWIFTPM_FLAGS is meant to split into words.
swift build -c release --product "${APP_NAME}" ${SWIFTPM_FLAGS}
# shellcheck disable=SC2086
BIN_PATH="$(swift build -c release --show-bin-path ${SWIFTPM_FLAGS})/${APP_NAME}"

echo "Packaging ${APP_DIR}..."
rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources"
cp "${BIN_PATH}" "${APP_DIR}/Contents/MacOS/${APP_NAME}"

# The app icon, built from the 1024 px master with iconutil -c icns.
cp "Resources/AppIcon.icns" "${APP_DIR}/Contents/Resources/AppIcon.icns"

# The property list tells macOS what the app is and how to launch it.
cat > "${APP_DIR}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key>
    <string>Comms Deck</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --sign - "${APP_DIR}" >/dev/null 2>&1 || echo "Note: ad-hoc signing was skipped."

echo "Done: ${APP_DIR}"
