#!/bin/sh
# Build, sign, notarize and staple a distributable disk image,
# build/MarkdownEditor-<version>.dmg.
#
# Requirements (one-time setup):
# - A "Developer ID Application" certificate in the keychain.
# - Notary credentials stored in the keychain, e.g.:
#     xcrun notarytool store-credentials notary \
#         --apple-id <Apple ID> --team-id <Team ID>
#
# Environment variables:
#   SIGN_ID         signing identity (default: the first
#                   "Developer ID Application" identity found)
#   NOTARY_PROFILE  notarytool keychain profile (default: notary)
#   SKIP_NOTARIZE   set to 1 to sign only (for a local test)
#   PUBLISH         set to 1 to publish the notarized DMG via gh
#                   (push the release commit first)
set -eu

cd "$(dirname "$0")/.."

APP_NAME="Markdown Editor"
APP_DIR="build/$APP_NAME.app"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
SKIP_NOTARIZE="${SKIP_NOTARIZE:-0}"

if [ -z "${SIGN_ID:-}" ]; then
    SIGN_ID="$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' \
        | head -n 1)"
fi
if [ -z "$SIGN_ID" ]; then
    echo "error: no Developer ID Application identity found;" \
        "set SIGN_ID" >&2
    exit 1
fi
echo "Signing as: $SIGN_ID"

scripts/build-app.sh

PLIST="$APP_DIR/Contents/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy \
    -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy \
    -c 'Print :CFBundleIdentifier' "$PLIST")"
case "$BUNDLE_ID" in
com.example.*)
    echo "warning: CFBundleIdentifier is the placeholder" \
        "$BUNDLE_ID; change it in scripts/build-app.sh" >&2
    ;;
esac
DMG="build/MarkdownEditor-$VERSION.dmg"

# Sign the app with the hardened runtime and a secure timestamp,
# both required for notarization.
codesign --force --timestamp --options runtime \
    --sign "$SIGN_ID" "$APP_DIR"
codesign --verify --strict --verbose=2 "$APP_DIR"

# Disk image with an /Applications link for drag-and-drop install.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT
cp -R "$APP_DIR" "$STAGE_DIR/"
ln -s /Applications "$STAGE_DIR/Applications"
rm -f "$DMG"
# APFS volume, LZFSE-compressed (ULFO): the app needs macOS 27 anyway.
diskutil image create from --format ULFO --volumeName "$APP_NAME" \
    "$STAGE_DIR" "$DMG"
codesign --force --timestamp --sign "$SIGN_ID" "$DMG"

if [ "$SKIP_NOTARIZE" = 1 ]; then
    echo "Created $DMG (signed, not notarized)"
    exit 0
fi

# Notarizing the disk image also covers the app inside it.
xcrun notarytool submit "$DMG" \
    --keychain-profile "$NOTARY_PROFILE" --wait \
    | tee /dev/stderr \
    | grep '^ *status: Accepted' >/dev/null || {
    echo "error: notarization failed; see the log with" \
        "xcrun notarytool log <id> --keychain-profile" \
        "$NOTARY_PROFILE" >&2
    exit 1
}
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature \
    --verbose "$DMG"

echo "Created $DMG"

if [ "${PUBLISH:-0}" = 1 ]; then
    gh release create "v$VERSION" "$DMG" \
        --target "$(git rev-parse HEAD)" \
        --title "$APP_NAME $VERSION" \
        --generate-notes
fi
