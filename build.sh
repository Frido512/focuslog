#!/bin/bash
# Builds FocusLog and wraps the binary in a menu-bar .app bundle.
set -e
cd "$(dirname "$0")"
swift build -c release

APP=FocusLog.app
rm -rf "$APP" && mkdir -p "$APP/Contents/MacOS"
cp .build/release/FocusLog "$APP/Contents/MacOS/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>FocusLog</string>
  <key>CFBundleExecutable</key><string>FocusLog</string>
  <key>CFBundleIdentifier</key><string>local.focuslog</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>FocusLog reads the active browser tab to show which websites you used in the last interval. Nothing is stored.</string>
</dict></plist>
EOF
# CI builds record their repository and commit, so the app can find newer builds (see Updater.swift)
if [ -n "$GITHUB_REPOSITORY" ] && [ -n "$GITHUB_SHA" ]; then
  /usr/libexec/PlistBuddy -c "Add :FocusLogRepo string $GITHUB_REPOSITORY" \
                          -c "Add :FocusLogBuild string $GITHUB_SHA" "$APP/Contents/Info.plist"
fi
codesign --force -s - "$APP"   # ad-hoc signature so macOS runs it locally
echo "Built $APP — move it to /Applications and open it."
