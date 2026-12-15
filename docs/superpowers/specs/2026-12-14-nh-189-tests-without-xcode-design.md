# NH-189: Run the tests on a Mac with only the Command Line Tools

**Date:** 2026-12-14
**Status:** Shipped
**Ticket:** [NH-189](https://github.com/noahstotland/nohands/issues/189)
**Shipped:** in PR #190, as specified

## Goal

`swift test` does not compile on a Mac that has the Command Line Tools and no Xcode. Two test files import `XCTest`, which the Command Line Tools do not ship, so the whole test target fails with `no such module 'XCTest'`. Every other test file uses Swift Testing, which the Command Line Tools do ship, but SwiftPM does not search its folder without Xcode. Agents and contributors on such a Mac cannot run the suite.

## What gets built

1. `Tests/NoHandsCoreTests/MenuShortcutTests.swift` and `Tests/NoHandsCoreTests/PackDraftTests.swift` become Swift Testing suites with the same tables and cases. No file under `Tests/` imports `XCTest`.
2. `scripts/test.sh` runs `swift test`. When `xcode-select -p` ends in `CommandLineTools`, it adds the framework and library search paths (and rpaths) for the Swift Testing copy under that folder. It always passes `--disable-keychain`, because SwiftPM otherwise asks the keychain for github.com credentials before downloading FluidAudio's binary artifact, and that prompt hangs an unattended shell. Extra arguments pass through.
3. `CONTRIBUTING.md` and `README.md` name `scripts/test.sh` as the way to run the tests without Xcode.

## Calls I made

- `docs/agents/project.md` is not changed. Its Test row holds the command the team scripts read, and `swift test` stays right for a Mac with Xcode. The ticket's Scope named that file; the note goes in `CONTRIBUTING.md` and `README.md` instead.
- Both converted files had not compiled on the Macs the agents use, so their expectations were never checked there. Any case that turns out stale is corrected to the shipped behaviour and named in the PR.
- No CI is added. The repo has none, and that is its own ticket.

## Testing

`scripts/test.sh` runs the whole suite green on a Mac with only the Command Line Tools. `scripts/test.sh --filter MenuShortcutTests` runs one suite.
