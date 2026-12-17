#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
destination="${1:-$PWD/dist}"
mkdir -p "$destination"
destination=$(cd "$destination" && pwd)
options=(--build-system native -c release)
sdk="${TURNSPAN_SDK:-${SHIFTDECK_SDK:-}}"
if [[ -z "$sdk" && "$(xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
    # The macOS 27 Command Line Tools SDK omits the SwiftUI State macro plugin.
    if [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
        sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
    fi
fi
if [[ -n "$sdk" ]]; then
    options+=(--sdk "$sdk")
fi

swift build "${options[@]}" --product TurnspanGUI
swift build "${options[@]}" --product turnspan
binaries=$(swift build "${options[@]}" --show-bin-path)
app="$destination/Turnspan.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers"
install -m 755 "$binaries/TurnspanGUI" "$app/Contents/MacOS/Turnspan"
install -m 755 "$binaries/turnspan" "$destination/turnspan"
install -m 755 "$binaries/turnspan" "$app/Contents/Helpers/turnspan"
codesign --force --sign - "$app/Contents/Helpers/turnspan"
resources="$app/Contents/Resources"
icon_build=$(mktemp -d)
trap 'rm -r "$icon_build"' EXIT
iconset="$icon_build/AppIcon.iconset"
mkdir -p "$iconset" "$resources"
for size in 16 32 128 256 512; do
    double=$((size * 2))
    sips -z "$size" "$size" Assets/AppIcon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$double" "$double" Assets/AppIcon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"

licenses="$resources/ThirdParty"
mkdir -p "$licenses"
install -m 644 .build/checkouts/swift-markdown/LICENSE.txt "$licenses/swift-markdown-LICENSE.txt"
install -m 644 .build/checkouts/swift-markdown/NOTICE.txt "$licenses/swift-markdown-NOTICE.txt"
install -m 644 .build/checkouts/swift-cmark/COPYING "$licenses/swift-cmark-COPYING.txt"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleName</key><string>Turnspan</string>
    <key>CFBundleDisplayName</key><string>Turnspan</string>
    <key>CFBundleExecutable</key><string>Turnspan</string>
    <key>CFBundleIconFile</key><string>AppIcon.icns</string>
    <key>CFBundleIdentifier</key><string>io.github.nrylov.shiftdeck</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.11.0</string>
    <key>CFBundleVersion</key><string>16</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$app"
echo "App and CLI built in $destination"
