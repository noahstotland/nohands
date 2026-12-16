import Testing
import Foundation
import os
import NoHandsCore
@testable import NoHandsMac

private struct SilentASR: Transcribing { func transcribe(_ samples: [Float]) async throws -> String { "" } }

/// The router answers `route`; any other call (the answer step) answers in words. Every prompt is kept, or the call
/// waits until cancelled when `route` is nil.
private final class RecordingModel: PromptRunning, Sendable {
    let route: String?
    let prompts = OSAllocatedUnfairLock<[String]>(initialState: [])
    init(_ route: String?) { self.route = route }
    var model: String { "fake" }
    func run(_ prompt: ModelPrompt) async throws -> String {
        prompts.withLock { $0.append(prompt.system + "\n" + prompt.user) }
        guard let route else {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) }
            throw IntentError.cancelled
        }
        return prompt.user.contains("Commands: ") ? route : "Milk and eggs."
    }
}

/// What a request did, from the outside: what the model was asked, what the rows said, which skills ran, what was
/// typed or pressed.
private struct Observed: Equatable {
    var prompts: [String]
    var rows: [String]
    var skills: [[String]]
    var input: [String]
}

@MainActor private func run(_ text: String, typed: Bool, route: String?, mode: Mode = .command,
                            attention: String = "") async -> Observed {
    let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
    let skills = [StubSkill("app.open"), StubSkill("messages.send"),
                  StubSkill("clipboard.read", result: .value(.text("milk, eggs"), line: "clipboard"))]
    let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100),
                                  menus: FakeMenus([]), skills: SkillRunner(registry: SkillRegistry(skills), grants: FakeGrants()))
    var config = AppConfig()
    config.intentBackend = .local
    config.attentionWord = attention
    let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                          executor: executor, overlay: overlay, ax: ax)
    p.frontmostBundleID = { nil }
    let model = RecordingModel(route)
    p.routerModel = { _ in model }
    if mode == .dictation { await p.handle(transcript: "start dictating", trace: heard()) }
    let before = (overlay.reports.count, input.calls.count)
    if typed { await p.handleTyped(text) } else { await p.handle(transcript: text, trace: heard()) }
    await p.waitForTask()
    return Observed(prompts: model.prompts.withLock { $0 },
                    rows: overlay.reports.dropFirst(before.0).map { "\($0.text) · \($0.status)" },
                    skills: skills.map { $0.ran.map { call in "\(call.name) \(call.fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })" } },
                    input: Array(input.calls.dropFirst(before.1)))
}

private func heard() -> LatencyTrace {
    var t = LatencyTrace()
    t.speechEnd = .now
    t.asrDone = .now
    return t
}

/// Plan U1's "done when": a typed request and the same words heard produce the same task.
@MainActor @Test func aTypedRequestRunsTheSameTaskAsTheSameWordsSpoken() async {
    // (request, the router's answer, what must have happened)
    let table: [(String, String, (Observed) -> Bool)] = [
        ("close tab", "{}", { $0.prompts.isEmpty && !$0.input.isEmpty }),                           // grammar
        ("open the notes app for me", #"{"route":"skill","skill":"app.open","fields":{"app":"Notes"}}"#,
         { $0.skills[0].count == 1 }),                                                              // skill
        ("text sam that I'm on my way",
         #"{"route":"skill","skill":"messages.send","fields":{"recipient":"sam","body":"I'm on my way","wording":"reported"}}"#,
         { $0.skills[1].isEmpty && $0.rows.contains { $0.contains("finding sam") } }),             // compose, no contacts
        ("what's on my clipboard", #"{"route":"skill","skill":"clipboard.read","fields":{}}"#,
         { $0.skills[2].count == 1 }),                                                              // question
        ("book me a flight to paris", #"{"route":"not_supported","reason":"no skill"}"#,
         { $0.rows.last?.contains("failed") == true && $0.skills.allSatisfy(\.isEmpty) }),          // not supported
    ]
    for (request, route, check) in table {
        let spoken = await run(request, typed: false, route: route)
        let typed = await run(request, typed: true, route: route)
        #expect(typed == spoken, "\(request)")
        #expect(check(typed), "\(request): \(typed.rows)")
    }
}

/// The deliberate differences: no attention word is needed, and dictation does not type a typed request.
@MainActor @Test func typedTextNeedsNoAttentionWordAndIsNeverDictated() async {
    let ignored = await run("close tab", typed: false, route: "{}", attention: "computer")
    let typed = await run("close tab", typed: true, route: "{}", attention: "computer")
    let addressed = await run("computer, close tab", typed: false, route: "{}", attention: "computer")
    #expect(ignored.input.isEmpty && typed.input == addressed.input && !typed.input.isEmpty)

    let dictated = await run("close tab", typed: false, route: "{}", mode: .dictation)
    let command = await run("close tab", typed: true, route: "{}", mode: .dictation)
    #expect(dictated.input.contains { $0.hasPrefix("type") })
    #expect(command.input == (await run("close tab", typed: true, route: "{}")).input)
}

/// A typed "stop" stops a running request at once, as a spoken one does; nothing the router chose runs.
@MainActor @Test func aTypedStopStopsTheRunningRequest() async {
    for typedStop in [true, false] {
        let input = FakeInput(), ax = FakeElements(), overlay = FakeOverlay()
        let send = StubSkill("messages.send")
        let executor = ActionExecutor(input: input, ax: ax, overlay: overlay, config: AppConfig(), frontTimeout: .milliseconds(100),
                                      menus: FakeMenus([]), skills: SkillRunner(registry: SkillRegistry([send]), grants: FakeGrants()))
        var config = AppConfig()
        config.intentBackend = .local
        let p = VoicePipeline(config: config, transcriber: SilentASR(), resolver: OllamaIntentResolver(config: config),
                              executor: executor, overlay: overlay, ax: ax)
        p.frontmostBundleID = { nil }
        let model = RecordingModel(nil)
        p.routerModel = { _ in model }
        await p.handleTyped("please do the thing for sam")
        #expect(p.hasRunningRequest)
        for _ in 0..<200 where model.prompts.withLock({ $0.isEmpty }) { try? await Task.sleep(for: .milliseconds(5)) }
        if typedStop { await p.handleTyped("stop") } else { await p.handle(transcript: "stop", trace: heard()) }
        await p.waitForTask()
        #expect(!p.hasRunningRequest && send.ran.isEmpty, "typed stop: \(typedStop)")
        #expect(overlay.reports.contains { $0.status == .stopped(PipelineText.stopped) }, "typed stop: \(typedStop)")
    }
}
