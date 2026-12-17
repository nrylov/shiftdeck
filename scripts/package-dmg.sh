#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
destination="${1:-$PWD/dist}"
app="$destination/Turnspan.app"
if [[ ! -f "$app/Contents/Info.plist" ]]; then
    echo "Build Turnspan first with ./scripts/package.sh \"$destination\"." >&2
    exit 1
fi
if ! command -v uvx >/dev/null; then
    echo "Install uv to build the disk image." >&2
    exit 1
fi
destination=$(cd "$destination" && pwd)
app="$destination/Turnspan.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
scratch=$(mktemp -d)
mounted="$scratch/mounted"
attached=false
cleanup() {
    if "$attached"; then
        hdiutil detach "$mounted" >/dev/null || return
    fi
    rm -rf "$scratch"
}
trap cleanup EXIT

swift scripts/dmg-background.swift "$scratch/background.png"
uvx --from dmgbuild==1.6.7 dmgbuild -s scripts/dmg-settings.py \
    -D "app=$app" -D "background=$scratch/background.png" Turnspan "$scratch/Turnspan.dmg"
hdiutil verify "$scratch/Turnspan.dmg"
mkdir "$mounted"
hdiutil attach "$scratch/Turnspan.dmg" -readonly -nobrowse -mountpoint "$mounted" >/dev/null
attached=true
test "$(readlink "$mounted/Applications")" = /Applications
test -s "$mounted/.DS_Store"
codesign --verify --deep --strict "$mounted/Turnspan.app"
hdiutil detach "$mounted" >/dev/null
attached=false
image="$destination/Turnspan-$version-macos-$(arch).dmg"
mv -f "$scratch/Turnspan.dmg" "$image"
echo "Disk image built at $image"
