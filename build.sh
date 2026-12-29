#!/bin/bash
# Builds NovartMac.app in this folder. Does not install or launch it.
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release --product Backup2iCloud
APP="NovartMac.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Resources/* "$APP/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Backup2iCloud" "$APP/Contents/MacOS/NovartMac"
# Without the notes for the debugger, which contain the folders of the Mac that built it.
strip -S "$APP/Contents/MacOS/NovartMac"
# The compiler also adds its own folder as a place to look for libraries. The app only uses the ones of macOS.
otool -l "$APP/Contents/MacOS/NovartMac" | awk '$1 == "path" && ($2 ~ /^\/Users\// || $2 ~ /^\/Applications\//) { print $2 }' | sort -u | while read -r folder; do
    install_name_tool -delete_rpath "$folder" "$APP/Contents/MacOS/NovartMac"
done
cat > "$APP/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.backup2icloud</string>
<key>CFBundleName</key><string>NovartMac</string>
<key>CFBundleDisplayName</key><string>NovartMac</string>
<key>CFBundleExecutable</key><string>NovartMac</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.21</string>
<key>CFBundleVersion</key><string>23</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string></array>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHumanReadableCopyright</key><string>Created by NOVARTSOFT SRL (novartsoft.com)</string>
<key>LSUIElement</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>To show your next meeting with a button to join it. NovartMac only reads your calendars, and nothing leaves this Mac.</string>
<key>NSAudioCaptureUsageDescription</key><string>To change the volume or the output of an app, its sound passes through NovartMac. Nothing is recorded or saved.</string>
</dict></plist>
P
# Without a certificate every build is a new app for macOS, and it would ask for each permission again.
# With this requirement it recognizes the app by its identifier.
codesign --force --sign - --requirements '=designated => identifier "local.backup2icloud"' "$APP"
echo "Built: $PWD/$APP"
