#!/bin/zsh
# Builds FullscreenMover.app next to this script.
set -e
cd "$(dirname "$0")"
APP=FullscreenMover.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
swiftc -O -swift-version 5 main.swift -o $APP/Contents/MacOS/FullscreenMover -framework Cocoa -framework Carbon
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.fullscreenmover</string>
  <key>CFBundleName</key><string>FullscreenMover</string>
  <key>CFBundleExecutable</key><string>FullscreenMover</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PLIST
# Sign with a real certificate when there is one: its signature stays stable across rebuilds, so
# macOS keeps the Accessibility permission. Override with SIGN_IDENTITY=...; "-" means ad hoc.
IDENTITY=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')}
IDENTITY=${IDENTITY:--}
codesign --force --sign "$IDENTITY" $APP
[[ $IDENTITY == - ]] && echo "Signed ad hoc: re-grant Accessibility after each rebuild (see README)."
echo "Built $PWD/$APP"
