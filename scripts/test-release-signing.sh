#!/usr/bin/env bash
# Signs and packages an app as a release does, with a certificate made up on the spot and
# without Apple's notary service. For the macOS job in CI. It changes the user's keychain
# search list, so don't run it on a Mac you use.
#
# Usage: scripts/test-release-signing.sh path/to/ClipCut.app
set -euo pipefail
app="$(cd "$1" && pwd)"
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'hdiutil detach -quiet "$scratch/image" 2>/dev/null || true; rm -rf "$scratch"' EXIT

make_certificate() { # name, common name
    cat > "$scratch/$1.conf" <<CONF
[req]
distinguished_name = name
x509_extensions = usage
prompt = no
[name]
CN = $2
[usage]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CONF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 60 -config "$scratch/$1.conf" \
        -keyout "$scratch/$1.key" -outform der -out "$scratch/$1.cer" 2> /dev/null
}
make_certificate good "Developer ID Application: Throwaway (TEST)"
make_certificate other "Apple Development: Throwaway (TEST)"

sign() { # key, certificate, options for sign-release.sh
    local key="$scratch/$1.key" certificate="$scratch/$2.cer"
    shift 2
    # The way the app travels from the build job to the signing job.
    rm -rf "$scratch/app"
    ditto -c -k --norsrc --noextattr --keepParent "$app" "$scratch/ClipCut.zip"
    scripts/unpack-app.py "$scratch/ClipCut.zip" "$scratch/app"
    DEVELOPER_ID_KEY="$(cat "$key")" DEVELOPER_ID_CERTIFICATE="$(base64 -i "$certificate")" \
        scripts/sign-release.sh "$@" "$scratch/app/ClipCut.app" "$scratch/out" > "$scratch/log" 2>&1
}
refuses() { # what, the words expected in the log, the command
    local what="$1" words="$2"
    shift 2
    if "$@" || ! grep -qF "$words" "$scratch/log"; then
        cat "$scratch/log"
        echo "::error::Signing did not refuse $what."
        exit 1
    fi
    echo "Signing refuses $what."
}
refuses "a certificate of another kind" "not a Developer ID" sign other other --without-notarizing
refuses "a key of another certificate" "is not the key of" sign other good --without-notarizing
refuses "a release without the notary key" "NOTARY_KEY is empty" sign good good

if ! sign good good --without-notarizing; then
    cat "$scratch/log"
    echo "::error::Signing with a throwaway certificate failed."
    exit 1
fi
cat "$scratch/log"
if grep -qF -- "$(sed -n 2p "$scratch/good.key")" "$scratch/log"; then
    echo "::error::sign-release.sh printed the private key."
    exit 1
fi

mkdir "$scratch/image"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$scratch/image" "$scratch/out/ClipCut.dmg"
if [ "$(ls -A "$scratch/image")" != $'Applications\nClipCut.app' ]; then
    ls -lA "$scratch/image"
    echo "::error::The image holds something besides ClipCut.app and a link to Applications."
    exit 1
fi
for signed in "$scratch/out/ClipCut.dmg" "$scratch/image/ClipCut.app"; do
    codesign --verify --strict "$signed"
    if ! grep -qF "Authority=Developer ID Application: Throwaway (TEST)" <<< "$(codesign --display --verbose=2 "$signed" 2>&1)"; then
        echo "::error::$(basename "$signed") is not signed with the certificate it was given."
        exit 1
    fi
done
hdiutil detach -quiet -force "$scratch/image"

# sign-release.sh counts on this to find the ticket of an earlier run.
code_hash() { codesign --display --verbose=4 "$scratch/app/ClipCut.app" 2>&1 | sed -n 's/^CDHash=//p'; }
first="$(code_hash)"
if ! sign good good --without-notarizing; then
    cat "$scratch/log"
    exit 1
fi
if [ -z "$first" ] || [ "$first" != "$(code_hash)" ]; then
    echo "::error::Signing the same app twice gave two code hashes: '$first', '$(code_hash)'."
    exit 1
fi

if scripts/check-release.sh "$scratch/out/ClipCut.dmg" > "$scratch/log" 2>&1 || ! grep -qF "failed to satisfy" "$scratch/log"; then
    cat "$scratch/log"
    echo "::error::check-release.sh did not refuse an image that Apple neither signed nor notarized."
    exit 1
fi
echo "A release that is not notarized is refused."
