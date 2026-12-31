#!/bin/bash
# Import the CI identity into a disposable keychain for this build only.
set -euo pipefail
umask 077
: "${MACOS_CERTIFICATE_P12:?Missing MACOS_CERTIFICATE_P12}"
: "${MACOS_CERTIFICATE_PASSWORD:?Missing MACOS_CERTIFICATE_PASSWORD}"

cd "$(dirname "$0")/.."
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dog-signing.XXXXXX")"
export MACOS_SIGN_KEYCHAIN="$work/signing.keychain-db"
# codesign also consults the user search list when resolving the identity by hash.
original_keychains=()
while IFS= read -r path; do
    original_keychains+=("$path")
done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"(.+)"$/\1/')
cleanup() {
    if [[ -f "$MACOS_SIGN_KEYCHAIN" ]]; then
        security list-keychains -d user -s "${original_keychains[@]}"
        security delete-keychain "$MACOS_SIGN_KEYCHAIN"
    fi
    rm -f "$work/certificate.p12"
    rmdir "$work"
}
trap cleanup EXIT

printf '%s' "$MACOS_CERTIFICATE_P12" | /usr/bin/base64 -D > "$work/certificate.p12"
unset MACOS_CERTIFICATE_P12
password="$(openssl rand -hex 32)"
security create-keychain -p "$password" "$MACOS_SIGN_KEYCHAIN"
security set-keychain-settings -lut 3600 "$MACOS_SIGN_KEYCHAIN"
security unlock-keychain -p "$password" "$MACOS_SIGN_KEYCHAIN"
security import "$work/certificate.p12" -k "$MACOS_SIGN_KEYCHAIN" -f pkcs12 \
    -P "$MACOS_CERTIFICATE_PASSWORD" -T /usr/bin/codesign -x
unset MACOS_CERTIFICATE_PASSWORD
rm "$work/certificate.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" \
    "$MACOS_SIGN_KEYCHAIN" >/dev/null
unset password
security list-keychains -d user -s "$MACOS_SIGN_KEYCHAIN" "${original_keychains[@]}"
./scripts/build.py
