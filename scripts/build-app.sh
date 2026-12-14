#!/bin/sh
set -eu

project=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$project"
swift build -c release --product VirtualizationManager
bin=$(swift build -c release --show-bin-path)
app="$project/.build/VirtualizationManager.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 0755 "$bin/VirtualizationManager" "$app/Contents/MacOS/VirtualizationManager"
install -m 0644 "$project/Support/Info.plist" "$app/Contents/Info.plist"
ditto "$bin/VirtualizationManager_VMBar.bundle" "$app/Contents/Resources/VirtualizationManager_VMBar.bundle"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"
