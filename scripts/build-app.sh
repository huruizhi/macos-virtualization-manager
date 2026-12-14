#!/bin/sh
set -eu

project=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$project"
swift build -c release --product VirtualizationManager
bin=$(swift build -c release --show-bin-path)
app="$project/.build/VM Deck.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 0755 "$bin/VirtualizationManager" "$app/Contents/MacOS/VirtualizationManager"
install -m 0644 "$project/Support/Info.plist" "$app/Contents/Info.plist"
ditto "$bin/VirtualizationManager_VMBar.bundle" "$app/Contents/Resources/VirtualizationManager_VMBar.bundle"
swiftc "$project/Sources/VMBar/DeckMark.swift" "$project/Support/render-app-icon.swift" -o "$project/.build/render-app-icon"
"$project/.build/render-app-icon" "$project/.build/VMDeck.iconset"
iconutil -c icns "$project/.build/VMDeck.iconset" -o "$app/Contents/Resources/VMDeck.icns"
plutil -lint "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$app"
