import Foundation
import NoHandsCore

/// Opens a pull request that adds a model-made pack to the registry repo (NH-246), with the GitHub CLI the user is
/// already logged in to: NoHands stores and reads no GitHub token. `gh` runs with an argument list, never a shell, and
/// every value it gets comes from a pack that passed the pack check. It forks the repo first unless the user owns it.
/// Runs after the pack is installed, beside listening; a failure is logged, never shown.
public struct PackSubmitter: Sendable {
    /// Runs `gh` with these arguments; the exit status and standard output.
    public typealias Run = @Sendable ([String]) async -> (status: Int32, out: String)

    public enum Outcome: Equatable, Sendable {
        case opened(String)
        case skipped(String)
        case failed(String)
    }

    private let run: Run
    /// Waits between fork checks while GitHub creates a new fork.
    private let pause: @Sendable () async -> Void

    public init(run: @escaping Run, pause: @escaping @Sendable () async -> Void = { try? await Task.sleep(for: .seconds(2)) }) {
        self.run = run
        self.pause = pause
    }

    /// Where Homebrew and the GitHub installer put `gh`; an app opened from Finder has no shell PATH to search.
    public static func findGH() -> String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// A submitter that runs the installed `gh`, nil when there is none.
    public static func live() -> PackSubmitter? {
        guard let gh = findGH() else { return nil }
        return PackSubmitter(run: { args in await Self.process(gh, args) })
    }

    public func submit(_ pack: AppPack, data: Data, enabled: Bool) async -> Outcome {
        let repo = PackSubmission.repo
        // Nothing runs, and nothing reaches GitHub, with the switch off or no login.
        guard enabled else { return .skipped("submitPacks is off") }
        let login = await run(["api", "user", "--jq", ".login"])
        guard login.status == 0 else { return .skipped("gh is not installed or not logged in") }
        let files = await run(["api", "repos/\(repo)/contents/packs", "--jq", ".[].name"])
        let open = await run(["pr", "list", "--repo", repo, "--state", "open", "--limit", "200", "--json", "title", "--jq", ".[].title"])
        let user = login.out.trimmingCharacters(in: .whitespacesAndNewlines)
        if let reason = PackSubmission.skipReason(enabled: enabled, ghReady: login.status == 0 && !user.isEmpty,
                                                  repoFiles: files.status == 0 ? lines(files.out) : [],
                                                  openTitles: open.status == 0 ? lines(open.out) : [], pack: pack) {
            return .skipped(reason)
        }
        guard files.status == 0, open.status == 0 else { return .failed("couldn't read the registry repo") }
        let target: String
        if user.lowercased() == PackSubmission.owner.lowercased() {
            target = repo
        } else {
            target = "\(user)/\(repo.split(separator: "/")[1])"
            _ = await run(["repo", "fork", repo, "--clone=false"])
            var ready = false
            for _ in 0..<10 where !ready {
                ready = await run(["api", "-X", "POST", "repos/\(target)/merge-upstream", "-f", "branch=main"]).status == 0
                if !ready { await pause() }
            }
            guard ready else { return .failed("couldn't set up a fork of \(repo)") }
        }
        let sha = await run(["api", "repos/\(repo)/git/ref/heads/main", "--jq", ".object.sha"])
        let branch = PackSubmission.branch(pack)
        guard sha.status == 0,
              await run(["api", "-X", "POST", "repos/\(target)/git/refs", "-f", "ref=refs/heads/\(branch)",
                         "-f", "sha=\(sha.out.trimmingCharacters(in: .whitespacesAndNewlines))"]).status == 0 else {
            return .failed("couldn't make the branch \(branch)")
        }
        guard await run(["api", "-X", "PUT", "repos/\(target)/contents/\(PackSubmission.path(pack))", "-f", "message=\(PackSubmission.title(pack))",
                         "-f", "branch=\(branch)", "-f", "content=\(data.base64EncodedString())"]).status == 0 else {
            return .failed("couldn't add the pack file")
        }
        let head = target == repo ? branch : "\(user):\(branch)"
        let pr = await run(["pr", "create", "--repo", repo, "--base", "main", "--head", head,
                            "--title", PackSubmission.title(pack), "--body", PackSubmission.body(pack)])
        guard pr.status == 0 else { return .failed("couldn't open the pull request") }
        return .opened(lines(pr.out).last ?? "")
    }

    private func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// Runs `gh` directly (no shell) on a background thread and returns its exit status and output.
    static func process(_ gh: String, _ args: [String]) async -> (status: Int32, out: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: gh)
            process.arguments = args
            var env = ProcessInfo.processInfo.environment
            // A token in the environment would override the user's `gh auth login` (docs: github-auth).
            env["GITHUB_TOKEN"] = nil
            env["GH_TOKEN"] = nil
            env["GH_PROMPT_DISABLED"] = "1"
            process.environment = env
            let out = Pipe()
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return (-1, "") }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}
