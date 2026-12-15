# NH-200: Settle the screen from Accessibility notifications: Plan

Spec: `docs/superpowers/specs/2026-12-14-nh-200-notification-settle-design.md`

0. Verify throughout: `swift build --disable-keychain` clean (Swift 6 strict concurrency, no `@unchecked Sendable`, no `@preconcurrency`), `scripts/test.sh` green.
1. Core decision: `Sources/NoHandsCore/NoticeSettle.swift` (`ScreenNotice`, `NoticeLog`, `KeptStamp`, `SettleVerdict`, `NoticeSettle.verdict`, `NoticeSettle.mayReuse(after:)`). Test: `Tests/NoHandsCoreTests/NoticeSettleTests.swift`, one table for the verdict, one for the kept read (each notice kind, app switch, frontmost, age, never-heard app, other pid), one for `mayReuse(after:)`.
2. Config key: `AppConfig.settleQuietMs` (default 150, clamp 0 to 2000, decode, coding key). Test: extend the task-loop default and clamp checks in `Tests/NoHandsCoreTests/AppConfigTests.swift`.
3. Watcher: `Sources/NoHandsMac/ScreenWatcher.swift` (`ScreenWatching`, `ScreenWatcher.shared`, the main-actor `AXObserver` subscription and its C callback). No unit test (Accessibility); its state is the Core `NoticeLog` tested in task 1.
4. Kept read: `ScreenObserver` gets `watcher`, the kept native walk with its `KeptStamp`, and `observe(..., reuse:)`. Test: one table test in `Tests/NoHandsMacTests/ScreenObserverTests.swift` with a fake watcher (reuse unchanged: no walk; after a notice or without reuse: a walk).
5. Settle: `TaskRunner.settle` reuses on `.none`, and `settleOnNotices` for `oneLook` and `full` after a step; `observeTimed` passes `reuse`. Test: one table test in `Tests/NoHandsMacTests/TaskRunnerTests.swift` with a fake watcher (no notice: one observation after the grace; notices: read after quiet; app never heard: polls as before).
6. Wiring: `watcher: ScreenWatcher.shared` in `Sources/NoHands/AppDelegate.swift` (two places), `Sources/nohands-cli/main.swift` (`task`), `Sources/nohands-cli/Scenarios.swift`. Build only.
7. Docs: `docs/tasks.md` (settling), `docs/configuration.md` (`settleQuietMs` row and note).
