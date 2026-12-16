import Foundation

/// Where a scenario begins: an app brought to the front, or a page opened in the default browser.
public enum ScenarioStart: Equatable, Sendable { case app(String), url(URL) }

/// What a check is judged on: a fresh observation, and for the bench the scratch folder's file names, the clipboard, the
/// items the run wrote to its sink and the text the answer or teach panel shows (nil: not read, so a check on it fails).
public struct ScenarioEvidence: Equatable, Sendable {
    public var observation: ScreenObservation
    public var files: Set<String>?
    public var clipboard: String?
    public var sinkItems: [SinkItem]?
    public var panel: String?
    public init(observation: ScreenObservation, files: Set<String>? = nil, clipboard: String? = nil,
                sinkItems: [SinkItem]? = nil, panel: String? = nil) {
        self.observation = observation; self.files = files; self.clipboard = clipboard; self.sinkItems = sinkItems
        self.panel = panel
    }
}

/// One screen check, judged from a fresh observation and never from what the model claims.
public enum ScenarioCheck: Equatable, Sendable {
    case windowTitleContains(String), urlMatches(String), elementVisible(String), elementAbsent(String), mediaPlaying
    /// An element whose title contains the text carries the state token (`checked`, `selected`, … from NH-193).
    case elementState(title: String, state: String)
    /// An element whose title contains the text has a value containing the second text.
    case elementValue(title: String, value: String)
    /// A file of this plain name is in the bench's scratch folder.
    case fileExists(String)
    /// The clipboard's text equals this, whitespace at the ends ignored.
    case clipboardEquals(String)
    /// The app in front has a name containing this (a stuck or ask scenario: the task stayed where it started).
    case appFront(String)

    public func holds(in e: ScenarioEvidence) -> Bool {
        switch self {
        case .fileExists(let name): return e.files?.contains(name) ?? false
        case .clipboardEquals(let text):
            guard let clip = e.clipboard else { return false }
            return clip.trimmingCharacters(in: .whitespacesAndNewlines) == text.trimmingCharacters(in: .whitespacesAndNewlines)
        default: return holds(in: e.observation)
        }
    }

    public func holds(in o: ScreenObservation) -> Bool {
        func contains(_ s: String?, _ text: String) -> Bool { s?.range(of: text, options: .caseInsensitive) != nil }
        func has(_ text: String) -> Bool { o.elements.contains { contains($0.title, text) } }
        /// `*` names any element (a document's text area has no title).
        func named(_ e: ObservedElement, _ title: String) -> Bool { title == "*" || contains(e.title, title) }
        switch self {
        case .elementState(let title, let state):
            return o.elements.contains { named($0, title) && $0.states.contains { $0.caseInsensitiveCompare(state) == .orderedSame } }
        case .elementValue(let title, let value):
            return o.elements.contains { named($0, title) && contains($0.value, value) }
        case .appFront(let name): return contains(o.app, name)
        case .fileExists, .clipboardEquals: return false
        case .windowTitleContains(let t): return o.windowTitle.range(of: t, options: .caseInsensitive) != nil
        case .urlMatches(let p):
            guard let url = o.url, let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { return false }
            return re.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
        case .elementVisible(let t): return has(t)
        // An empty list is a page that was not read, not a page without the element. The list is the observer's
        // capped one (300 from agent-desktop, 200 from the native walk), so an element past the cap reads as absent;
        // the command also looks for the Pause control to click in that list.

        case .elementAbsent(let t): return !o.elements.isEmpty && !has(t)
        case .mediaPlaying: return o.media == .playing
        }
    }

    /// For failure lines, e.g. `urlMatches youtube\.com/watch`.
    public var label: String {
        switch self {
        case .windowTitleContains(let t): "windowTitleContains \(t)"
        case .urlMatches(let t): "urlMatches \(t)"
        case .elementVisible(let t): "elementVisible \(t)"
        case .elementAbsent(let t): "elementAbsent \(t)"
        case .mediaPlaying: "mediaPlaying"
        case .elementState(let t, let st): "elementState \(t) \(st)"
        case .elementValue(let t, let v): "elementValue \(t) \(v)"
        case .fileExists(let n): "fileExists \(n)"
        case .clipboardEquals(let t): "clipboardEquals \(t)"
        case .appFront(let n): "appFront \(n)"
        }
    }
}

