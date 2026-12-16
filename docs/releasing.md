# Releasing NoHands

How to build the download that [Install NoHands](installing.md) describes. Back to the [README](../README.md).

## Build the disk image

```bash
scripts/make-installer.sh
```

The script writes `build/NoHands-<version>.dmg`, with the version taken from `CFBundleShortVersionString` in `Resources/Info.plist`. Inside the image:

- the app, signed with the hardened runtime and `Resources/NoHands.entitlements` (microphone and Apple Events), with `nohands-cli` inside at `Contents/MacOS/nohands-cli`, signed the same way first
- a shortcut to Applications
- the window background from `scripts/render-dmg-background.swift`
- the NoHands volume icon

The first run installs [dmgbuild](https://github.com/dmgbuild/dmgbuild) into `build/.dmgbuild-venv`, pinned by hash in `scripts/dmgbuild-requirements.txt`. dmgbuild writes the Finder layout directly, so it needs no Finder scripting.

## Sign and notarize

Without a Developer ID the image is ad-hoc signed, and macOS blocks it on other Macs until the user clicks **Open Anyway** ([steps](installing.md#if-macos-blocks-nohands)). A release for non-technical users needs both of these:

1. **Developer ID Application certificate.** It comes with an Apple Developer Program membership. Once the certificate is in your login keychain, `security find-identity -v -p codesigning` lists it.
2. **Notary credentials.** Store them once in the keychain:

   ```bash
   xcrun notarytool store-credentials nohands-notary --apple-id <apple id> --team-id <TEAMID>
   ```

   The command asks for an app-specific password, which you create at appleid.apple.com.

Then build the image:

```bash
DEVELOPER_ID="Developer ID Application: Your Name (TEAMID)" NOTARY_PROFILE=nohands-notary scripts/make-installer.sh
```

The script signs the app and the image, submits the image to Apple and waits for the result. On success it staples the ticket and checks the image with Gatekeeper. On failure it prints the `notarytool log` command that shows why.

A Developer ID signature also keeps a user's permission grants across updates, because macOS ties them to the signing identity.

## Checklist

1. Bump `CFBundleShortVersionString` and `CFBundleVersion` in `Resources/Info.plist`.
2. Run `swift test`.
3. Build the image with `DEVELOPER_ID` and `NOTARY_PROFILE` set.
4. On a Mac, or a user account, that has never run NoHands, check that:
   - the image opens to the drag window
   - NoHands opens with no Gatekeeper warning
   - the Setup Assistant gets through Permissions, Smart commands and Ready
5. Upload both images and the checksum to a GitHub release. The images are the same file; `scripts/make-installer.sh` writes the second one and its SHA-256:

   ```bash
   ~/.collective-wisdom/scripts/gh.sh release create v<version> build/NoHands-<version>.dmg build/NoHands.dmg build/NoHands.dmg.sha256
   ```

   The website, the README and [Install NoHands](installing.md) download `releases/latest/download/NoHands.dmg`, so a release without `NoHands.dmg` breaks every Download button. The one-line installer (`docs/install.sh`) refuses to install without `NoHands.dmg.sha256`, because the checksum is the only check that path makes.

## The website

The site at <https://noahstotland.github.io/nohands/> is `docs/index.html`, with its images in `docs/site/`. GitHub Pages serves `main` `/docs` as it is (`docs/.nojekyll` turns the build off), so a merge to `main` publishes it within a minute or two. It has no build step and no version number to update.
