#!/bin/bash
# Signs Fledge.app with a stable local code-signing identity, falling back to
# ad-hoc signing if that isn't possible.
#
# Why: an ad-hoc signature's designated requirement is pinned to the binary's
# cdhash, which changes on every rebuild. macOS TCC (Accessibility, Screen
# Recording, …) ties each grant to the app's designated requirement, so every
# update made previously granted permissions silently stop matching and the
# app reports "not granted" again. A stable self-signed certificate produces
#     designated => identifier "com.fledge.app" and certificate root = H"…"
# which stays identical across rebuilds, so grants survive updates.
#
# The certificate + private key live in a dedicated keychain under
# ~/Library/Application Support/Fledge/Signing (created on first use, never in
# the login keychain). Usage: scripts/sign_app.sh <path/to/App.app>
set -euo pipefail

APP="${1:?usage: sign_app.sh <App.app>}"
SIGN_DIR="$HOME/Library/Application Support/Fledge/Signing"
KC="$SIGN_DIR/FledgeSigning.keychain-db"
KC_PASS="fledge-local-signing"
CN="Fledge Local Signing"

ad_hoc() {
    codesign --force --deep --sign - "$APP" >/dev/null 2>&1
    echo "==> signing: ad-hoc (stable identity unavailable — grants may reset after updates)"
}

create_keychain() {
    mkdir -p "$SIGN_DIR"
    chmod 700 "$SIGN_DIR"
    local tmp
    tmp="$(mktemp -d)"
    local ok=1
    if openssl req -x509 -newkey rsa:2048 -keyout "$tmp/key.pem" -out "$tmp/cert.pem" \
        -days 3650 -nodes -subj "/CN=$CN/O=Fledge" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        -addext "basicConstraints=critical,CA:FALSE" >/dev/null 2>&1; then
        # LibreSSL has no -legacy flag; OpenSSL 3 needs it for the older PBE
        # that `security import` understands.
        if ! openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
            -out "$tmp/id.p12" -passout pass:tmp-pass -name "$CN" >/dev/null 2>&1; then
            openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
                -out "$tmp/id.p12" -passout pass:tmp-pass -name "$CN" >/dev/null 2>&1 || ok=0
        fi
    else
        ok=0
    fi
    if [ "$ok" = "1" ]; then
        security create-keychain -p "$KC_PASS" "$KC" >/dev/null 2>&1 || ok=0
    fi
    if [ "$ok" = "1" ]; then
        security unlock-keychain -p "$KC_PASS" "$KC" >/dev/null 2>&1 || ok=0
    fi
    if [ "$ok" = "1" ]; then
        security import "$tmp/id.p12" -k "$KC" -P tmp-pass -T /usr/bin/codesign -A >/dev/null 2>&1 || ok=0
    fi
    rm -rf "$tmp"
    [ "$ok" = "1" ]
}

if [ ! -f "$KC" ]; then
    if ! create_keychain; then
        rm -f "$KC"
        ad_hoc
        exit 0
    fi
fi

if ! security unlock-keychain -p "$KC_PASS" "$KC" >/dev/null 2>&1; then
    ad_hoc
    exit 0
fi

SHA1="$(security find-identity "$KC" 2>/dev/null | sed -n 's/^ *1) \([0-9A-F]\{40\}\) ".*/\1/p' | head -1 || true)"
if [ -z "$SHA1" ]; then
    ad_hoc
    exit 0
fi

# codesign only looks at keychains in the user's search list; add ours just for
# this invocation and always restore the original list afterwards.
ORIG_KEYS=()
while IFS= read -r line; do
    ORIG_KEYS+=("$line")
done < <(security list-keychains -d user | tr -d '"' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | grep -v '^$')
if [ "${#ORIG_KEYS[@]}" -eq 0 ]; then
    ORIG_KEYS=("$HOME/Library/Keychains/login.keychain-db")
fi

restore_search_list() {
    security list-keychains -d user -s "${ORIG_KEYS[@]}" >/dev/null 2>&1 || true
}
trap restore_search_list EXIT

security list-keychains -d user -s "${ORIG_KEYS[@]}" "$KC" >/dev/null 2>&1 || true
if codesign --force --deep --sign "$SHA1" --timestamp=none "$APP" >/dev/null 2>&1 \
    && codesign --verify --deep --strict "$APP" >/dev/null 2>&1; then
    restore_search_list
    trap - EXIT
    REQ="$(codesign -d -r- "$APP" 2>&1 | grep -o 'certificate root = H"[0-9a-f]*"' | head -1 || true)"
    if [ -n "$REQ" ]; then
        echo "==> signing: stable local identity ($CN, $REQ)"
        exit 0
    fi
fi
restore_search_list
trap - EXIT
ad_hoc