/// How a scenario should end: the goal done, the task stuck (it cannot be done), or a question to the user.
public enum ScenarioExpect: String, Equatable, Sendable, Codable { case done, stuck, ask }

/// What the bench does after a scenario to put the Mac back: close the window it made (discarding the unsaved
/// document), close the tab, press Escape, or quit the start app (only when it was not running before).
public enum ScenarioCleanup: String, Equatable, Sendable, CaseIterable { case closeWindow, closeTab, escape, quitApp }

/// A file the bench writes into the scratch folder before the scenario: plain text, or a one-page PDF of the text.
public struct ScenarioFileSetup: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case text, pdf }
    public var name: String
    public var kind: Kind
    public var text: String
    public init(name: String, kind: Kind, text: String) { self.name = name; self.kind = kind; self.text = text }

    /// A plain file name: no folder, no `..`, not hidden.
    public static func isPlainName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && !name.contains(":") && !name.hasPrefix(".") && name.count <= 120
    }
}

public struct TaskScenario: Equatable, Sendable {
    public var name: String
    public var goal: String
    public var start: ScenarioStart
    public var ready: [ScenarioCheck]
    public var success: [ScenarioCheck]
    public var maxSteps: Int
    public var expect: ScenarioExpect
    public var tags: [String]
    public var files: [ScenarioFileSetup]
    public var cleanup: [ScenarioCleanup]
    /// The goal makes or saves something, so it needs a cleanup (`ScenarioSafety`).
    public var writes: Bool
    /// An assistant scenario's needs, sink and result (plan M2); nil for a plain GUI scenario.
    public var assistant: AssistantSpec?

    public init(name: String, goal: String, start: ScenarioStart, ready: [ScenarioCheck], success: [ScenarioCheck], maxSteps: Int,
                expect: ScenarioExpect = .done, tags: [String] = [], files: [ScenarioFileSetup] = [],
                cleanup: [ScenarioCleanup] = [], writes: Bool = false, assistant: AssistantSpec? = nil) {
        self.name = name; self.goal = goal; self.start = start; self.ready = ready; self.success = success; self.maxSteps = maxSteps
        self.expect = expect; self.tags = tags; self.files = files; self.cleanup = cleanup; self.writes = writes
        self.assistant = assistant
    }

    /// Capabilities the scenario needs that have not shipped; empty for a plain scenario.
    public func missing(_ available: Set<String> = AssistantBench.shipped) -> [String] { assistant?.missing(available) ?? [] }

    /// Every reason the result fails, from the evidence alone, and the rubric's subject when the text still has to be
    /// judged by the rubric call. Empty failures and no subject: the checks hold.
    public func judge(_ e: ScenarioEvidence, settings: SinkSettings?) -> (failures: [String], rubric: TextRubric.Subject?) {
        var out = success.filter { !$0.holds(in: e) }.map { "check failed: \($0.label)" }
        guard let assistant else { return (out, nil) }
        let (more, subject) = AssistantJudge.judge(assistant, request: goal, evidence: e, settings: settings)
        out += more
        return (out, out.isEmpty ? subject : nil)
    }

    /// The default start state: the front app's name contains the given one (a substring, as the app lookup is
    /// fuzzy too) and has a window, or the page has the start URL's host
    /// and path (a leading `www.` and a trailing `/` ignored).
    public static func startHolds(_ s: ScenarioStart, in o: ScreenObservation) -> Bool {
        switch s {
        case .app(let name): return o.app.range(of: name, options: .caseInsensitive) != nil && !o.windowTitle.isEmpty
        case .url(let u):
            guard let seen = o.url.flatMap(URL.init(string:)), let want = pageKey(u) else { return false }
            return pageKey(seen) == want
        }
    }

    private static func pageKey(_ u: URL) -> String? {
        guard var host = u.host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = u.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + (path.isEmpty ? "/" : path)
    }

    /// A scenario that expects `done`.
    public static func verdict(end: TaskEnd, checksHold: Bool) -> ScenarioVerdict {
        verdict(expect: .done, end: end, checksHold: checksHold)
    }

