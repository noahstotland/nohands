import AppKit
import Foundation
import NoHandsCore

/// Makes a pack for an app the registry has none for (NH-245): reads the app's menus like `nohands-cli pack new`,
/// drafts a pack from them (`PackDraft`, which leaves out disabled, irreversible and existing NoHands phrases), then,
/// when the local model is the backend, asks it for other ways to say each command (`PackWording`). The menus go only
/// to the local model on loopback, never to Claude. With the model off, unreachable, slow or unhelpful, the plain
/// draft is the pack.
public enum ModelPackMaker {
    /// Long enough for a 7B model to word 80 commands; this runs off the voice pipeline.
    static let deadline: Duration = .seconds(90)

    /// The pack file for the running app with `bundleID`, nil when it isn't running, has no menus to read, or every
    /// menu item was left out.
    @MainActor
    public static func make(bundleID: String, config: AppConfig) async -> Data? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let pid = app.processIdentifier, name = app.localizedName ?? bundleID
        let read = await Task.detached { try? MenuShortcutReader.read(pid: pid) }.value
        guard let entries = read?.entries, let draft = PackDraft.make(appName: name, bundleID: bundleID, entries: entries).pack else {
            PipelineLog.info("model pack: nothing to put in a pack for \(bundleID)")
            return nil
        }
        var answer: String?
        // Ollama only: with `localAPI` `openai` the plain draft is the pack (NH-389).
        if config.effectiveBackend == .local, config.localAPI == .ollama {
            let started = ContinuousClock.now
            do {
                let body = PackWording.ollamaBody(model: config.resolvedLocalModel, appName: name, draft: draft)
                answer = PackWording.content(fromOllama: try await OllamaIntentResolver.send(body, config: config, session: .shared,
                                                                                           deadline: deadline))
                PipelineLog.info("ollama: pack wording for \(draft.phrases.count) commands \(Int(started.duration(to: .now) / .milliseconds(1)))ms")
            } catch {
                PipelineLog.warning("model pack: the local model didn't answer, using the menu draft", detail: "\(error)")
            }
        }
        return PackFile.encode(PackWording.merge(answer, into: draft, bundleID: bundleID))
    }
}
