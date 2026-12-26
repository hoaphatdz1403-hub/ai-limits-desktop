#!/bin/bash
# Builds dist/Лимиты.app and a zip of it. Needs macOS with Xcode 27 or its command line tools.
# Usage: scripts/build-app.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-1.1.0}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected x.y.z" >&2; exit 2; }
build="${GITHUB_RUN_NUMBER:-1}"
app="dist/Лимиты.app"
[[ "$build" =~ ^[0-9]+$ ]] || exit 2

swift build -c release --arch arm64 --arch x86_64 --product Limits
binary="$(swift build -c release --arch arm64 --arch x86_64 --product Limits --show-bin-path)/Limits"

rm -rf "$app" dist/AppIcon.iconset
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Limits"
strip -S "$app/Contents/MacOS/Limits"

swift scripts/make-icon.swift dist/AppIcon.iconset
iconutil -c icns dist/AppIcon.iconset -o "$app/Contents/Resources/AppIcon.icns"
rm -rf dist/AppIcon.iconset

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>ru</string>
    <key>CFBundleDisplayName</key><string>Лимиты</string>
    <key>CFBundleExecutable</key><string>Limits</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>app.ai-limits.desktop</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Лимиты</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string></string>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist"

# Without a paid Apple account the app is signed for the machine only ("ad hoc").
codesign --force --sign - "$app"
codesign --verify --strict --verbose=2 "$app"

ditto -c -k --norsrc --noextattr --keepParent "$app" "dist/AI-Limits-macOS-$version.zip"
lipo -archs "$app/Contents/MacOS/Limits"
ls -lh dist
