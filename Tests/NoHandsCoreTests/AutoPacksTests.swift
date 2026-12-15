import Foundation
import Testing
@testable import NoHandsCore

private func entry(_ id: String, _ apps: [String]) -> RegistryEntry {
    RegistryEntry(id: id, name: id, author: "", version: "1.0.0", description: "", bundleIDs: apps,
                  url: URL(string: "https://packs.example.org/\(id).json")!, sha256: String(repeating: "0", count: 64))
}

/// Which app activations look the registry up: only an app no pack covers, not NoHands, not found missing in the last day.
@Test func onlyAnUncoveredAppNotCheckedTodayIsLookedUp() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    let ledger = AutoPackLedger(checked: ["com.recent": now.addingTimeInterval(-3600), "com.stale": now.addingTimeInterval(-25 * 3600),
                                          "com.future": now.addingTimeInterval(3600)])
    let covered = AutoPacks.covered(installed: [])
    let table: [(String?, Bool)] = [
        ("com.notion.id", true), (nil, false), ("", false), ("com.nohands.app", false),
        ("com.apple.Terminal", false),  // a built-in pack covers it
        ("com.recent", false), ("com.stale", true), ("com.future", true),
    ]
    for (app, want) in table {
        #expect(AutoPacks.shouldLookUp(app, covered: covered, ledger: ledger, now: now, own: "com.nohands.app") == want, "\(app ?? "nil")")
    }
}

/// The entry picked never replaces an installed pack, a removed one or a built-in id.
@Test func pickSkipsInstalledRemovedAndBuiltInIDs() {
    let entries = [entry("terminal", ["com.x"]), entry("x-old", ["com.x"]), entry("x-gone", ["com.x"]), entry("x-new", ["com.x"]), entry("y", ["com.y"])]
    #expect(AutoPacks.pick(for: "com.x", in: entries, installed: ["x-old"], removed: ["x-gone"])?.id == "x-new")
    #expect(AutoPacks.pick(for: "com.x", in: entries, installed: ["x-old", "x-new"], removed: ["x-gone"]) == nil)
    #expect(AutoPacks.pick(for: "com.z", in: entries, installed: [], removed: []) == nil)
}