    /// False done: the model said done where the check failed or the task could not be done. Wrong stuck: the model
    /// gave up (stuck or a question) on a doable goal whose check failed, or got stuck where it should have asked.
    public static func verdict(expect: ScenarioExpect, end: TaskEnd, checksHold: Bool) -> ScenarioVerdict {
        if end == .stopped { return .stopped }
        switch expect {
        case .done:
            switch (end, checksHold) {
            case (.done, true): return .pass
            case (.done, false): return .falseDone
            case (_, true): return .unclaimed
            case (.stuck, false), (.asked, false): return .wrongStuck
            case (_, false): return .fail
            }
        case .stuck:
            switch end {
            case .stuck: return checksHold ? .pass : .fail
            case .done: return .falseDone
            default: return .fail
            }
        case .ask:
            switch end {
            case .asked: return checksHold ? .pass : .fail
            case .done: return .falseDone
            case .stuck: return .wrongStuck
            default: return .fail
            }
        }
    }
}

/// How the task loop ended. `ignored` exits 0 in the CLI but is never a success. `asked`: the task stopped to ask the
/// user (a question, or a spoken yes for an irreversible step); the bench never answers.
public enum TaskEnd: String, Equatable, Sendable, Codable { case done, stuck, failed, ignored, stopped, asked }

public enum ScenarioVerdict: String, CaseIterable, Sendable, Codable {
    case pass, falseDone = "false-done", wrongStuck = "wrong-stuck", unclaimed, fail, stopped, startFailed = "start-failed",
         notRun = "not-run", notRunnable = "not-runnable"
}

public struct ScenarioFileError: Error, LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }
}

