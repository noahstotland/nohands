#!/usr/bin/env bash
# Builds build/NoHands-<version>.dmg, the download for people who don't build from source: the app and an Applications
# shortcut on a designed background. Steps and the release checklist: docs/releasing.md.
#
#   DEVELOPER_ID    "Developer ID Application: Name (TEAMID)". Signs with the hardened runtime and a secure timestamp.
#   NOTARY_PROFILE  A notarytool keychain profile (xcrun notarytool store-credentials). Notarizes and staples the image,
#                   so it opens on any Mac with no warning. Needs DEVELOPER_ID.
#
# Without DEVELOPER_ID the app is ad-hoc signed: fine for testing on this Mac, but on other Macs macOS blocks it until
# the user clicks Open Anyway in System Settings > Privacy & Security.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -ne 0 ]; then echo "usage: [DEVELOPER_ID=...] [NOTARY_PROFILE=...] scripts/make-installer.sh" >&2; exit 2; fi
if [ -n "${NOTARY_PROFILE:-}" ] && [ -z "${DEVELOPER_ID:-}" ]; then
    echo "error: NOTARY_PROFILE needs DEVELOPER_ID (Apple notarizes only Developer ID signed apps)" >&2
    exit 2
fi

APP=build/NoHands.app
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
DMG="build/NoHands-$VERSION.dmg"
WORK=build/dmg
VENV=build/.dmgbuild-venv

# 1. The app, without the local-model offer (the Setup Assistant makes it on the user's Mac).
scripts/bundle.sh --no-local-model >/dev/null

# 2. Sign: hardened runtime with the entitlements it needs; a timestamp only with a real identity.
sign_args=(--force --options runtime --entitlements Resources/NoHands.entitlements --sign "${DEVELOPER_ID:--}")
if [ -n "${DEVELOPER_ID:-}" ]; then sign_args+=(--timestamp); fi
# The command-line tool inside is signed first, the same way (its enroll and bench commands use the microphone):
# notarization refuses an app with an unsigned executable inside (NH-256).
codesign "${sign_args[@]}" "$APP/Contents/MacOS/nohands-cli"
codesign "${sign_args[@]}" "$APP"
codesign --verify --strict --deep "$APP"

# 3. The window background, 1x and 2x in one TIFF.
rm -rf "$WORK"
mkdir -p "$WORK"
swift scripts/render-dmg-background.swift "$WORK"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$WORK/background.tiff" 2>/dev/null

# 4. The image. dmgbuild writes the Finder layout directly, so no Finder scripting (or Automation prompt) is needed.
if [ ! -x "$VENV/bin/dmgbuild" ]; then
    python3 -m venv "$VENV"
    "$VENV/bin/pip" install --quiet --disable-pip-version-check --require-hashes --no-deps -r scripts/dmgbuild-requirements.txt
fi
rm -f "$DMG"
"$VENV/bin/dmgbuild" -s scripts/dmg-settings.py -D app="$APP" -D background="$WORK/background.tiff" \
    -D icon=Resources/AppIcon.icns "NoHands" "$DMG" >/dev/null

# 5. Sign, notarize and staple the image.
if [ -n "${DEVELOPER_ID:-}" ]; then
    codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "Notarizing (usually a few minutes)..." >&2
    result="$WORK/notary.json"
    xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$result"
    status="$(plutil -extract status raw -o - "$result" 2>/dev/null || echo unknown)"
    if [ "$status" != "Accepted" ]; then
        id="$(plutil -extract id raw -o - "$result" 2>/dev/null || echo '?')"
        echo "error: notarization $status. Details: xcrun notarytool log $id --keychain-profile $NOTARY_PROFILE" >&2
        exit 1
    fi
    xcrun stapler staple "$DMG" >&2
    spctl --assess --type open --context context:primary-signature "$DMG"
elif [ -n "${DEVELOPER_ID:-}" ]; then
    echo "warning: signed but not notarized; set NOTARY_PROFILE so Gatekeeper opens it without a warning." >&2
else
    echo "warning: ad-hoc signed. Other Macs block it until the user clicks Open Anyway in Privacy & Security;" >&2
    echo "         set DEVELOPER_ID and NOTARY_PROFILE for a release (docs/releasing.md)." >&2
fi

# 6. The same image under a name with no version, for the release. The website and the README download
# releases/latest/download/NoHands.dmg, which only exists while every release carries an asset of that name.
cp -f "$DMG" build/NoHands.dmg
# Its SHA-256, which the one-line installer (docs/install.sh) checks before it installs anything.
(cd build && shasum -a 256 NoHands.dmg > NoHands.dmg.sha256)

echo "$(pwd)/$DMG"
