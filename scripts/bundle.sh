#!/bin/bash
# scripts/bundle.sh - assemble and sign Roost.app from a release build.
#
# Usage: bundle.sh --bin-dir DIR [--out DIR] [--build N] [--sign auto|adhoc|local]
#
# Assembles Roost.app next to roost and roostd in the release bin dir (the
# installer's --from). Builds in a temp dir that is then renamed into place.
# Runs plutil -lint, signs, and checks with codesign --verify --strict.
# Prints one line: bundle <path> signed <adhoc|Roost Local> cdhash <hash>.
# --build defaults to git rev-list --count HEAD, or 0 without .git.
# Signing: auto uses the Roost Local identity when its dedicated keychain
# exists, otherwise ad-hoc. --sign forces one. Written for bash 3.2.
set -eu
set -o pipefail

log() { printf 'bundle.sh: %s\n' "$*" >&2; }
fail() { printf 'bundle.sh: FAIL: %s\n' "$*" >&2; exit 1; }

BIN_DIR=""
OUT_DIR=""
BUILD=""
SIGN="auto"

while [ $# -gt 0 ]; do
    case "$1" in
        --bin-dir) BIN_DIR="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --build) BUILD="$2"; shift 2 ;;
        --sign) SIGN="$2"; shift 2 ;;
        -h|--help) printf 'usage: bundle.sh --bin-dir DIR [--out DIR] [--build N] [--sign auto|adhoc|local]\n' >&2; exit 0 ;;
        *) fail "unknown argument: $1" ;;
    esac
done

[ -n "$BIN_DIR" ] || fail "missing --bin-dir"
[ -d "$BIN_DIR" ] || fail "bin dir not found: $BIN_DIR"
[ -z "$OUT_DIR" ] && OUT_DIR="$BIN_DIR"

case "$SIGN" in
    auto|adhoc|local) ;;
    *) fail "--sign must be auto, adhoc, or local" ;;
esac

# Locate the script root so VERSION and the template resolve from a staged tree.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TEMPLATE="$REPO_ROOT/packaging/Info.plist.in"
[ -f "$TEMPLATE" ] || fail "missing template: $TEMPLATE"

APP_EXE="$BIN_DIR/RoostApp"
[ -x "$APP_EXE" ] || fail "missing RoostApp executable: $APP_EXE"

# VERSION: prefer the built roost binary, fall back to the source constant.
VERSION=""
if [ -x "$BIN_DIR/roost" ]; then
    VERSION="$("$BIN_DIR/roost" version 2>/dev/null | awk '{print $NF}' || true)"
fi
case "$VERSION" in
    *.*.*) ;;
    *) VERSION="" ;;
