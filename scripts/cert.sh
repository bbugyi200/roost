#!/bin/bash
# scripts/cert.sh - create the self-signed "Roost Local" code-signing identity.
#
# Idempotent. Creates an RSA 2048 self-signed certificate (codeSigning EKU,
# 10 years) with openssl and imports it into the dedicated
# ~/Library/Keychains/roost-signing.keychain-db with -T /usr/bin/codesign,
# then runs set-key-partition-list and set-keychain-settings with no auto-lock.
# The keychain password lives in
# ~/Library/Application Support/Roost/signing/keychain.pass (0600, dir 0700)
# and is never printed or traced. Adds no trust settings and never changes
# the keychain search list. bundle.sh temporarily prepends the dedicated
# keychain to the user's search list while codesign resolves the identity SHA-1,
# then a trap restores the list. cert.sh itself never touches the search list.
#
# Overrides for tests: ROOST_SIGNING_KEYCHAIN, ROOST_SIGNING_PASSWORD_FILE.
# Scope: never run on Bryan's Mac outside the mac phase, which runs it only
# if the signing evidence demands. CI uses temp paths under $RUNNER_TEMP.
# Written for bash 3.2 (macOS system bash).
set -eu
set -o pipefail

CERT_CN="Roost Local"
KEYCHAIN="${ROOST_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/roost-signing.keychain-db}"
PASS_FILE="${ROOST_SIGNING_PASSWORD_FILE:-$HOME/Library/Application Support/Roost/signing/keychain.pass}"

log() { printf 'cert.sh: %s\n' "$*" >&2; }
fail() { printf 'cert.sh: FAIL: %s\n' "$*" >&2; exit 1; }

case "$(uname -s)" in
    Darwin) ;;
    *) fail "cert.sh runs on macOS only" ;;
esac
command -v security >/dev/null 2>&1 || fail "security is required"
command -v openssl >/dev/null 2>&1 || fail "openssl is required"
command -v codesign >/dev/null 2>&1 || fail "codesign is required"

# Existing identity short-circuits: idempotent. find-certificate lists the cert
# without private-key access, so this works over SSH where find-identity hides
# key-backed identities.
if [ -f "$KEYCHAIN" ]; then
    if security find-certificate -c "$CERT_CN" "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_CN"; then
        log "identity exists in $KEYCHAIN"
        exit 0
    fi
fi

# Password file (0600, dir 0700). Generate once, reuse after.
PASS_DIR="$(dirname "$PASS_FILE")"
mkdir -p "$PASS_DIR"
chmod 700 "$PASS_DIR" 2>/dev/null || true
if [ -f "$PASS_FILE" ]; then
    PASS="$(cat "$PASS_FILE")"
    [ -n "$PASS" ] || fail "empty password file: $PASS_FILE"
else
    PASS="$(openssl rand -hex 32)"
    printf '%s' "$PASS" > "$PASS_FILE"
    chmod 600 "$PASS_FILE" 2>/dev/null || true
fi
chmod 600 "$PASS_FILE" 2>/dev/null || true

# Dedicated keychain.
if [ ! -f "$KEYCHAIN" ]; then
    security create-keychain -p "$PASS" "$KEYCHAIN"
fi
chmod 600 "$KEYCHAIN" 2>/dev/null || true

TMP="$(mktemp -d "${TMPDIR:-/tmp}/roost-cert.XXXXXX")"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

cat > "$TMP/openssl.cnf" <<'EOF'
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = Roost Local
[ ext ]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

# Self-signed RSA 2048, 10 years.
openssl req -x509 -newkey rsa:2048 \
    -keyout "$TMP/roost-local.key" \
    -out "$TMP/roost-local.cer" \
    -days 3650 -nodes \
    -config "$TMP/openssl.cnf" \
    >/dev/null 2>&1 || fail "openssl req failed"
# -legacy uses the 3DES PBE that macOS security import reads (OpenSSL 3+
# defaults to AES, which fails with "MAC verification failed").
if ! openssl pkcs12 -export -legacy \
    -in "$TMP/roost-local.cer" \
    -inkey "$TMP/roost-local.key" \
    -out "$TMP/roost-local.p12" \
    -passout "pass:$PASS" \
    >/dev/null 2>&1; then
    openssl pkcs12 -export \
        -in "$TMP/roost-local.cer" \
        -inkey "$TMP/roost-local.key" \
        -out "$TMP/roost-local.p12" \
        -passout "pass:$PASS" \
        >/dev/null 2>&1 || fail "openssl pkcs12 failed"
fi

security import "$TMP/roost-local.p12" \
    -k "$KEYCHAIN" -P "$PASS" \
    -T /usr/bin/codesign \
    >/dev/null 2>&1 || fail "security import failed"

# Let codesign use the key without a GUI prompt; no trust settings are added.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KEYCHAIN" \
    >/dev/null 2>&1 || fail "set-key-partition-list failed"
# No auto-lock timeout.
security set-keychain-settings "$KEYCHAIN" \
    >/dev/null 2>&1 || fail "set-keychain-settings failed"
security unlock-keychain -p "$PASS" "$KEYCHAIN" \
    >/dev/null 2>&1 || true

if security find-certificate -c "$CERT_CN" "$KEYCHAIN" 2>/dev/null | grep -q "$CERT_CN"; then
    log "created identity in $KEYCHAIN"
    exit 0
fi
fail "identity missing after import"
