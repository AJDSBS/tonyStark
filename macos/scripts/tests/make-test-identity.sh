#!/bin/bash
# Creates a throwaway self-signed code-signing identity in its own keychain, for CI only, and prints its SHA-1.
# Needs RUNNER_TEMP. The keychain is deleted with the runner.
set -euo pipefail
keychain="${RUNNER_TEMP:?RUNNER_TEMP is not set}/tonystark-test.keychain-db"
work="$(mktemp -d)"
password="$(/usr/bin/openssl rand -hex 16)"
cat > "$work/cert.cnf" <<'CNF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Tony Stark CI Test Signing
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout "$work/key.pem" -out "$work/cert.pem" -days 2 -config "$work/cert.cnf" >/dev/null 2>&1
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/id.p12" -passout "pass:$password" >/dev/null 2>&1
security create-keychain -p "$password" "$keychain" >&2
security set-keychain-settings -lut 3600 "$keychain" >&2
security unlock-keychain -p "$password" "$keychain" >&2
security import "$work/id.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >&2
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >&2
existing="$(security list-keychains -d user | tr -d '"')"
# shellcheck disable=SC2086
security list-keychains -d user -s "$keychain" $existing >&2
security find-identity -p codesigning "$keychain" >&2 || true
/usr/bin/openssl x509 -in "$work/cert.pem" -noout -fingerprint -sha1 | sed 's/^.*=//; s/://g'
rm -rf "$work"
