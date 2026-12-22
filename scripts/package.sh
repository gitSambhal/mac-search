#!/bin/bash
# Makes the download for a release: a universal app in a zip file, with its checksum, in dist/.
# It signs ad-hoc on purpose: a local signing certificate means nothing on another Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
rm -rf dist
SEEK_UNIVERSAL=1 SEEK_OUT=dist SEEK_SIGN_ID="none" scripts/build_app.sh
cd dist
ditto -c -k --keepParent "Suhail Akhtar's Mac Search.app" MacSearch.zip
shasum -a 256 MacSearch.zip | tee MacSearch.zip.sha256
