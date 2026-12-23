#!/bin/sh
# Creates one self-signed certificate, used only to sign local Owlshade builds.
# macOS ties the Screen Recording grant to it, so rebuilds keep the permission.
# It lives in its own keychain and is not trusted for anything else.
set -eu
KEYCHAIN="$HOME/Library/Keychains/owlshade-signing.keychain-db"
[ -f "$KEYCHAIN" ] && exit 0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/cert.conf" <<CONF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Owlshade Local Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.conf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -out "$TMP/id.p12" -passout pass:owlshade
security create-keychain -p owlshade "$KEYCHAIN"
security unlock-keychain -p owlshade "$KEYCHAIN"
security import "$TMP/id.p12" -k "$KEYCHAIN" -P owlshade -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k owlshade "$KEYCHAIN" >/dev/null
echo "Created a signing certificate in $KEYCHAIN"
