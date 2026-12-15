import AppKit
import Foundation
import NoHandsCore

/// The Setup Assistant's Install page: copies the running app into an Applications folder and opens the copy. macOS
/// keeps permission grants for an app at a fixed place, so one opened from the disk image or Downloads loses them.
@MainActor
public enum AppMover {
    public struct Failure: Error, Equatable, Sendable {}

    public static var location: InstallLocation {
        InstallLocation.classify(bundlePath: Bundle.main.bundlePath, home: NSHomeDirectory())
    }

    /// The mounted disk image the app runs from (`/Volumes/<name>`), or nil when it runs from anywhere else.
    public static var diskImageVolume: String? {
        let parts = (Bundle.main.bundlePath as NSString).pathComponents
        guard location == .diskImage, parts.count > 2 else { return nil }
        return NSString.path(withComponents: Array(parts.prefix(3)))
    }

    /// Copies the running bundle to `/Applications/NoHands.app`, or `~/Applications` when `/Applications` cannot be
    /// written, and returns the copy. The copy is made under a temporary name first, so a failure leaves any older
    /// NoHands in place; the older one then goes to the Trash. The download quarantine is cleared on the copy only:
    /// this process already passed Gatekeeper, and the copy is byte for byte the same app.
    /// Runs off the main actor: the copy can take seconds, and the window must keep drawing meanwhile.
    public nonisolated static func installCopy() throws -> URL {
        let fm = FileManager.default
        let source = Bundle.main.bundleURL
        let folders = [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for folder in folders {
            let destination = folder.appendingPathComponent("NoHands.app")
            let staging = folder.appendingPathComponent(".NoHands.app.installing-\(UUID().uuidString)")
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.copyItem(at: source, to: staging)
                if fm.fileExists(atPath: destination.path) { try fm.trashItem(at: destination, resultingItemURL: nil) }
                try fm.moveItem(at: staging, to: destination)
                clearQuarantine(destination)
                PipelineLog.info("installed a copy in \(folder.path)")
                return destination
            } catch {
                try? fm.removeItem(at: staging)
                PipelineLog.warning("couldn't install into \(folder.path)", detail: "\(error)")
            }
        }
        throw Failure()
    }

    /// Opens the copy as a new instance and quits this one.
    public static func relaunch(_ app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
        NSApp.terminate(nil)
    }

    private nonisolated static func clearQuarantine(_ bundle: URL) {
        let name = "com.apple.quarantine"
        removexattr(bundle.path, name, XATTR_NOFOLLOW)
        guard let items = FileManager.default.enumerator(atPath: bundle.path) else { return }
        for case let relative as String in items {
            removexattr(bundle.appendingPathComponent(relative).path, name, XATTR_NOFOLLOW)
        }
    }
}
