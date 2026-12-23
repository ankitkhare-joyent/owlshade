#!/bin/sh
# Builds dist/Owlshade.dmg for a GitHub release. Always release from the same
# Mac: macOS ties each user's permission to the signing certificate, so a new
# one would make everybody allow Owlshade again after updating.
set -eu
cd "$(dirname "$0")/.."
make app
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R dist/Owlshade.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
codesign --verify --strict "$STAGE/Owlshade.app"
rm -f dist/Owlshade.dmg
hdiutil create -quiet -volname Owlshade -srcfolder "$STAGE" -fs HFS+ -format UDZO dist/Owlshade.dmg
shasum -a 256 dist/Owlshade.dmg
