#!/bin/bash
# Makes the download for a release: a universal app in a DMG file, with its checksum, in dist/.
# It signs ad-hoc on purpose: a local signing certificate means nothing on another Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf dist
SEEK_UNIVERSAL=1 SEEK_OUT=dist SEEK_SIGN_ID="none" scripts/build_app.sh
cd dist
# The DMG shows the app next to an Applications shortcut, so that you can drag it there.
mkdir dmg
ditto "Suhail Akhtar's Mac Search.app" "dmg/Suhail Akhtar's Mac Search.app"
ln -s /Applications dmg/Applications
hdiutil create -quiet -volname "Mac Search" -srcfolder dmg -format UDZO MacSearch.dmg
rm -r dmg
shasum -a 256 MacSearch.dmg | tee MacSearch.dmg.sha256
