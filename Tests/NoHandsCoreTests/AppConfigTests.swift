import Testing
import Foundation
@testable import NoHandsCore

@Test func configDefaultsAndEnvOverride() throws {
    let c = try AppConfig.load(from: nil, environment: [:])
    #expect(c.intentModel == "claude-haiku-5-5"); #expect(c.silenceMs == 1000); #expect(c.intentEffort == "low"); #expect(c.mergeWindowMs == 500); #expect(c.anthropicAPIKey == nil)
    let json = #"{"anthropicAPIKey":"file-key","silenceMs":500,"unknownKey":1}"#.data(using: .utf8)
    let d = try AppConfig.load(from: json, environment: ["ANTHROPIC_API_KEY": "env-key"])
    #expect(d.anthropicAPIKey == "env-key"); #expect(d.silenceMs == 500)
}

@Test func intentModelAndEffortDefaultsAndOverrides() throws {
    let table: [(String?, String, String)] = [
        (nil, "claude-haiku-5-5", "low"),
        ("{}", "claude-haiku-5-5", "low"),
        (#"{"intentModel":"claude-opus-5-5"}"#, "claude-opus-5-5", "low"),
        (#"{"intentEffort":"medium"}"#, "claude-haiku-5-5", "medium"),
        (#"{"intentEffort":"turbo"}"#, "claude-haiku-5-5", "low"),
    ]
    #expect(AppConfig().intentModel == "claude-haiku-5-5" && AppConfig().intentEffort == "low")
    for (json, model, effort) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(c.intentModel == model && c.intentEffort == effort, "\(json ?? "nil")")
    }
}

@Test func configClampsValues() throws {
    let json = #"{"gridColumns":0,"gridRows":999,"moveStepPx":-5,"scrollStepLines":500,"silenceMs":5}"#.data(using: .utf8)
    let c = try AppConfig.load(from: json, environment: [:])
    #expect(c.gridColumns == 1); #expect(c.gridRows == 40); #expect(c.moveStepPx == 1)
    #expect(c.scrollStepLines == 50); #expect(c.silenceMs == 100)
    #expect(c.grammarConfig.moveStepPx == 1)
}

@Test func completeHoldDefaultsDecodesAndStaysUnderTheUnfinishedHold() throws {
    let table: [(String?, Int)] = [
        (nil, 600), (#"{"mergeWindowCompleteMs":300}"#, 300), (#"{"mergeWindowCompleteMs":-5}"#, 0),
        (#"{"mergeWindowCompleteMs":9000}"#, 1500), (#"{"mergeWindowCompleteMs":900,"mergeWindowUnfinishedMs":800}"#, 800),
    ]
    for (json, ms) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).mergeWindowCompleteMs == ms, "\(json ?? "nil")")
    }
}

@Test func configInvalidJSONThrows() {
    #expect(throws: (any Error).self) {
        try AppConfig.load(from: "not json".data(using: .utf8), environment: [:])
    }
}

