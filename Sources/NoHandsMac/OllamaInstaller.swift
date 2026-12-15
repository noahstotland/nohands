import AppKit
import Foundation
import NoHandsCore
import os
import Security

/// Installs Ollama for the Setup Assistant's "On this Mac" choice, so nobody needs Homebrew or a terminal. Runs only
/// when the user clicks its button. The download is Ollama's own notarized app; it is installed only if its code
/// signature is valid and was made by Ollama's Developer ID team.
public enum OllamaInstaller {
    public static let downloadURL = URL(string: "https://ollama.com/download/Ollama-darwin.zip")!
    /// Ollama's Developer ID team (Infra Technologies, Inc), notarized by Apple. URLSession sets no quarantine flag,
    /// so Gatekeeper never checks the download itself: this requirement stands in for that check.
    static let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"3MU9H2V9Y9\" and notarized"

    public enum Failure: Error, Equatable, Sendable { case download, unzip, signature, install }

    /// Downloads, checks and installs Ollama into `/Applications` (or `~/Applications`) and returns the app.
    /// `progress` gets the download fraction, or nil while the size is unknown.
    public static func install(progress: @escaping @Sendable (Double?) -> Void) async throws -> URL {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("nohands-ollama-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let zip = work.appendingPathComponent("Ollama.zip")
        try await download(to: zip, progress: progress)
        let unpacked = work.appendingPathComponent("unpacked")
        guard case .exited(0, _) = await ChildProcess.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path],
                                                          deadline: .seconds(300)) else { throw Failure.unzip }
        let app = unpacked.appendingPathComponent("Ollama.app")
        guard isSignedByOllama(app) else {
            PipelineLog.warning("Ollama download refused: its signature is not Ollama's")
            throw Failure.signature
        }
        for folder in [URL(fileURLWithPath: "/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")] {
            let destination = folder.appendingPathComponent("Ollama.app")
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try fm.moveItem(at: app, to: destination)
                PipelineLog.info("installed Ollama in \(folder.path)")
                return destination
            } catch {
                PipelineLog.warning("couldn't install Ollama into \(folder.path)", detail: "\(error)")
            }
        }
        throw Failure.install
    }

    /// Opens Ollama in the background, which starts its server on loopback.
    public static func launch(_ app: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    /// Whether the app's signature is valid (every architecture and nested binary, certificates not revoked) and
    /// chains to Ollama's team.
    static func isSignedByOllama(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(Self.requirement as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            .union(.enforceRevocationChecks)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func download(to destination: URL, progress: @escaping @Sendable (Double?) -> Void) async throws {
        let watch = DownloadWatch()
        let reporter = Task {
            while !Task.isCancelled {
                if let task = watch.task.withLock({ $0 }) {
                    let expected = task.countOfBytesExpectedToReceive
                    progress(expected > 0 ? min(Double(task.countOfBytesReceived) / Double(expected), 1) : nil)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { reporter.cancel() }
        do {
            let (file, response) = try await URLSession.shared.download(from: downloadURL, delegate: watch)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.download }
            try FileManager.default.moveItem(at: file, to: destination)
        } catch {
            PipelineLog.warning("Ollama download failed", detail: "\(error)")
            throw Failure.download
        }
    }
}

/// Holds the download task for progress, and follows only https redirects (ollama.com sends the file from GitHub).
private final class DownloadWatch: NSObject, URLSessionTaskDelegate, Sendable {
    let task = OSAllocatedUnfairLock<URLSessionTask?>(initialState: nil)

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        self.task.withLock { $0 = task }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" ? request : nil
    }
}
