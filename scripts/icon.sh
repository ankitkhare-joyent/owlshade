#!/bin/sh
# Rebuilds scripts/AppIcon.icns from icon.swift.
set -eu
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
swiftc icon.swift -o "$T/icon"
mkdir "$T/AppIcon.iconset"
for s in 16 32 128 256 512; do
    "$T/icon" "$T/AppIcon.iconset/icon_${s}x${s}.png" $s
    "$T/icon" "$T/AppIcon.iconset/icon_${s}x${s}@2x.png" $((s * 2))
done
iconutil -c icns "$T/AppIcon.iconset" -o AppIcon.icns
