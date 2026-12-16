import Foundation
import Testing

private let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources")

/// Every Swift file under Sources (path relative to Sources) and its text.
private func swiftFiles() -> [(path: String, text: String)] {
    let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    return files.filter { $0.pathExtension == "swift" }.map {
        (String($0.path.dropFirst(sources.path.count + 1)), (try? String(contentsOf: $0, encoding: .utf8)) ?? "")
    }
}

/// Where a pack download can start, and which files may make any network call at all. A new caller fails this test
/// until someone adds it here on purpose. It is a text check: it guards against accidents, review covers the rest.
@Test func theNetworkIsReachedOnlyFromTheFilesThatMeanTo() {
    let files = swiftFiles()
    #expect(files.count > 50)
    func mentioning(_ words: [String], in list: [(path: String, text: String)]) -> Set<String> {
        Set(list.filter { file in words.contains { file.text.contains($0) } }.map(\.path))
    }
    let callers = mentioning(["PackFetcher"], in: files)
    #expect(callers.contains("NoHandsMac/PackFetcher.swift") && callers.isSubset(of: [
        "NoHandsMac/PackFetcher.swift", "NoHands/PackBrowser.swift", "nohands-cli/PackCommands.swift",
        // Installs a registry pack when an app with no pack comes to the front (NH-244), never from a command.
        "NoHandsMac/AutoPackInstaller.swift"]), "PackFetcher callers: \(callers)")
    let commandPath = files.filter { f in
        ["VoicePipeline.swift", "CommandGrammar.swift", "ModeMachine.swift", "TaskRunner.swift"].contains { f.path.hasSuffix("/" + $0) } || f.path.contains("/ActionExecutor")
    }
    #expect(commandPath.count >= 8)
    #expect(mentioning(["PackFetcher", "URLSession", "URLRequest", "RegistryIndex", "PackRegistry"], in: commandPath).isEmpty, "command path")
    let core = files.filter { $0.path.hasPrefix("NoHandsCore/") }
    #expect(mentioning(["URLSession", "URLRequest", "NWConnection", "import Network", "CFNetwork"], in: core).isEmpty, "NoHandsCore")
    #expect(mentioning(["URLSession"], in: files) == ["NoHandsMac/ClaudeConnectionCheck.swift", "NoHandsMac/OllamaClient.swift", "NoHandsMac/TextRewriter.swift",
                                                       "NoHandsMac/OllamaIntentResolver.swift", "NoHandsMac/IntentHTTP.swift", "NoHandsMac/ClaudeIntentResolver.swift",
                                                       "NoHandsMac/PackFetcher.swift",
                                                       // One JSON prompt (router, writer, rubric) through the two sends above (NH-266).
                                                       "NoHandsMac/PromptRunner.swift",
                                                       // The Setup Assistant's Ollama download, on a button click only (NH-237).
                                                       "NoHandsMac/OllamaInstaller.swift",
                                                       // The L5 vision probe, a dev tool: synthetic screens to `ollamaBaseURL` (loopback) only (NH-348).
                                                       "nohands-cli/VisionProbeCommand.swift"], "URLSession users")
}

