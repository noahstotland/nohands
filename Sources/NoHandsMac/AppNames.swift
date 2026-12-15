import AppKit
import Foundation

/// App names a spoken "open <name>" may mean, for acoustic scoring (NH-219): the running apps, then the installed ones
/// (listed once, off the audio path). Read on the Mac only; sent nowhere.
enum AppNames {
    /// The `.app` bundles in the usual folders, by name, listed on first use.
    static let installed: [String] = {
        let folders = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       (NSHomeDirectory() as NSString).appendingPathComponent("Applications")]
        let names = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
                .filter { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
        }
        return Array(Set(names)).sorted()
    }()

    @MainActor static func current() -> [String] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.localizedName)
        return running + installed
    }
}
