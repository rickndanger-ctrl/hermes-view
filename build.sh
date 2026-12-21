#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
DEST="${1:-../Hermes View.app}"
mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Resources"
cp Info.plist "$DEST/Contents/"
cp companion.py playtest.py ue_snap.py recover.py remote.py tmux.conf Vendor/* "$DEST/Contents/Resources/"
for module in bridge canvas; do
    if [[ "$module" == bridge ]]; then
        cat adapter.py world.py bridge.py > "$DEST/Contents/Resources/bridge.py"
    else
        cat adapter.py canvas.py > "$DEST/Contents/Resources/canvas.py"
    fi
done
if test -f Studio.icns; then cp Studio.icns "$DEST/Contents/Resources/"; fi
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -j 4 *.swift -o "$DEST/Contents/MacOS/HermesView"
# Capture helper: a faceless app so macOS ties Screen Recording to it alone.
HELPER="$DEST/Contents/Helpers/Hermes View Capture.app"
mkdir -p "$HELPER/Contents/MacOS" "$HELPER/Contents/Resources"
if test -f Studio.icns; then cp Studio.icns "$HELPER/Contents/Resources/"; fi
cat > "$HELPER/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Hermes View Capture</string>
<key>CFBundleDisplayName</key><string>Hermes View Capture</string>
<key>CFBundleExecutable</key><string>HermesViewCapture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIdentifier</key><string>io.hermesview.capture</string>
<key>CFBundleIconFile</key><string>Studio</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -O Helper/Capture.swift -o "$HELPER/Contents/MacOS/HermesViewCapture"
# Ad-hoc by default. Set HV_SIGN_IDENTITY to a signing identity so macOS keeps
# the Screen Recording permission across rebuilds.
SIGN="${HV_SIGN_IDENTITY:--}"
/usr/bin/codesign --force --sign "$SIGN" "$HELPER"
/usr/bin/codesign --force --sign "$SIGN" "$DEST"
/usr/bin/codesign --verify --strict "$DEST"
