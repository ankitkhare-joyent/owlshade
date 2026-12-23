#!/bin/sh
# Signs an app with the local Owlshade certificate. codesign only looks in the
# keychain search list, so the signing keychain joins it for the duration.
set -eu
KEYCHAIN="$HOME/Library/Keychains/owlshade-signing.keychain-db"
"$(dirname "$0")/setup-signing.sh"
security unlock-keychain -p owlshade "$KEYCHAIN"
HASH=$(security find-identity -p codesigning "$KEYCHAIN" | awk '/Owlshade Local Signing/ {print $2; exit}')
security list-keychains -d user | sed 's/^ *"//; s/"$//' > "${TMPDIR:-/tmp}/owlshade-keychains.$$"
restore() {
    set --
    while IFS= read -r k; do [ "$k" = "$KEYCHAIN" ] || set -- "$@" "$k"; done < "${TMPDIR:-/tmp}/owlshade-keychains.$$"
    security list-keychains -d user -s "$@"
    rm -f "${TMPDIR:-/tmp}/owlshade-keychains.$$"
}
trap restore EXIT
OLD=$(cat "${TMPDIR:-/tmp}/owlshade-keychains.$$")
IFS='
'
# shellcheck disable=SC2086 # one path per line
security list-keychains -d user -s $OLD "$KEYCHAIN"
codesign --force --sign "$HASH" "$1"
