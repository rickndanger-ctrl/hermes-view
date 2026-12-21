#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
DEST="${1:-../Hermes View.app}"
mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Resources"
cp Info.plist "$DEST/Contents/"
cp companion.py playtest.py ue_snap.py Vendor/* "$DEST/Contents/Resources/"
for module in bridge canvas; do
    if [[ "$module" == bridge ]]; then
        cat adapter.py world.py bridge.py > "$DEST/Contents/Resources/bridge.py"
    else
        cat adapter.py canvas.py > "$DEST/Contents/Resources/canvas.py"
    fi
done
if test -f Studio.icns; then cp Studio.icns "$DEST/Contents/Resources/"; fi
xcrun swiftc -swift-version 5 -target arm64-apple-macosx15.0 -parse-as-library -j 4 *.swift -o "$DEST/Contents/MacOS/HermesView"
/usr/bin/codesign --force --sign - "$DEST"
/usr/bin/codesign --verify --strict "$DEST"
