import Foundation

/// Sending a model-made pack to the NoHands registry repo as a pull request (NH-246): the names and the rules for
/// when not to. The `gh` steps live in `PackSubmitter` (NoHandsMac). The pull request is public and shows the
/// user's GitHub login, so it happens only with `submitPacks` on.
public enum PackSubmission {
    public static let repo = "noahstotland/nohands-packs"
    public static var owner: String { String(repo.split(separator: "/")[0]) }

    /// `existing` config (nil means no file, treated as `{}`) with `submitPacks` set to `on` and nothing else changed:
    /// the Packs menu's Share Packs I Make toggle (NH-257).
    public static func configMerged(existing: Data?, on: Bool) throws -> Data {
        try ConfigPatch.merged(existing: existing, key: "submitPacks", value: on)
    }

    /// `packs/<id>-<version>.json`, the layout the registry's `build_index.py` requires.
    public static func path(_ pack: AppPack) -> String { "packs/\(pack.id)-\(pack.version).json" }
    public static func branch(_ pack: AppPack) -> String { "add-\(pack.id)-\(pack.version)" }
    /// Ends with the id in parentheses, which is how an open pull request for the same pack is recognized.
    public static func title(_ pack: AppPack) -> String { "Add \(pack.name) pack (\(pack.id))" }

    public static func body(_ pack: AppPack) -> String {
        """
        A pack NoHands made from \(pack.name)'s menus, worded by the local model, for \
        \(pack.bundleIDs.sorted().joined(separator: ", ")). It passed the NoHands pack rules on the sender's Mac; \
        run `scripts/publish.sh --check` before merging.
        """
    }

    /// Why not to send `pack`, nil to send it: the switch is off, `gh` can't be used, the registry repo already has a
    /// file for this id (any version), or an open pull request already adds it.
    public static func skipReason(enabled: Bool, ghReady: Bool, repoFiles: [String], openTitles: [String], pack: AppPack) -> String? {
        if !enabled { return "submitPacks is off" }
        if !ghReady { return "gh is not installed or not logged in" }
        let prefix = pack.id + "-"
        let listed = repoFiles.contains { name in
            guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return false }
            return PackVersion(String(name.dropFirst(prefix.count).dropLast(".json".count))) != nil
        }
        if listed { return "the registry already has \(pack.id)" }
        if openTitles.contains(where: { $0.hasSuffix("(\(pack.id))") }) { return "a pull request already adds \(pack.id)" }
        return nil
    }
}