@Test func backendSelection() throws {
    func cfg(_ json: String, env: [String: String] = [:]) throws -> AppConfig {
        try AppConfig.load(from: Data(json.utf8), environment: env)
    }
    #expect(try cfg("{}").effectiveBackend == .local)
    // `auto` is local first (plan L6): Claude gets only a hand-off. `claudeFirst` keeps what `auto` meant before.
    #expect(try cfg(#"{"anthropicAPIKey":"k"}"#).effectiveBackend == .local)
    #expect(try cfg(#"{"anthropicAPIKey":"k","intentBackend":"claudeFirst"}"#).effectiveBackend == .claude)
    #expect(try cfg(#"{"intentBackend":"claudeFirst"}"#).effectiveBackend == .local)
    #expect(try cfg("{}").privateCompose == false && cfg(#"{"privateCompose":true}"#).privateCompose == true)
    #expect(try cfg(#"{"privateCompose":"yes"}"#).privateCompose == false)   // a wrong type keeps the default
    #expect(try cfg(#"{"anthropicAPIKey":"k","intentBackend":"local"}"#).effectiveBackend == .local)
    #expect(try cfg(#"{"intentBackend":"claude"}"#).effectiveBackend == .off)
    #expect(try cfg(#"{"intentBackend":"off","anthropicAPIKey":"k"}"#).effectiveBackend == .off)
    let typo = try cfg(#"{"intentBackend":"lokal","anthropicAPIKey":"k"}"#)   // must not throw
    #expect(typo.intentBackend == .auto && typo.anthropicAPIKey == "k")
}

@Test func ollamaURLIsLoopbackOnly() throws {
    func url(_ s: String) throws -> String {
        try AppConfig.load(from: Data(#"{"ollamaURL":"\#(s)"}"#.utf8), environment: [:]).ollamaBaseURL.absoluteString
    }
    #expect(try url("http://localhost:11500") == "http://localhost:11500")
    #expect(try url("http://[::1]:11434") == "http://[::1]:11434")
    #expect(try url("http://example.com:11434") == "http://127.0.0.1:11434")
    #expect(try url("https://127.0.0.1.evil.com") == "http://127.0.0.1:11434")
    #expect(try url("not a url") == "http://127.0.0.1:11434")
}

@Test func localModelDefaultsByMemory() throws {
    let gb: UInt64 = 1 << 30
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 32 * gb) == "qwen3.5:9b")
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 24 * gb) == "qwen3.5:9b")
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 18 * gb) == "qwen3.5:9b-q4_K_M")
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 16 * gb) == "qwen3.5:9b-q4_K_M")
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 12 * gb) == "qwen3.5:9b-q4_K_M")
    #expect(AppConfig.defaultLocalModel(physicalMemoryBytes: 8 * gb) == "qwen2.5:3b-instruct")
    let set = try AppConfig.load(from: Data(#"{"localModel":"llama3.1:8b"}"#.utf8), environment: [:])
    #expect(set.resolvedLocalModel == "llama3.1:8b")
}

@Test func taskConfigDefaultsAndClamps() throws {
    let d = try AppConfig.load(from: nil, environment: [:])
    #expect(d.maxTaskSteps == 12); #expect(d.llmDeadlineMs == 12000); #expect(d.settleMs == 3000); #expect(d.maxObservedElements == 120)
    let lo = try AppConfig.load(from: Data(#"{"maxTaskSteps":0,"llmDeadlineMs":1,"settleMs":-5,"maxObservedElements":1}"#.utf8), environment: [:])
    #expect(lo.maxTaskSteps == 1); #expect(lo.llmDeadlineMs == 2000); #expect(lo.settleMs == 0); #expect(lo.maxObservedElements == 10)
    let hi = try AppConfig.load(from: Data(#"{"maxTaskSteps":99,"llmDeadlineMs":999999,"settleMs":99999,"maxObservedElements":9999}"#.utf8), environment: [:])
    #expect(hi.maxTaskSteps == 30); #expect(hi.llmDeadlineMs == 60000); #expect(hi.settleMs == 10000); #expect(hi.maxObservedElements == 300)
    let ok = try AppConfig.load(from: Data(#"{"maxTaskSteps":5}"#.utf8), environment: [:])
    #expect(ok.maxTaskSteps == 5)
    for (json, quiet) in [("{}", 150), (#"{"settleQuietMs":0}"#, 0), (#"{"settleQuietMs":-1}"#, 0), (#"{"settleQuietMs":9999}"#, 2000)] {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).settleQuietMs == quiet, "\(json)")
    }
}

@Test func localBackendHasItsOwnDeadlineAndElementCap() throws {
    let d = try AppConfig.load(from: nil, environment: [:])
    #expect(d.localLlmDeadlineMs == 30000); #expect(d.localMaxObservedElements == 40)
    let lo = try AppConfig.load(from: Data(#"{"localLlmDeadlineMs":1,"localMaxObservedElements":1}"#.utf8), environment: [:])
    #expect(lo.localLlmDeadlineMs == 2000); #expect(lo.localMaxObservedElements == 10)
    let hi = try AppConfig.load(from: Data(#"{"localLlmDeadlineMs":999999,"localMaxObservedElements":9999}"#.utf8), environment: [:])
    #expect(hi.localLlmDeadlineMs == 120000); #expect(hi.localMaxObservedElements == 300)

    // Without a key the backend is local: the local limits apply. With a key (Claude) the general ones do.
    let local = try AppConfig.load(from: Data(#"{"llmDeadlineMs":5000,"maxObservedElements":200}"#.utf8), environment: [:])
    #expect(local.effectiveBackend == .local)
    #expect(local.observedElementCap == 40)
    let claude = try AppConfig.load(from: Data(#"{"intentBackend":"claude","llmDeadlineMs":5000,"maxObservedElements":200}"#.utf8),
                                    environment: ["ANTHROPIC_API_KEY": "k"])
    #expect(claude.effectiveBackend == .claude)
    #expect(claude.observedElementCap == 200)
}

@Test func harnessConfigDefaultsDecodingAndClamps() throws {
    let d = try AppConfig.load(from: nil, environment: [:])
    #expect(d.desktopHarness == .auto && d.agentDesktopPath == nil && d.agentDesktopTimeoutMs == 8000)
    #expect(d.agentDesktopSnapshotMs == 3000 && d.agentDesktopHeadedFallback && !d.agentDesktopTrace)
    let c = try AppConfig.load(from: Data(#"{"desktopHarness":"agentDesktop","agentDesktopPath":"/x/agent-desktop","agentDesktopTimeoutMs":10,"agentDesktopSnapshotMs":99999,"agentDesktopHeadedFallback":false,"agentDesktopTrace":true}"#.utf8), environment: [:])
    #expect(c.desktopHarness == .agentDesktop && c.agentDesktopPath == "/x/agent-desktop")
    #expect(c.agentDesktopTimeoutMs == 1000 && c.agentDesktopSnapshotMs == 10000 && !c.agentDesktopHeadedFallback && c.agentDesktopTrace)
    let unknown = try AppConfig.load(from: Data(#"{"desktopHarness":"robot"}"#.utf8), environment: [:])
    #expect(unknown.desktopHarness == .auto)
    #expect(try AppConfig.load(from: Data(#"{"desktopHarness":"native"}"#.utf8), environment: [:]).desktopHarness == .native)
}

@Test func echoCancellationDefaultsOnAndParses() throws {
    #expect(try AppConfig.load(from: nil, environment: [:]).echoCancellation)
    #expect(try AppConfig.load(from: Data(#"{"silenceMs":600}"#.utf8), environment: [:]).echoCancellation)
    #expect(!(try AppConfig.load(from: Data(#"{"echoCancellation":false}"#.utf8), environment: [:]).echoCancellation))
}

@Test func attentionWordDefaultsOffAndIsNormalized() throws {
    #expect(try AppConfig.load(from: nil, environment: [:]).attentionWord == "")
    #expect(!(try AppConfig.load(from: nil, environment: [:])).attentionGate.isOn)
    let table: [(String, String)] = [
        (#"{"attentionWord":" Hey, Mac! "}"#, "hey mac"),
        (#"{"attentionWord":null}"#, ""),
        (#"{"attentionWord":"stop"}"#, ""),
        (#"{"attentionWord":"one two three four"}"#, ""),
    ]
    for (json, expected) in table {
        let c = try AppConfig.load(from: Data(json.utf8), environment: [:])
        #expect(c.attentionWord == expected, "\(json)")
        #expect(c.attentionGate.isOn == !expected.isEmpty, "\(json)")
    }
    #expect(throws: (any Error).self) { try AppConfig.load(from: Data(#"{"attentionWord":5}"#.utf8), environment: [:]) }
}

@Test func earlySilenceDefaultsAndClamps() throws {
    let table: [(String?, Int)] = [(nil, 350), (#"{"silenceMs":600}"#, 350), (#"{"earlySilenceMs":0}"#, 0),
                                   (#"{"earlySilenceMs":-5}"#, 0), (#"{"earlySilenceMs":99999}"#, 3000), (#"{"earlySilenceMs":500}"#, 500)]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).earlySilenceMs == expected, "\(json ?? "nil")")
    }
}

@Test func partialTranscriptKeysDefaultAndClamp() throws {
    // (json, partialTranscripts, shortPauseMs): a value of the wrong type keeps the default.
    let table: [(String?, Bool, Int)] = [
        (nil, true, 200), (#"{"partialTranscripts":false}"#, false, 200), (#"{"partialTranscripts":"no"}"#, true, 200),
        (#"{"shortPauseMs":0}"#, true, 0), (#"{"shortPauseMs":-10}"#, true, 0), (#"{"shortPauseMs":5000}"#, true, 1000),
        (#"{"shortPauseMs":"fast"}"#, true, 200),
    ]
    for (json, partials, pause) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(c.partialTranscripts == partials && c.shortPauseMs == pause, "\(json ?? "nil")")
    }
}

@Test func endOfTurnModelIsOnUnlessSetToFalse() throws {
    for (json, on) in [(nil, true), (#"{"endOfTurnModel":false}"#, false), (#"{"endOfTurnModel":"no"}"#, true)] {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).endOfTurnModel == on, "\(json ?? "nil")")
    }
}

@Test func keySourceFollowsWhereTheKeyCameFrom() throws {
    let table: [(String?, [String: String], KeySource?)] = [
        (nil, [:], nil),
        (#"{"anthropicAPIKey":""}"#, [:], nil),
        (#"{"anthropicAPIKey":"f"}"#, [:], .file),
        (#"{"anthropicAPIKey":"f"}"#, ["ANTHROPIC_API_KEY": "e"], .environment),
        (nil, ["ANTHROPIC_API_KEY": "e"], .environment),
        (#"{"anthropicAPIKey":"f"}"#, ["ANTHROPIC_API_KEY": ""], .file),
    ]
    for (json, env, source) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: env)
        #expect(c.anthropicKeySource == source, "\(json ?? "nil") \(env)")
    }
}

@Test func followUpWindowDefaultsAndClamps() throws {
    let table: [(String?, Int)] = [(nil, 30000), ("{}", 30000), (#"{"followUpWindowMs":0}"#, 0), (#"{"followUpWindowMs":-5}"#, 0),
                                   (#"{"followUpWindowMs":5000}"#, 5000), (#"{"followUpWindowMs":999999}"#, 120000)]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).followUpWindowMs == expected, "\(json ?? "nil")")
    }
}

@Test func vocabularyEntriesAreCleanedAndCounted() throws {
    let many = (0..<203).map { #"{"hear":"w\#($0)","say":"W"}"# }.joined(separator: ",")
    let table: [(json: String, kept: [Vocabulary.Entry], skipped: Int)] = [
        (#"{}"#, [], 0),
        (#"{"vocabulary":"raptures"}"#, [], 1),
        (#"{"vocabulary":[{"hear":"raptures","say":"Raptors"}]}"#, [.init(hear: ["raptures"], say: "Raptors")], 0),
        (#"{"vocabulary":[{"hear":["a b","c"],"say":"X"}]}"#, [.init(hear: ["a b", "c"], say: "X")], 0),
        (#"{"vocabulary":[{"hear":"x"},{"say":"X"},{"hear":"x","say":""},{"hear":5,"say":"X"},7]}"#, [], 5),
        (#"{"vocabulary":[{"hear":"stop it","say":"X"},{"hear":"x","say":"never mind"},{"hear":"x","say":"Cancel"}]}"#, [], 3),
        (#"{"vocabulary":[{"hear":["halt","one","a b c d e f"],"say":"X"}]}"#, [.init(hear: ["one"], say: "X")], 0),
        (#"{"vocabulary":[{"hear":"x","say":"\#(String(repeating: "y", count: 101))"}]}"#, [], 1),
        (#"{"vocabulary":[{"hear":"x","say":"a\nb"},{"hear":"x","say":"a\tb"},{"hear":"x","say":"a\u001bb"},{"hear":"x","say":"a\u0085b"}]}"#, [], 4),
        (#"{"vocabulary":[{"hear":"x","say":"\n Raptors\t"},{"hear":"y","say":"👨‍👩‍👧"}]}"#, [.init(hear: ["x"], say: "Raptors"), .init(hear: ["y"], say: "👨‍👩‍👧")], 0),
        (#"{"vocabulary":[{"hear":["stop",\#((1...12).map { "\"s\($0)\"" }.joined(separator: ","))],"say":"X"}]}"#, [.init(hear: (1...10).map { "s\($0)" }, say: "X")], 0),
        (#"{"vocabulary":[\#(many)]}"#, (0..<200).map { .init(hear: ["w\($0)"], say: "W") }, 3),
    ]
    for row in table {
        let v = try AppConfig.load(from: Data(row.json.utf8), environment: [:]).vocabulary
        #expect(v.entries == row.kept, "\(row.json.prefix(80))")
        #expect(v.skipped == row.skipped, "\(row.json.prefix(80))")
    }
}

@Test func macrosDecodeAndABadValueNeverFailsTheConfig() throws {
    let table: [(json: String, kept: Int, skipped: Int)] = [
        (#"{}"#, 0, 0), (#"{"macros":{"night game":["click"]}}"#, 1, 0),
        (#"{"macros":["click"]}"#, 0, 1), (#"{"macros":"night game"}"#, 0, 1),
    ]
    for row in table {
        let c = try AppConfig.load(from: Data(row.json.utf8), environment: [:])
        #expect(c.macros.all.count == row.kept && c.macros.skipped == row.skipped, "\(row.json)")
    }
    #expect(try AppConfig.load(from: Data(#"{"macros":7,"silenceMs":500}"#.utf8), environment: [:]).silenceMs == 500)
}

@Test func routeMemoryAndReplayAreOnUnlessTheConfigSaysFalse() throws {
    let keys: [(String, KeyPath<AppConfig, Bool>)] = [("routeMemory", \.routeMemory), ("routeReplay", \.routeReplay), ("recentMemory", \.recentMemory), ("autoPacks", \.autoPacks)]
    for (key, path) in keys {
        let table: [(String?, Bool)] = [(nil, true), ("{}", true), (#"{"\#(key)":false}"#, false), (#"{"\#(key)":true}"#, true),
                                        (#"{"\#(key)":"no"}"#, true), (#"{"\#(key)":0}"#, true), (#"{"\#(key)":null}"#, true)]
        for (json, expected) in table {
            #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])[keyPath: path] == expected, "\(json ?? "nil")")
        }
    }
}

/// Sending made packs to GitHub is opt-in: off unless the config says true.
@Test func submitPacksIsOffUnlessTheConfigSaysTrue() throws {
    let table: [(String?, Bool)] = [(nil, false), ("{}", false), (#"{"submitPacks":true}"#, true), (#"{"submitPacks":"yes"}"#, false)]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).submitPacks == expected, "\(json ?? "nil")")
    }
    // The menu toggle (NH-257) sets only this key.
    let patched = try AppConfig.load(from: PackSubmission.configMerged(existing: Data(#"{"silenceMs":500}"#.utf8), on: true), environment: [:])
    #expect(patched.silenceMs == 500 && patched.submitPacks)
}

@Test func commandLogIsOnUnlessTheConfigSaysFalse() throws {
    let table: [(String?, Bool)] = [(nil, true), (#"{"commandLog":false}"#, false), (#"{"commandLog":true}"#, true),
                                    (#"{"commandLog":"no"}"#, true), (#"{"commandLog":1}"#, true), (#"{"commandLog":null}"#, true)]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).commandLog == expected, "\(json ?? "nil")")
    }
    #expect(try AppConfig.load(from: Data(#"{"commandLog":"no","silenceMs":500}"#.utf8), environment: [:]).silenceMs == 500)
    let patched = try AppConfig.load(from: CommandLogMenu.merged(existing: Data(#"{"silenceMs":500}"#.utf8), on: false), environment: [:])
    #expect(patched.silenceMs == 500 && !patched.commandLog)
}

@Test func packRegistryConfig() throws {
    let key = Data(repeating: 7, count: 32).base64EncodedString(), url = URL(string: "https://packs.example.org/i.json")!
    let table: [(String, PackRegistry.Setting, Int)] = [
        ("{}", .url(URL(string: PackRegistry.defaultURL)!), 1),
        (#"{"packRegistryURL":"\#(PackRegistry.defaultURL)"}"#, .url(URL(string: PackRegistry.defaultURL)!), 1),
        (#"{"packRegistryURL":""}"#, .off, 0),
        (#"{"packRegistryURL":"https://packs.example.org/i.json"}"#, .url(url), 0),
        (#"{"packRegistryURL":"https://packs.example.org/i.json","packRegistryKey":"\#(key)"}"#, .url(url), 1),
        (#"{"packRegistryURL":"http://packs.example.org/i.json","packRegistryKey":"\#(key)"}"#, .invalid("Registry URL must be https"), 0),
    ]
    for (json, setting, keys) in table {
        let c = try AppConfig.load(from: Data(json.utf8), environment: [:])
        #expect(c.packRegistry == setting && c.packRegistryTrustedKeys.count == keys, "\(json)")
    }
}

@Test func confirmDoneIsOnUnlessTheConfigSaysFalse() throws {
    let table: [(String?, Bool)] = [(nil, true), (#"{"confirmDone":false}"#, false), (#"{"confirmDone":true}"#, true),
                                    (#"{"confirmDone":"no"}"#, true), (#"{"confirmDone":null}"#, true)]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:]).confirmDone == expected, "\(json ?? "nil")")
    }
}

@Test func pointerGlideAndTakeoverKeysDefaultAndClamp() throws {
    let table: [(json: String?, glide: Int, stops: Bool)] = [
        (nil, 100, true), (#"{"pointerGlideMs":0,"stopOnUserInput":false}"#, 0, false),
        (#"{"pointerGlideMs":-5}"#, 0, true), (#"{"pointerGlideMs":9000}"#, 300, true), (#"{"stopOnUserInput":"no"}"#, 100, true),
    ]
    for row in table {
        let c = try AppConfig.load(from: row.json.map { Data($0.utf8) }, environment: [:])
        #expect(c.pointerGlideMs == row.glide && c.stopOnUserInput == row.stops, "\(row.json ?? "nil")")
    }
}

@Test func earlyStartAndTakeoverPauseKeys() throws {
    let table: [(json: String?, early: Bool, pause: Int)] = [
        (nil, true, 60), (#"{"earlyStart":false,"takeoverPauseSeconds":0}"#, false, 0),
        (#"{"takeoverPauseSeconds":-3}"#, true, 0), (#"{"takeoverPauseSeconds":9000}"#, true, 600),
        (#"{"earlyStart":"no","takeoverPauseSeconds":"x"}"#, true, 60),
    ]
    for row in table {
        let c = try AppConfig.load(from: row.json.map { Data($0.utf8) }, environment: [:])
        #expect(c.earlyStart == row.early && c.takeoverPauseSeconds == row.pause, "\(row.json ?? "nil")")
    }
    // Speculative start (plan P1): on by default; only a bool false turns it off.
    for (json, on) in [("{}", true), (#"{"speculativeStart":false}"#, false), (#"{"speculativeStart":"off"}"#, true)] {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).speculativeStart == on, "\(json)")
    }
    // Press first (NH-387): on by default; only a bool false turns it off.
    for (json, on) in [("{}", true), (#"{"pressFirst":false}"#, false), (#"{"pressFirst":"off"}"#, true)] {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).pressFirst == on, "\(json)")
    }
}

@Test func taskLoopAndScreenshotKeys() throws {
    // (json, taskLoop, taskScreenshots, conversation screenshots in effect)
    let table: [(String, TaskLoop, Bool, Bool)] = [
        (#"{"intentBackend":"claude","anthropicAPIKey":"k"}"#, .auto, true, true),
        (#"{"intentBackend":"claude","anthropicAPIKey":"k","taskScreenshots":false}"#, .auto, false, false),
        (#"{"intentBackend":"claude","anthropicAPIKey":"k","taskScreenshots":"no"}"#, .auto, true, true),
        (#"{"intentBackend":"claude","anthropicAPIKey":"k","taskLoop":"classic"}"#, .classic, true, false),
        (#"{"intentBackend":"claude","anthropicAPIKey":"k","taskLoop":"conversation"}"#, .conversation, true, true),
        (#"{"intentBackend":"claude","anthropicAPIKey":"k","taskLoop":"fast"}"#, .auto, true, true),
        (#"{"taskLoop":"conversation"}"#, .conversation, true, false),   // local backend: no pictures
    ]
    for (json, loop, shots, effective) in table {
        let c = try AppConfig.load(from: Data(json.utf8), environment: [:])
        #expect(c.taskLoop == loop && c.taskScreenshots == shots && c.conversationScreenshotsEnabled == effective, "\(json)")
    }
}

@Test func speakerThresholdKeysDefaultClampAndOrder() throws {
    // (json, threshold, short, confident): a wrong type keeps the default; short ≤ threshold ≤ confident.
    let table: [(String?, Double, Double, Double)] = [
        (nil, 0.55, 0.5, 0.57), (#"{"speakerThreshold":0.6}"#, 0.6, 0.5, 0.6), (#"{"speakerThreshold":"high"}"#, 0.55, 0.5, 0.57),
        (#"{"speakerThreshold":2,"speakerShortThreshold":-1}"#, 1, 0, 1), (#"{"speakerShortThreshold":0.7}"#, 0.55, 0.55, 0.57),
        (#"{"speakerConfidentThreshold":0.3}"#, 0.55, 0.5, 0.55),
    ]
    for (json, threshold, short, confident) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(c.speakerThreshold == threshold && c.speakerShortThreshold == short && c.speakerConfidentThreshold == confident,
                "\(json ?? "nil")")
    }
}

/// The corrections log (NH-267), the Messages database read (NH-279), spoken answers (NH-294) and drafts read aloud (NH-322) are opt-in: only a real `true` turns one on.
@Test func optInKeysAreOffUnlessTheConfigSaysTrue() throws {
    let keys: [(String, (AppConfig) -> Bool)] = [("correctionLog", \.correctionLog), ("messagesDatabase", \.messagesDatabase),
                                                ("speakAnswers", \.speakAnswers), ("readDrafts", \.readDrafts)]
    for (key, read) in keys {
        let table: [(String?, Bool)] = [(nil, false), ("{}", false), ("{\"\(key)\":true}", true),
                                        ("{\"\(key)\":\"yes\"}", false), ("{\"\(key)\":1}", false), ("{", false)]
        for (json, expected) in table {
            let config = (try? AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])) ?? AppConfig()
            #expect(read(config) == expected, "\(key) \(json ?? "nil")")
        }
    }
}

/// Skill autonomy (plan C5): `pays` and `deletes` stay `ask` whatever the file says, a bad class or value keeps the safe
/// default (D1: `sends` counts down 4 s), and the countdown stays between 2 and 15 s.
@Test func skillAutonomyIsParsedLenientlyAndClamped() throws {
    let safe = SkillPolicy.safe.byClass
    func with(_ changes: [Consequence: Autonomy]) -> [Consequence: Autonomy] { safe.merging(changes) { $1 } }
    let table: [(String?, [Consequence: Autonomy], Duration)] = [
        (nil, safe, .seconds(4)),
        ("{}", safe, .seconds(4)),
        (#"{"skillAutonomy":{"sends":"auto","reads_private":"ask","none":"countdown"}}"#,
         with([.sends: .auto, .readsPrivate: .ask, .none: .countdown]), .seconds(4)),
        (#"{"skillAutonomy":{"pays":"auto","deletes":"countdown","sends":"ask"}}"#, with([.sends: .ask]), .seconds(4)),
        (#"{"skillAutonomy":{"sends":"always","reads_private":1,"buys":"auto","none":"ask"}}"#, with([.none: .ask]), .seconds(4)),
        (#"{"skillAutonomy":"auto"}"#, safe, .seconds(4)),
        (#"{"skillCountdownMs":0}"#, safe, .seconds(2)),
        (#"{"skillCountdownMs":60000}"#, safe, .seconds(15)),
        (#"{"skillCountdownMs":6500}"#, safe, .milliseconds(6500)),
        (#"{"skillCountdownMs":"soon"}"#, safe, .seconds(4)),
    ]
    for (json, byClass, countdown) in table {
        let config = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(config.skillPolicy == SkillPolicy(byClass: byClass, countdown: countdown), "\(json ?? "nil")")
    }
}

/// Plan U3: the label size and overlay opacity default to today's look, are clamped to their ranges, and a value of
/// the wrong type keeps the default without failing the file.
@Test func labelSizeAndOverlayOpacityParseAndClamp() throws {
    // (json, labelSize, overlayOpacity)
    let table: [(String?, Int, Int)] = [
        (nil, 12, 100), ("{}", 12, 100), (#"{"labelSize":18,"overlayOpacity":50}"#, 18, 50),
        (#"{"labelSize":2,"overlayOpacity":0}"#, 9, 30), (#"{"labelSize":99,"overlayOpacity":250}"#, 24, 100),
        (#"{"labelSize":"big","overlayOpacity":"dim","moveStepPx":75}"#, 12, 100),
    ]
    for (json, size, opacity) in table {
        let c = try AppConfig.load(from: json.map { Data($0.utf8) }, environment: [:])
        #expect(c.labelSize == size && c.overlayOpacity == opacity, "\(json ?? "nil")")
    }
    #expect(try AppConfig.load(from: Data(#"{"labelSize":"big","moveStepPx":75}"#.utf8), environment: [:]).moveStepPx == 75)
}

@Test func writingInstructionsAreTrimmedCappedAndOptional() throws {
    let long = String(repeating: "a", count: 600)
    let table: [(String, String?)] = [
        ("{}", nil),
        (#"{"writingInstructions":"  "}"#, nil),
        (#"{"writingInstructions":5}"#, nil),
        (#"{"writingInstructions":" Write casually. "}"#, "Write casually."),
        (#"{"writingInstructions":"\#(long)"}"#, String(repeating: "a", count: 500)),
    ]
    for (json, expected) in table {
        #expect(try AppConfig.load(from: Data(json.utf8), environment: [:]).writingInstructions == expected, "\(json)")
    }
}
