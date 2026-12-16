import Contacts
import Foundation
import NoHandsCore

/// Fixes a misheard recipient name by sound (plan P2). After the full pass of a request with a send lead ("text
/// Shivon I'm running late"), when the word after the lead is no known name or the recognizer was unsure of it, the
/// audio is scored with the CTC model (`AcousticScorer`, the one acoustic scoring uses) against the transcript as heard
/// and the transcript with each known name in that place. One name that fits clearly better replaces the word, so every
/// backend gets the right name; otherwise the word and the names that fit about as well go to the router as an
/// `Unsure:` line. Names are scored on the Mac and logged only under the private marker.
public actor NameRescorer {
    public struct Outcome: Sendable {
        public var text: String
        /// The recipient word the recognizer was unsure of, with names it may be; nil when there is none.
        public var unsure: UnsureWord?
        public var verdict: NameVerdict?
        public var ms: Double
    }

    private let scorer: @Sendable () async -> AcousticScorer?
    private let names: @Sendable () async -> [String]

    /// `scorer` gives the loaded scoring model or nil (not loaded, or it could not load); `names` the known names
    /// (`HeardNames.known`).
    public init(scorer: @escaping @Sendable () async -> AcousticScorer?, names: @escaping @Sendable () async -> [String]) {
        self.scorer = scorer
        self.names = names
    }

    public func fix(_ text: String, heard: Heard, audio: [Float]) async -> Outcome {
        let t0 = ContinuousClock.now
        func elapsed() -> Double { Double(t0.duration(to: .now) / .microseconds(1)) / 1000 }
        guard HeardNames.slot(text) != nil else { return Outcome(text: text, ms: 0) }
        let words = heard.words.isEmpty ? [] : heard.confidences(for: text)
        guard let plan = HeardNames.plan(text, words: words, names: await names()) else { return Outcome(text: text, ms: elapsed()) }
        let known = plan.variants.map(\.name)
        let asHeard = plan.unsure ? UnsureWord(heard: plan.heard, alternatives: NameChoice.soundAlikes(plan.heard, names: known)) : nil
        guard let scorer = await scorer() else { return Outcome(text: text, unsure: asHeard, ms: elapsed()) }
        let frames: [[Float]]
        do { frames = try await scorer.frames(audio) } catch {
            PipelineLog.warning("[names] scoring failed; kept the transcript", detail: "\(error)")
            return Outcome(text: text, unsure: asHeard, ms: elapsed())
        }
        let scores = await scorer.scores([text] + plan.variants.map(\.text), frames: frames)
        let verdict = NameChoice.decide(heardWord: plan.heard, heard: scores[0], unsure: plan.unsure, heardIsName: plan.isName, scored: Array(zip(plan.variants, scores.dropFirst())))
        let ms = elapsed()
        func f(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
        PipelineLog.info("[names] \(verdict.reason.rawValue) gain=\(f(verdict.gain)) lead=\(f(verdict.lead)) unsure=\(plan.unsure) "
                         + "names=\(plan.variants.count) " + String(format: "%.0fms", ms),
                         detail: "heard \"\(plan.heard)\" best \"\(verdict.best?.name ?? "")\" also \(verdict.alternatives)")
        if let fixed = verdict.replacement { return Outcome(text: fixed, verdict: verdict, ms: ms) }
        let unsure = plan.unsure || !verdict.alternatives.isEmpty ? UnsureWord(heard: plan.heard, alternatives: verdict.alternatives) : nil
        return Outcome(text: text, unsure: unsure, verdict: verdict, ms: ms)
    }
}

/// The names a recipient may be, for `NameRescorer`: the contacts' names when the Contacts grant is already given
/// (never asked for from here), and the people in local memory. Read at most once every few minutes and kept in
/// memory only.
public actor KnownNameSource {
    private let reader: any ContactReading
    private let memory: @Sendable () -> MemoryBook
    private let granted: @Sendable () -> Bool
    private var cached: (names: [String], at: ContinuousClock.Instant)?
    static let refresh: Duration = .seconds(300)

    public init(reader: any ContactReading = AddressBookReader(),
                memory: @escaping @Sendable () -> MemoryBook,
                granted: @escaping @Sendable () -> Bool = { CNContactStore.authorizationStatus(for: .contacts) == .authorized }) {
        self.reader = reader
        self.memory = memory
        self.granted = granted
    }

    public func names() async -> [String] {
        if let cached, cached.at.duration(to: .now) < Self.refresh { return cached.names }
        let contacts = granted() ? ((try? await reader.contacts()) ?? []) : []
        let names = HeardNames.known(contacts: contacts, memory: memory())
        cached = (names, .now)
        return names
    }
}
