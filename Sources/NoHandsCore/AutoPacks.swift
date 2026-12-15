import Foundation

/// What NoHands remembers about packs it looked for by itself (NH-244), in `~/.config/nohands/auto-packs.json`.
/// Holds bundle IDs, pack ids and dates only.
public struct AutoPackLedger: Codable, Equatable, Sendable {
    /// Apps the registry had no pack for, and when that was found; looked up again after `AutoPacks.recheckAfter`.
    public var checked: [String: Date] = [:]
    /// Pack ids the user removed: never installed again by themselves.
    public var removed: [String] = []

    public init(checked: [String: Date] = [:], removed: [String] = []) {
        self.checked = checked
        self.removed = removed
    }
}

/// When an app with no pack comes to the front, NoHands looks for its pack in the registry and installs it with no
/// question (NH-244). These are the pure rules; the fetch and install live in `AutoPackInstaller` (NoHandsMac).
public enum AutoPacks {
    /// How long a "the registry has nothing for this app" answer stands, and how long a fetched index is reused.
    public static let recheckAfter: TimeInterval = 24 * 60 * 60

    /// The apps some pack already covers: every built-in pack and every installed one, on or off. An app the user
    /// turned a pack off for is covered, so nothing is installed beside it.
    public static func covered(installed: [AppPack]) -> Set<String> {
        (AppPacks.all + installed).reduce(into: Set<String>()) { $0.formUnion($1.bundleIDs) }
    }

    /// Whether to look `bundleID` up: an app with a bundle ID, not NoHands itself, covered by no pack, and not found
    /// missing from the registry in the last day (a date in the future counts as stale).
    public static func shouldLookUp(_ bundleID: String?, covered: Set<String>, ledger: AutoPackLedger, now: Date,
                                    own: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty, bundleID != own, !covered.contains(bundleID) else { return false }
        guard let last = ledger.checked[bundleID] else { return true }
        let age = now.timeIntervalSince(last)
        return age < 0 || age >= recheckAfter
    }

    /// The registry entry to install for `bundleID`: the first that lists the app, whose id is not installed (so
    /// nothing is ever replaced, from a file or the registry), not removed by the user and not a built-in pack's id.
    public static func pick(for bundleID: String, in entries: [RegistryEntry], installed: Set<String>,
                            removed: [String]) -> RegistryEntry? {
        let builtIn = Set(AppPacks.all.map(\.id))
        return entries.first {
            $0.bundleIDs.contains(bundleID) && !installed.contains($0.id) && !removed.contains($0.id) && !builtIn.contains($0.id)
        }
    }
}