esac
if [ -z "$VERSION" ]; then
    SRC_MODELS="$REPO_ROOT/Sources/RoostCore/Models.swift"
    if [ -f "$SRC_MODELS" ]; then
        VERSION="$(sed -n 's/.*public static let version *= *"\([^"]*\)".*/\1/p' "$SRC_MODELS" | head -n 1)"
    fi
fi
[ -n "$VERSION" ] || fail "cannot determine VERSION"

# BUILD: explicit flag, else commit count, else 0.
if [ -z "$BUILD" ]; then
    if [ -d "$REPO_ROOT/.git" ] && command -v git >/dev/null 2>&1; then
        BUILD="$(git -C "$REPO_ROOT" rev-list --count HEAD 2>/dev/null || true)"
    fi
    [ -n "$BUILD" ] || BUILD="0"
fi
case "$BUILD" in
    *[^0-9]*|"") fail "--build must be a number, got: $BUILD" ;;
esac

# Resolve the signing mode.
KEYCHAIN="${ROOST_SIGNING_KEYCHAIN:-$HOME/Library/Keychains/roost-signing.keychain-db}"
WANT="adhoc"
if [ "$SIGN" = "adhoc" ]; then
    WANT="adhoc"
elif [ "$SIGN" = "local" ]; then
    WANT="local"
else
    if [ -f "$KEYCHAIN" ]; then
        WANT="local"
    else
        WANT="adhoc"
    fi
fi

IDENT_SHA=""
DISPLAY_NAME="adhoc"
if [ "$WANT" = "local" ]; then
    [ -f "$KEYCHAIN" ] || fail "signing keychain not found: $KEYCHAIN"
    # Unlock the dedicated keychain when its password file exists (CI temp keychains).
    PASS_FILE="${ROOST_SIGNING_PASSWORD_FILE:-$HOME/Library/Application Support/Roost/signing/keychain.pass}"
    if [ -f "$PASS_FILE" ]; then
        PASS="$(cat "$PASS_FILE")"
        security unlock-keychain -p "$PASS" "$KEYCHAIN" 2>/dev/null || true
    fi
    # find-certificate works over SSH where find-identity hides key-backed identities.
    IDENT_SHA="$(security find-certificate -c 'Roost Local' -Z "$KEYCHAIN" 2>/dev/null | grep 'SHA-1 hash:' | head -n 1 | awk '{print $NF}' || true)"
    [ -n "$IDENT_SHA" ] || fail "Roost Local identity not found in $KEYCHAIN"
    DISPLAY_NAME="Roost Local"
fi

STAGE="$OUT_DIR/.Roost.app.tmp.$$"
DEST="$OUT_DIR/Roost.app"
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

# Info.plist from the template.
sed -e "s/@VERSION@/$VERSION/g" -e "s/@BUILD@/$BUILD/g" "$TEMPLATE" > "$STAGE/Contents/Info.plist"
plutil -lint "$STAGE/Contents/Info.plist" >/dev/null || fail "plutil -lint failed"

# Executable, renamed.
cp -p "$APP_EXE" "$STAGE/Contents/MacOS/Roost"
chmod 755 "$STAGE/Contents/MacOS/Roost"

# Icon when committed.
if [ -f "$REPO_ROOT/packaging/AppIcon.icns" ]; then
    cp -p "$REPO_ROOT/packaging/AppIcon.icns" "$STAGE/Contents/Resources/AppIcon.icns"
else
    log "warning: packaging/AppIcon.icns missing, bundling without an icon"
fi

# Atomic replace.
rm -rf "$DEST"
mv "$STAGE" "$DEST"

# Sign. codesign has no --keychain flag: it finds identities through the user
# keychain search list. For local signing, prepend the dedicated keychain to
# the user search list transiently and restore it before exiting (trap-guarded,
# so even a signing failure restores the list). cert.sh itself never touches
# the search list.
SAVED_SEARCH_LIST=""
restore_search_list() {
    if [ -n "$SAVED_SEARCH_LIST" ] && [ -f "$SAVED_SEARCH_LIST" ]; then
        orig=()
        while IFS= read -r line; do
            [ -n "$line" ] || continue
            # Index assignment: "${arr[@]}" append trips set -u on bash 3.2.
            orig[${#orig[@]}]="$line"
        done < "$SAVED_SEARCH_LIST"
        # Empty-array expansion trips set -u on bash 3.2, so branch on the count.
        if [ "${#orig[@]}" -gt 0 ]; then
            security list-keychains -d user -s "${orig[@]}" 2>/dev/null || true
        else
            security list-keychains -d user -s 2>/dev/null || true
        fi
        rm -f "$SAVED_SEARCH_LIST"
        SAVED_SEARCH_LIST=""
    fi
}
if [ "$WANT" = "local" ]; then
    SAVED_SEARCH_LIST="$(mktemp "${TMPDIR:-/tmp}/roost-search-list.XXXXXX")"
    trap restore_search_list EXIT
    # Current user search list, one unquoted path per line.
    cur=()
    while IFS= read -r line; do
        path="$(printf '%s' "$line" | sed 's/^ *"//;s/" *$//')"
        [ -n "$path" ] || continue
        # Index assignment: "${arr[@]}" append trips set -u on bash 3.2.
        cur[${#cur[@]}]="$path"
        printf '%s\n' "$path" >> "$SAVED_SEARCH_LIST"
    done <<EOF
$(security list-keychains -d user 2>/dev/null || true)
EOF
    # Empty-array expansion trips set -u on bash 3.2, so branch on the count.
    if [ "${#cur[@]}" -gt 0 ]; then
        security list-keychains -d user -s "$KEYCHAIN" "${cur[@]}" 2>/dev/null \
            || fail "cannot stage signing keychain in search list"
    else
        security list-keychains -d user -s "$KEYCHAIN" 2>/dev/null \
            || fail "cannot stage signing keychain in search list"
    fi
    codesign --force --sign "$IDENT_SHA" "$DEST" || fail "codesign (Roost Local) failed"
    restore_search_list
    trap - EXIT
else
    codesign --force --sign - "$DEST" || fail "codesign (ad-hoc) failed"
fi
codesign --verify --strict --verbose=2 "$DEST" 2>&1 | head -n 5 >&2 || fail "codesign --verify --strict failed"

CDHASH="$(codesign -dv --verbose=4 "$DEST" 2>&1 | grep 'CDHash=' | head -n 1 | sed 's/.*CDHash=//' || true)"
[ -n "$CDHASH" ] || fail "cannot read CDHash"

printf 'bundle %s signed %s cdhash %s\n' "$DEST" "$DISPLAY_NAME" "$CDHASH"
