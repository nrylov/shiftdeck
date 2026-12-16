#!/bin/bash
set -euo pipefail

if [[ $# != 1 || "$1" != /* || ! -x "$1" ]]; then
    echo "Usage: $0 /absolute/path/to/shiftdeck" >&2
    exit 1
fi
uid=$(id -u)
label=io.github.nrylov.shiftdeck.refresh
target="gui/$uid"
[[ -n "${SHIFTDECK_LAUNCH_DOMAIN:-}" ]] && target="$SHIFTDECK_LAUNCH_DOMAIN"
folder="$HOME/Library/LaunchAgents"
plist="$folder/$label.plist"
mkdir -p "$folder"
temp=$(mktemp "$folder/.shiftdeck.XXXXXX")
trap 'rm -f "$temp"' EXIT
/usr/bin/plutil -create xml1 "$temp"
/usr/libexec/PlistBuddy -c "Add Label string $label" "$temp"
/usr/libexec/PlistBuddy -c "Add ProgramArguments array" "$temp"
/usr/bin/plutil -insert ProgramArguments.0 -string "$1" "$temp"
/usr/bin/plutil -insert ProgramArguments.1 -string refresh "$temp"
/usr/bin/plutil -insert ProgramArguments.2 -string --if-due "$temp"
/usr/bin/plutil -insert StartInterval -integer 900 "$temp"
/usr/bin/plutil -insert RunAtLoad -bool YES "$temp"
launchctl bootout "$target/$label" 2>/dev/null || true
mv "$temp" "$plist"
launchctl bootstrap "$target" "$plist"
echo "Installed $label in $target. The CLI checks the configured interval before polling."
