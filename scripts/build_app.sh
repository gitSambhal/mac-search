#!/bin/bash
# Builds the app bundle next to the package. Usage: scripts/build_app.sh
set -euo pipefail
cd "$(dirname "$0")/.."
# SEEK_UNIVERSAL=1 builds for Apple silicon and Intel (needs Xcode). SEEK_OUT picks the output folder.
if [ "${SEEK_UNIVERSAL:-0}" = 1 ]; then
    swift build -c release --arch arm64 --arch x86_64
    BIN=.build/apple/Products/Release/Seek
else
    swift build -c release
    BIN=.build/release/Seek
fi
OUT="${SEEK_OUT:-.}"
mkdir -p "$OUT"
APP="$OUT/Suhail Akhtar's Mac Search.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Seek"
TMP=$(mktemp -d)
swift scripts/make_icon.swift "$TMP/AppIcon.iconset"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Mac Search</string>
<key>CFBundleDisplayName</key><string>Suhail Akhtar's Mac Search</string>
<key>CFBundleIdentifier</key><string>app.seek.filesearch</string>
<key>CFBundleExecutable</key><string>Seek</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Suhail Akhtar. MIT License.</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PL
# A stable signing identity keeps the Full Disk Access grant when you rebuild.
# Create it once in Keychain Access: Certificate Assistant > Create a Certificate,
# name "Seek Local Signing", type Code Signing. Otherwise the ad-hoc signature is used.
ID="${SEEK_SIGN_ID:-Seek Local Signing}"
if security find-identity -p codesigning 2>/dev/null | grep -q "$ID"; then
    codesign --force --options runtime --sign "$ID" "$APP"
    echo "Signed with: $ID"
else
    codesign --force --options runtime --sign - "$APP"
    echo "Signed ad-hoc (no \"$ID\" certificate found)"
fi
echo "Built $APP"
