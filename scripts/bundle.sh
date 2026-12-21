#!/usr/bin/env bash
# Builds a universal release binary and wraps it in build/Zugbar.app (ad-hoc signed).
set -euo pipefail
cd "$(dirname "$0")/.."

# Defaults to the latest tag, so the update check compares against the right version.
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//')}"
VERSION="${VERSION:-1.0.0}"
BUNDLE_ID="${BUNDLE_ID:-io.github.zuranihenry.zugbar}"
APP="build/Zugbar.app"
ARCHS=(--arch arm64 --arch x86_64)

swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Zugbar" "$APP/Contents/MacOS/Zugbar"
# SwiftPM notes the deployment target as the SDK, and macOS then gives windows the look from before Liquid Glass.
SDK="$(xcrun --show-sdk-version)"
for ARCH in arm64 x86_64; do
    vtool -arch "$ARCH" -set-build-version macos 14.0 "$SDK" -replace -output "$APP/Contents/MacOS/Zugbar" "$APP/Contents/MacOS/Zugbar" 2>/dev/null
done
cp Sources/ZugbarCore/Resources/*.json Sources/ZugbarCore/Resources/*.lzfse "$APP/Contents/Resources/"
cp Assets/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Zugbar</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleExecutable</key><string>Zugbar</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>de</string></array>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.travel</string>
    <key>NSAppTransportSecurity</key><dict><key>NSExceptionDomains</key><dict><key>cdwifi.cz</key><dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict></dict></dict>
    <key>NSLocalNetworkUsageDescription</key><string>Zugbar reads the train's speed, stops and Wi-Fi data allowance from its on-board Wi-Fi, and connects to your phone if you pair it.</string>
    <key>NSBonjourServices</key><array><string>_zugbar._tcp</string></array>
    <key>NSBluetoothAlwaysUsageDescription</key><string>Zugbar connects to the phone you paired, to use its GPS and share the train.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>If you turn on “Journey from calendar”, Zugbar looks at the next few hours of your calendar for a booked train connection. It is read on this Mac and nothing from the calendar is kept; only when you accept a suggestion is its station looked up online, as when you type it.</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
