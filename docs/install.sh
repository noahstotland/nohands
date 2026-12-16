#!/bin/sh
# Installs or updates NoHands:  curl -fsSL https://noahstotland.github.io/nohands/install.sh | sh
#
# Downloads NoHands.dmg from the latest release, checks it against the release's NoHands.dmg.sha256, quits a running
# NoHands, copies the app into /Applications and opens it. A file fetched with curl carries no quarantine flag, so this
# skips Apple's Gatekeeper check: the SHA-256 is what vouches for the image. More: docs/installing.md.
# NOHANDS_RELEASE_URL replaces the download folder (for testing, e.g. file:///path/to/build).
set -eu

say() { printf '%s\n' "$*"; }
fail() { printf 'NoHands install: %s\n' "$*" >&2; exit 1; }

main() {
    [ "$(uname -s)" = Darwin ] || fail "NoHands runs on macOS only."
    base="${NOHANDS_RELEASE_URL:-https://github.com/noahstotland/nohands/releases/latest/download}"
    app=/Applications/NoHands.app
    work="$(mktemp -d "${TMPDIR:-/tmp}/nohands-install.XXXXXX")"
    mnt="$work/mnt"
    trap 'hdiutil detach -quiet "$mnt" 2>/dev/null || true; rm -rf "$work"' EXIT
    trap 'exit 1' HUP INT TERM

    say "Downloading NoHands..."
    curl -fsSL -o "$work/NoHands.dmg" "$base/NoHands.dmg" || fail "could not download $base/NoHands.dmg"
    curl -fsSL -o "$work/NoHands.dmg.sha256" "$base/NoHands.dmg.sha256" ||
        fail "could not download the checksum $base/NoHands.dmg.sha256, so nothing was installed."
    want="$(awk 'NR == 1 { print $1 }' "$work/NoHands.dmg.sha256")"
    got="$(shasum -a 256 "$work/NoHands.dmg" | awk '{ print $1 }')"
    [ -n "$want" ] && [ "$want" = "$got" ] ||
        fail "the download's SHA-256 ($got) does not match the release's ($want), so nothing was installed."
    say "Checksum matches."

    mkdir "$mnt"
    hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mnt" "$work/NoHands.dmg" >/dev/null
    [ -d "$mnt/NoHands.app" ] || fail "the image has no NoHands.app."
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$mnt/NoHands.app/Contents/Info.plist")"

    if [ "$(osascript -e "application id \"$id\" is running" 2>/dev/null)" = true ]; then
        say "Quitting NoHands..."
        osascript -e "tell application id \"$id\" to quit" >/dev/null 2>&1 || true
        n=0
        while [ "$(osascript -e "application id \"$id\" is running" 2>/dev/null)" = true ]; do
            n=$((n + 1))
            [ "$n" -le 20 ] || fail "NoHands is still running. Quit it from its menu, then run this again."
            sleep 0.5
        done
    fi

    say "Copying NoHands into /Applications..."
    [ -w /Applications ] || fail "can't write to /Applications. Use an administrator account."
    rm -rf "$app"
    ditto "$mnt/NoHands.app" "$app"
    say "Installed $app. Opening it..."
    open "$app"
}

main "$@"
