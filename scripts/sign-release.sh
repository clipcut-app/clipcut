#!/usr/bin/env bash
# Signs a built ClipCut.app with a Developer ID, has Apple notarize it, and puts it in a
# notarized ClipCut.dmg. The release workflow runs this in the `release` environment, the
# only place that has the secrets. Nothing from the app is run here.
#
# Usage: scripts/sign-release.sh [--without-notarizing] path/to/ClipCut.app output-folder
#
# DEVELOPER_ID_KEY          the certificate's private key, PEM
# DEVELOPER_ID_CERTIFICATE  the certificate Apple issued (.cer), in base64
# NOTARY_KEY                the App Store Connect team key (.p8)
# NOTARY_KEY_ID, NOTARY_ISSUER_ID
#
# --without-notarizing is for the test in CI, which has a throwaway certificate.
set -euo pipefail

notarizing=true
timestamp=--timestamp
if [ "${1:-}" = "--without-notarizing" ]; then
    notarizing=false
    # A test in CI shouldn't fail because Apple's time server is away.
    timestamp=--timestamp=none
    shift
fi
if [ $# -ne 2 ]; then
    echo "usage: $0 [--without-notarizing] path/to/ClipCut.app output-folder" >&2
    exit 64
fi
app="$(cd "$1" && pwd)"
mkdir -p "$2"
out="$(cd "$2" && pwd)"
cd "$(dirname "$0")/.."

needed=(DEVELOPER_ID_KEY DEVELOPER_ID_CERTIFICATE)
if "$notarizing"; then needed+=(NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER_ID); fi
for name in "${needed[@]}"; do
    if [ -z "${!name:-}" ]; then
        echo "::error::$name is empty. Set it in the release environment's secrets."
        exit 1
    fi
done

umask 077
work="$(mktemp -d)"
keychain="$work/release.keychain-db"
cleanup() {
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

# printf is built into bash, so none of the secrets shows up in the list of processes.
printf '%s\n' "$DEVELOPER_ID_KEY" > "$work/key.pem"
printf '%s' "$DEVELOPER_ID_CERTIFICATE" | base64 --decode > "$work/certificate.cer"
printf '%s\n' "${NOTARY_KEY:-}" > "$work/notary.p8"
notary=(--key "$work/notary.p8" --key-id "${NOTARY_KEY_ID:-}" --issuer "${NOTARY_ISSUER_ID:-}")
# The tools started below don't need them.
unset DEVELOPER_ID_KEY DEVELOPER_ID_CERTIFICATE NOTARY_KEY NOTARY_KEY_ID NOTARY_ISSUER_ID

openssl=/usr/bin/openssl
"$openssl" x509 -inform der -in "$work/certificate.cer" -out "$work/certificate.pem"
subject="$("$openssl" x509 -in "$work/certificate.pem" -noout -subject)"
if [[ "$subject" != *"Developer ID Application: "* ]]; then
    echo "::error::DEVELOPER_ID_CERTIFICATE is not a Developer ID Application certificate."
    exit 1
fi
if [ "$("$openssl" x509 -in "$work/certificate.pem" -noout -pubkey)" != "$("$openssl" pkey -in "$work/key.pem" -pubout)" ]; then
    echo "::error::DEVELOPER_ID_KEY is not the key of DEVELOPER_ID_CERTIFICATE."
    exit 1
fi
if ! "$openssl" x509 -in "$work/certificate.pem" -noout -checkend $((30 * 24 * 3600)) > /dev/null; then
    echo "::warning::The Developer ID certificate expires within 30 days. Apple issues them for a year."
fi

# For the temporary files only. `security` takes it as an argument, so it is no secret here.
password="$("$openssl" rand -hex 24)"
"$openssl" pkcs12 -export -inkey "$work/key.pem" -in "$work/certificate.pem" \
    -out "$work/identity.p12" -passout "pass:$password"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings "$keychain" # Never locks by itself.
security unlock-keychain -p "$password" "$keychain"
security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign > /dev/null
# Without this, codesign asks for the password in a window nobody sees.
security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" > /dev/null
rm "$work/identity.p12" "$work/key.pem"
# codesign finds the key and Apple's intermediate certificate through the search list.
security list-keychains -d user -s "$keychain" login.keychain-db
identity="$("$openssl" x509 -in "$work/certificate.pem" -noout -fingerprint -sha1 | sed 's/.*=//; s/://g')"

# For what now and then fails for a moment: Apple's time server, a ticket that is not out
# yet, and "Resource busy" from hdiutil.
retry() {
    local attempt
    for attempt in 1 2 3 4; do
        if "$@"; then return 0; fi
        echo "Attempt $attempt of 4 failed: $1 $2"
        sleep $((attempt * 5))
    done
    return 1
}
sign() { retry codesign --force --sign "$identity" "$timestamp" "$@"; }

notarize() {
    local result="$work/result.json" status id
    echo "Sending $(basename "$1") to Apple's notary service."
    # Most take minutes. The first ones of a new team can take hours. What notarytool writes at
    # the time limit isn't documented, so the answer is printed when it isn't a yes.
    xcrun notarytool submit "$1" "${notary[@]}" --no-progress --wait --timeout 150m \
        --output-format json > "$result" || true
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || true)"
    id="$(plutil -extract id raw -o - "$result" 2>/dev/null || true)"
    if [[ "$id" =~ ^[0-9a-fA-F-]{36}$ ]]; then
        echo "Submission $id"
        xcrun notarytool log "$id" "${notary[@]}" || true
    fi
    # notarytool can exit with 0 for a file Apple refused, so only the word counts.
    if [ "$status" != "Accepted" ]; then
        cat "$result"
        if [ "$status" = "In Progress" ]; then
            echo "::error::Apple is still looking at $(basename "$1"). Run the failed jobs again later."
        else
            echo "::error::Apple did not notarize $(basename "$1")."
        fi
        return 1
    fi
}

# Everything inside the app is signed before the app itself. Today that is nothing: the
# bundle has one executable. codesign fails here if unsigned code is added.
sign --options runtime --entitlements App/ClipCut.entitlements "$app"
codesign --verify --strict --verbose=2 "$app"
if "$notarizing"; then
    # The app carries its own ticket, so it opens without a network once it left the image.
    # A ticket is for the code's hash, which is the same each time this app is signed. So if an
    # earlier run gave up waiting and Apple has accepted the app since, its ticket is there.
    if xcrun stapler staple "$app" > /dev/null 2>&1; then
        echo "Apple has notarized this app already."
    else
        ditto -c -k --keepParent "$app" "$work/ClipCut.zip"
        notarize "$work/ClipCut.zip"
        retry xcrun stapler staple "$app"
    fi
fi

mkdir "$work/image"
ditto "$app" "$work/image/ClipCut.app"
ln -s /Applications "$work/image/Applications"
chmod -R go=u-w "$work/image"
dmg="$out/ClipCut.dmg"
retry hdiutil create -ov -volname ClipCut -srcfolder "$work/image" -fs HFS+ -format UDZO "$dmg"
hdiutil verify -quiet "$dmg"
sign "$dmg"
if "$notarizing"; then
    notarize "$dmg"
    retry xcrun stapler staple "$dmg"
fi
chmod 644 "$dmg"