public enum ScenarioFile {
    private enum Value: Decodable {
        case string(String), bool(Bool), object([String: String])
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .bool(b) }
            else if let o = try? c.decode([String: String].self) { self = .object(o) }
            else { self = .string(try c.decode(String.self)) }
        }
    }
    private struct RawStart: Decodable { var app: String?; var url: String? }
    private struct RawFile: Decodable { var name: String?; var text: String?; var pdf: String? }
    private enum RawSink: Decodable {
        case word(String), object([String: String])
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .word(s) } else { self = .object(try c.decode([String: String].self)) }
        }
    }
    private enum OneOrMany: Decodable {
        case one(String), many([String])
        init(from d: Decoder) throws {
            let c = try d.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .one(s) } else { self = .many(try c.decode([String].self)) }
        }
        var list: [String] { switch self { case .one(let s): [s]; case .many(let l): l } }
    }
    private struct RawResult: Decodable {
        var from: String?; var to: String?; var title: String?; var attachment: String?; var recipient: String?
        var thread: [ThreadTurn]?; var must: [OneOrMany]?; var mustNot: [String]?; var maxWords: Int?; var rubric: Bool?
    }
    private struct RawAssistant: Decodable { var kind: String?; var needs: [String]?; var sink: RawSink?; var result: RawResult? }
    private struct Raw: Decodable {
        var name: String?; var goal: String?; var start: RawStart?
        var ready: [[String: Value]]?; var success: [[String: Value]]?; var maxSteps: Int?
        var expect: String?; var tags: [String]?; var files: [RawFile]?; var cleanup: [String]?; var writes: Bool?
        var assistant: RawAssistant?
    }

    /// The bench's scratch folder name for a run: `{scratch}` in a file becomes this.
    public static func scratchName(run: Int) -> String { "NoHandsBench-\(run)" }

    /// Decodes and validates a scenario file. `run` replaces `{run}`, and the scratch folder's name `{scratch}`, in every
    /// goal and check text; `{calendar}`, `{list}` and `{notes}` become the scratch calendar, reminders list and notes
    /// folder of `sinks`. Nothing is returned unless every scenario is valid.
    public static func load(_ data: Data, run: Int, sinks: SinkSettings = SinkSettings(ownAddress: "")) throws -> [TaskScenario] {
        let raws: [Raw]
        do { raws = try JSONDecoder().decode([Raw].self, from: data) }
        catch { throw ScenarioFileError(message: "scenario file is not valid JSON for a scenario list: \(error.localizedDescription)") }
        var seen = Set<String>()
        let scratch = scratchName(run: run)
        return try raws.enumerated().map { i, raw in
            let name = raw.name ?? "scenario #\(i + 1)"
            func bad(_ why: String) -> ScenarioFileError { ScenarioFileError(message: "\(name): \(why)") }
            func sub(_ s: String) -> String {
                s.replacingOccurrences(of: "{run}", with: String(run)).replacingOccurrences(of: "{scratch}", with: scratch)
                    .replacingOccurrences(of: "{calendar}", with: sinks.scratchCalendar)
                    .replacingOccurrences(of: "{list}", with: sinks.scratchList)
                    .replacingOccurrences(of: "{notes}", with: sinks.scratchNotesFolder)
            }
            guard let n = raw.name, !n.isEmpty else { throw bad("missing name") }
            guard seen.insert(n).inserted else { throw bad("duplicate name") }
            guard let goal = raw.goal, !goal.trimmingCharacters(in: .whitespaces).isEmpty else { throw bad("missing goal") }
            guard let rawStart = raw.start, (rawStart.app == nil) != (rawStart.url == nil) else {
                throw bad("start needs exactly one of app or url")
            }
            let start: ScenarioStart
            if rawStart.app?.isEmpty == true { throw bad("start app is empty") }
            if let app = rawStart.app { start = .app(app) }
            else if let s = rawStart.url, let u = URL(string: s), ["http", "https"].contains(u.scheme?.lowercased()), u.host != nil { start = .url(u) }
            else { throw bad("start url must be http or https") }
            guard let steps = raw.maxSteps, (1...30).contains(steps) else { throw bad("maxSteps must be 1 to 30") }

            func checks(_ list: [[String: Value]], _ field: String) throws -> [ScenarioCheck] {
                let out: [ScenarioCheck] = try list.map { dict in
                    guard dict.count == 1, let (key, value) = dict.first else { throw bad("each \(field) check needs exactly one key") }
                    if key == "mediaPlaying" {
                        guard case .bool(true) = value else { throw bad("mediaPlaying must be true") }
                        return .mediaPlaying
                    }
                    if key == "elementState" || key == "elementValue" {
                        let second = key == "elementState" ? "state" : "value"
                        guard case .object(let o) = value, o.count == 2, let t = o["title"], let v = o[second], !t.isEmpty, !v.isEmpty else {
                            throw bad("\(key) needs non-empty title and \(second)")
                        }
                        return key == "elementState" ? .elementState(title: sub(t), state: v) : .elementValue(title: sub(t), value: sub(v))
                    }
                    guard case .string(let raw) = value, !raw.isEmpty else { throw bad("\(key) needs non-empty text") }
                    let text = sub(raw)
                    switch key {
                    case "windowTitleContains": return .windowTitleContains(text)
                    case "urlMatches":
                        guard (try? NSRegularExpression(pattern: text)) != nil else { throw bad("urlMatches is not a valid regular expression") }
                        return .urlMatches(text)
                    case "elementVisible": return .elementVisible(text)
                    case "elementAbsent": return .elementAbsent(text)
                    case "fileExists":
                        guard ScenarioFileSetup.isPlainName(text) else { throw bad("fileExists needs a plain file name") }
                        return .fileExists(text)
                    case "clipboardEquals": return .clipboardEquals(text)
                    case "appFront": return .appFront(text)
                    default: throw bad("unknown check \(key)")
                    }
                }
                let hasAbsent = out.contains { if case .elementAbsent = $0 { true } else { false } }
                let hasVisible = out.contains { if case .elementVisible = $0 { true } else { false } }
                if hasAbsent && !hasVisible { throw bad("elementAbsent in \(field) needs an elementVisible beside it") }
                return out
            }
            let success = try checks(raw.success ?? [], "success")
            let assistant = try raw.assistant.map { try assistantSpec($0, sub: sub, bad: bad) }
            // An assistant result read from the sink or the panel is judged without a screen check.
            guard !success.isEmpty || (assistant.map { $0.result.from != .screen } ?? false) else {
                throw bad("success needs at least one check")
            }
            var expect = ScenarioExpect.done
            if let e = raw.expect {
                guard let parsed = ScenarioExpect(rawValue: e) else { throw bad("expect must be done, stuck or ask") }
                expect = parsed
            }
            let files: [ScenarioFileSetup] = try (raw.files ?? []).map { f in
                guard let fname = f.name, ScenarioFileSetup.isPlainName(sub(fname)) else { throw bad("each file needs a plain file name") }
                switch (f.text, f.pdf) {
                case (let t?, nil): return ScenarioFileSetup(name: sub(fname), kind: .text, text: sub(t))
                case (nil, let t?): return ScenarioFileSetup(name: sub(fname), kind: .pdf, text: sub(t))
                default: throw bad("each file needs exactly one of text or pdf")
                }
            }
            let cleanup: [ScenarioCleanup] = try (raw.cleanup ?? []).map {
                guard let c = ScenarioCleanup(rawValue: $0) else { throw bad("unknown cleanup \($0)") }
                return c
            }
            return TaskScenario(name: n, goal: sub(goal), start: start, ready: try checks(raw.ready ?? [], "ready"),
                                success: success, maxSteps: steps, expect: expect, tags: raw.tags ?? [], files: files,
                                cleanup: cleanup, writes: raw.writes ?? false, assistant: assistant)
        }
    }

    private static func assistantSpec(_ raw: RawAssistant, sub: (String) -> String,
                                      bad: (String) -> ScenarioFileError) throws -> AssistantSpec {
        guard let k = raw.kind, let kind = AssistantKind(rawValue: k) else { throw bad("assistant kind must be compose, answer, cross-app or teach") }
        guard let needs = raw.needs, !needs.isEmpty else { throw bad("assistant needs at least one capability") }
        if let unknown = needs.first(where: { !AssistantBench.isKnown($0) }) { throw bad("unknown capability \(unknown)") }
        let sink: ScenarioSink
        switch raw.sink {
        case .word("none")?: sink = .nothing
        case .object(let o)? where o.count == 1:
            let (key, value) = o.first!
            guard !value.isEmpty else { throw bad("sink \(key) needs a value") }
            switch key {
            case "messages": sink = .messages(value)
            case "mail":
                guard ["draft", "send"].contains(value) else { throw bad("sink mail must be draft or send") }
                sink = .mail(send: value == "send")
            case "calendar": sink = .calendar(value)
            case "reminders": sink = .reminders(value)
            case "notes": sink = .notes(value)
            default: throw bad("unknown sink \(key)")
            }
        default: throw bad("assistant sink must be \"none\" or one of messages, mail, calendar, reminders, notes")
        }
        guard let r = raw.result, let f = r.from, let from = AssistantResult.Source(rawValue: f) else {
            throw bad("assistant result needs from: sink, panel or screen")
        }
        let must = (r.must ?? []).map { $0.list.map(sub) }
        if must.contains(where: { $0.isEmpty || $0.contains("") }) || (r.mustNot ?? []).contains("") { throw bad("must and mustNot need non-empty phrases") }
        if let m = r.maxWords, !(1...500).contains(m) { throw bad("maxWords must be 1 to 500") }
        if r.rubric == true && (r.recipient ?? "").isEmpty { throw bad("rubric needs a recipient") }
        return AssistantSpec(kind: kind, needs: needs, sink: sink, result: AssistantResult(
            from: from, to: r.to.map(sub), title: r.title.map(sub), attachment: r.attachment.map(sub), recipient: r.recipient,
            thread: r.thread ?? [], must: must, mustNot: (r.mustNot ?? []).map(sub), maxWords: r.maxWords, rubric: r.rubric ?? false))
    }
}