/// The corrections log never leaves the Mac (NH-267): only these files name it, none of them reaches the network,
/// and the pipeline only hands it commands. Naming it in a request builder, a resolver or the pack submitter fails here.
@Test func theCorrectionsLogStaysOnTheMac() throws {
    let files = swiftFiles()
    let names = try NSRegularExpression(pattern: #"\b(Correction|CorrectionLog|CorrectionLogStore|CorrectionReplay|correctionLog)\b|corrections\.json"#)
    let naming = Set(files.filter { names.firstMatch(in: $0.text, range: NSRange($0.text.startIndex..., in: $0.text)) != nil }.map(\.path))
    let allowed: Set<String> = ["NoHandsCore/CorrectionLog.swift", "NoHandsCore/AppConfig.swift", "NoHandsMac/CorrectionLogStore.swift",
                                "NoHandsMac/VoicePipeline.swift", "NoHands/AppDelegate.swift", "nohands-cli/Corrections.swift",
                                "nohands-cli/main.swift"]
    #expect(naming.contains("NoHandsMac/CorrectionLogStore.swift") && naming.isSubset(of: allowed), "\(naming.subtracting(allowed))")
    let holders = ["NoHandsCore/CorrectionLog.swift", "NoHandsMac/CorrectionLogStore.swift", "nohands-cli/Corrections.swift"]
    for file in files where holders.contains(file.path) {
        #expect(!["URLSession", "URLRequest", "PackSubmitter", "RequestBuilder", "Resolver"].contains { file.text.contains($0) }, "\(file.path)")
    }
    // The pipeline only shows the store each command; the app only turns it on and off.
    let uses = try NSRegularExpression(pattern: #"\bcorrections\??\.(\w+)"#)
    for (path, only) in [("NoHandsMac/VoicePipeline.swift", ["observe"]), ("NoHands/AppDelegate.swift", ["isRecording"])] {
        let text = try #require(files.first { $0.path == path }).text
        let members = Set(uses.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        })
        #expect(members == Set(only), "\(path): \(members)")
    }
}

/// Local memory (plan S9) never leaves the Mac except as `MemoryBook.promptLines` in a request to the configured
/// backend, and nothing but the user's words writes it: only these files name the store, none reaches the network or
/// the pack submitter, a memory phrase is matched only in the mode machine (the user's transcript), and only the
/// recipient step (a send's or a read's) makes an edit from what the user answered. The task runner only hands the store
/// to that step (the agent harness's recipients, plan A2).
@Test func theMemoryFileStaysOnTheMacAndOnlyTheUserWritesIt() throws {
    let files = swiftFiles()
    func naming(_ pattern: String) throws -> Set<String> {
        let re = try NSRegularExpression(pattern: pattern)
        return Set(files.filter { re.firstMatch(in: $0.text, range: NSRange($0.text.startIndex..., in: $0.text)) != nil }.map(\.path))
    }
    let store = try naming(#"\b(MemoryStore|MemoryKeeping)\b|memory\.json"#)
    let allowed: Set<String> = ["NoHandsMac/MemoryStore.swift", "NoHandsMac/VoicePipeline.swift", "NoHandsMac/Skills/WriterFlow.swift",
                                "NoHandsMac/Skills/RecipientStep.swift", "NoHandsMac/Skills/ContactsFind.swift", "NoHands/AppDelegate.swift", "NoHandsCore/Memory.swift",
                                "NoHandsMac/Skills/ChainFlow.swift", "NoHandsMac/TaskRunner.swift"]
    #expect(store.contains("NoHandsMac/MemoryStore.swift") && store.isSubset(of: allowed), "\(store.subtracting(allowed))")
    for file in files where ["NoHandsMac/MemoryStore.swift", "NoHandsCore/Memory.swift"].contains(file.path) {
        #expect(!["URLSession", "URLRequest", "PackSubmitter", "Resolver", "PromptRunning"].contains { file.text.contains($0) }, "\(file.path)")
    }
    let parse = try naming(#"MemoryCommand\.parse"#)
    #expect(parse == ["NoHandsCore/ModeMachine.swift", "NoHandsCore/Macros.swift", "NoHandsCore/Memory.swift"], "\(parse)")
    let offers = try naming(#"MemoryOffer\.(answered|choice)"#)
    #expect(offers == ["NoHandsMac/Skills/RecipientStep.swift", "NoHandsCore/Memory.swift"], "\(offers)")
}

/// No request leaves the Mac on the local backend (plan L6), by construction: every model client in the app is built
/// by a factory that reads `ModelRoute.host` (whose table `everyModelUseGoesOnlyWhereTheBackendAllows` checks), and only
/// those files construct a client for the Claude API. A new construction site fails here until it is added on purpose.
@Test func onlyTheRoutedFactoriesBuildAClaudeClient() throws {
    let files = swiftFiles().filter { !$0.path.hasPrefix("nohands-cli/") }   // the dev tool picks its backend per run
    let claude = try NSRegularExpression(pattern: #"\b(ClaudePromptRunner|ClaudeTextRewriter|ClaudeIntentResolver)\(|ClaudeIntentResolver\.(send|makeRequest|endpoint)\b|api\.anthropic\.com"#)
    let building = Set(files.filter { claude.firstMatch(in: $0.text, range: NSRange($0.text.startIndex..., in: $0.text)) != nil }.map(\.path))
    let factories: Set<String> = ["NoHandsMac/PromptRunner.swift", "NoHandsMac/TextRewriter.swift", "NoHandsMac/HandoffResolver.swift",
                                  "NoHands/AppDelegate.swift"]
    // The clients themselves, and the menu's and Setup Assistant's key check, sent only when the user clicks it.
    let clients: Set<String> = ["NoHandsMac/ClaudeIntentResolver.swift", "NoHandsMac/ClaudeConnectionCheck.swift"]
    #expect(building == factories.union(clients), "\(building.symmetricDifference(factories.union(clients)))")
    for file in files where factories.contains(file.path) {
        #expect(file.text.contains("ModelRoute.host(for:"), "\(file.path)")
    }
    let check = try #require(files.first { $0.path == "NoHands/AppDelegate.swift" }).text
    #expect(check.components(separatedBy: "ClaudeConnectionCheck(").count == 2, "the menu's key check runs on a click only")
}
