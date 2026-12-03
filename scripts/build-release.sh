#!/usr/bin/env bash
#
# build-release.sh
#
# Builds the Comms Deck disk image that people download:
#   dist/CommsDeck-<version>.dmg          open it, drag Comms Deck to Applications
#   dist/CommsDeck-<version>.dmg.sha256   checksum to confirm the download
#
# The disk image holds the app, an Applications shortcut, and
# "Set Up Comms Deck.command", which installs the Codex and Grok command-line tools.
#
# Usage:  scripts/build-release.sh
# Needs:  Xcode Command Line Tools (swift, hdiutil, shasum).
#

set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < "$(dirname "$0")/../VERSION")"
VOLUME_NAME="Comms Deck ${VERSION}"
DIST_DIR="dist"
STAGE_DIR="${DIST_DIR}/stage"
DMG_PATH="${DIST_DIR}/CommsDeck-${VERSION}.dmg"

# Extra flags for SwiftPM, for example SWIFTPM_FLAGS="--disable-sandbox" when
# building inside another sandbox. Empty by default.
SWIFTPM_FLAGS="${SWIFTPM_FLAGS:-}" scripts/make-app.sh

echo "Staging the disk image contents..."
rm -rf "${DIST_DIR}"
mkdir -p "${STAGE_DIR}"
cp -R build/CommsDeck.app "${STAGE_DIR}/CommsDeck.app"
ln -s /Applications "${STAGE_DIR}/Applications"
cp scripts/setup-dependencies.sh "${STAGE_DIR}/Set Up Comms Deck.command"
chmod +x "${STAGE_DIR}/Set Up Comms Deck.command"

echo "Creating ${DMG_PATH}..."
hdiutil create -quiet -volname "${VOLUME_NAME}" -srcfolder "${STAGE_DIR}" -ov -format UDZO "${DMG_PATH}"
rm -rf "${STAGE_DIR}"
hdiutil verify -quiet "${DMG_PATH}"

(cd "${DIST_DIR}" && shasum -a 256 "$(basename "${DMG_PATH}")" > "$(basename "${DMG_PATH}").sha256")

echo "Done: ${DMG_PATH}"
cat "${DMG_PATH}.sha256"
