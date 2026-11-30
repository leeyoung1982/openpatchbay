#!/bin/bash
# Creates a self-signed code-signing identity "Patchbay Local Signing" in its
# own keychain (not the login keychain; it is added to the keychain search
# list). build.sh signs the app with it, so
# macOS recognises rebuilt versions as the same app and does not ask for the
# microphone and audio-capture permissions again after every build.
# No sudo. Run once; running it again does nothing.
set -euo pipefail

dir="${HOME}/Library/Application Support/Patchbay/signing"
keychain="${dir}/patchbay-signing.keychain-db"
name="Patchbay Local Signing"

if [ -f "${keychain}" ]; then
    echo "already set up: ${keychain}"
    exit 0
fi

mkdir -p "${dir}"
chmod 700 "${dir}"
umask 077
password="$(/usr/bin/openssl rand -hex 24)"
printf '%s' "${password}" > "${dir}/password"

work="$(mktemp -d)"
cat > "${work}/cert.conf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = ${name}
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "${work}/key.pem" -out "${work}/cert.pem" -config "${work}/cert.conf" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "${work}/key.pem" -in "${work}/cert.pem" \
    -name "${name}" -out "${work}/identity.p12" -passout "pass:${password}"

security create-keychain -p "${password}" "${keychain}"
security set-keychain-settings "${keychain}"
security unlock-keychain -p "${password}" "${keychain}"
security import "${work}/identity.p12" -k "${keychain}" -P "${password}" -T /usr/bin/codesign > /dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "${password}" "${keychain}" > /dev/null

# codesign only finds identities in keychains on the user's search list.
existing=()
while IFS= read -r line; do
    line="${line#*\"}"
    existing+=("${line%\"}")
done < <(security list-keychains -d user)
security list-keychains -d user -s "${existing[@]}" "${keychain}"

/bin/rm -r "${work}"
echo "created: ${keychain}"