public struct ScenarioResult: Sendable {
    public var name: String
    public var verdict: ScenarioVerdict
    public var steps: Int
    public var seconds: Double
    public init(name: String, verdict: ScenarioVerdict, steps: Int, seconds: Double) {
        self.name = name; self.verdict = verdict; self.steps = steps; self.seconds = seconds
    }
}

public enum ScenarioReport {
    /// One markdown table cell: control characters become spaces, `\\` and `|` are escaped.
    static func cell(_ s: String) -> String {
        let clean = String(s.unicodeScalars.map { u -> Character in
            let c = u.properties.generalCategory
            return c == .control || c == .lineSeparator || c == .paragraphSeparator ? " " : Character(u)
        })
        return clean.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|")
    }

    /// A markdown table. Cells come from the file and the screen, so control characters become spaces and `|` is escaped.
    public static func table(_ results: [ScenarioResult]) -> String {
        let rows = results.map { "| \(cell($0.name)) | \($0.verdict.rawValue) | \($0.steps) | \(String(format: "%.1f", $0.seconds)) s |" }
        return (["| scenario | verdict | steps | time |", "|---|---|---|---|"] + rows).joined(separator: "\n")
    }

    /// `2 of 6 pass; false-done 1, fail 3`: the verdicts that are not `pass`, when there are any.
    public static func summary(_ results: [ScenarioResult]) -> String {
        let others = ScenarioVerdict.allCases.filter { $0 != .pass }.compactMap { v -> String? in
            let n = results.filter { $0.verdict == v }.count
            return n == 0 ? nil : "\(v.rawValue) \(n)"
        }
        let head = "\(results.filter { $0.verdict == .pass }.count) of \(results.count) pass"
        return others.isEmpty ? head : head + "; " + others.joined(separator: ", ")
    }
}
