import Foundation
import CoreGraphics

/// Teach mode (plan U2): the agent points at the next step and says one short line; the user does it. Code decides
/// when a step is done (`TeachAdvance`), never the model.
public enum TeachRequest {
    /// Openers that ask to be shown, never to have it done. Matched at the start, after a polite lead-in.
    static let openers = ["teach me how to ", "teach me to ", "show me how to ", "walk me through "]
    static let leadIns = ["can you ", "could you ", "would you ", "please ", "hey ", "now "]

    /// What to teach (the words after the opener), or nil when the request is not a teach request.
    public static func topic(_ said: String) -> String? {
        var s = said.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        s = s.split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
        var stripped = true
        while stripped {
            stripped = false
            for lead in leadIns where s.hasPrefix(lead) { s.removeFirst(lead.count); stripped = true }
        }
        guard let opener = openers.first(where: s.hasPrefix) else { return nil }
        let rest = s.dropFirst(opener.count).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    /// A teach request where the agent harness does not run: it is never run as an ordinary task.
    public static let needsAgentLine = "teach mode needs Claude with agentHarness set to agent"
}

/// What the user says while a teach step waits.
public enum TeachControl: String, CaseIterable, Sendable, Equatable {
    case next, skip, doIt = "do it for me", stop

    static let phrases: [TeachControl: Set<String>] = [
        .next: ["next", "next step", "go on", "continue", "done", "i did it", "did it", "got it"],
        .skip: ["skip", "skip it", "skip this", "skip that", "skip this step", "skip this one"],
        .doIt: ["do it for me", "do it", "you do it", "do this one for me", "do this for me", "do that for me"],
        .stop: ["stop", "stop teaching", "cancel", "quit", "never mind"],
    ]

    /// The control the words are, or nil: any other words go to the model as the user's own.
    public static func parse(_ said: String) -> TeachControl? {
        var words = said.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted)
            .joined().split(whereSeparator: \.isWhitespace).map(String.init)
        while let first = words.first, ["ok", "okay", "please", "now", "alright"].contains(first) { words.removeFirst() }
        while let last = words.last, ["please", "now", "thanks"].contains(last) { words.removeLast() }
        let s = words.joined(separator: " ")
        return allCases.first { phrases[$0]?.contains(s) == true }
    }
}

/// One teach walk's steps: `pointing` while the agent marks the screen, `waiting` once its line is shown, then
/// `advanced` (the user did it, said next, or had it done for them) or `skipped`, and `done` at the end.
public struct TeachWalk: Equatable, Sendable {
    public enum State: Equatable, Sendable { case pointing, waiting, advanced, skipped, done }
    public enum Event: Equatable, Sendable {
        /// A mark went up (`annotate`).
        case point
        /// The step's line is shown and the walk waits (`show_step`).
        case show
        /// Code saw the user do the step (`TeachAdvance`).
        case learnerDid
        case control(TeachControl)
        /// The task ended (done, stuck, a stop).
        case finish
    }

    public private(set) var state = State.pointing
    public private(set) var step = 1

    public init() {}

    /// Applies `event`; false (and no change) when it does not fit the current state.
    @discardableResult
    public mutating func apply(_ event: Event) -> Bool {
        switch (state, event) {
        case (.done, _): return false
        case (_, .finish), (.waiting, .control(.stop)): state = .done
        case (.pointing, .point): break
        case (.advanced, .point), (.skipped, .point): step += 1; state = .pointing
        case (.pointing, .show), (.waiting, .show): state = .waiting   // the same step, explained again
        case (.advanced, .show), (.skipped, .show): step += 1; state = .waiting
        case (.waiting, .learnerDid), (.waiting, .control(.next)), (.waiting, .control(.doIt)): state = .advanced
        case (.waiting, .control(.skip)): state = .skipped
        default: return false
        }
        return true
    }
}

/// Whether the user did the step the walk waits on.
public enum TeachAdvance {
    public enum Why: Equatable, Sendable {
        /// The step's `expect` now holds (and did not when it was shown).
        case expected
        /// The user's own input, then a different screen.
        case learner
    }

    public static func decide(expect: ExpectedOutcome?, before: ScreenObservation, now: ScreenObservation,
                              learnerActed: Bool) -> Why? {
        if let expect, expect.check(now) == .met, expect.check(before) != .met { return .expected }
        if learnerActed, !Settle.same(before, now) { return .learner }
        return nil
    }
}

/// An `annotate` call: a circle, arrow or label at an element or a picture point.
public struct TeachMark: Equatable, Sendable {
    public enum Shape: String, CaseIterable, Sendable { case circle, arrow, label }
    public enum Target: Equatable, Sendable { case element(Int), point(CGPoint) }

    public var shape: Shape
    public var target: Target
    public var label: String?

    public static let labelLimit = 40
    /// A point target is marked as a square this many points wide.
    public static let pointSide: CGFloat = 44

    public init(shape: Shape, target: Target, label: String? = nil) {
        self.shape = shape; self.target = target; self.label = label.flatMap(Self.label)
    }

    /// Model text as the overlay shows it: one line, no control characters, cut to `labelLimit`; nil when empty.
    public static func label(_ raw: String) -> String? {
        let s = ClaudeRequestBuilder.sanitize(raw.precomposedStringWithCompatibilityMapping, limit: labelLimit)
            .trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? nil : s
    }

    /// Where the mark goes on screen (CG coordinates): the element's frame by the turn's numbering, or a square
    /// around a point of the turn's picture; or why not.
    public func screenMark(labels: [Int: UIElementInfo], shot: StepScreenshot?) -> Result<ScreenMark, TeachRefusal> {
        let frame: CGRect
        switch target {
        case .element(let n):
            guard let e = labels[n], e.frame.width > 0, e.frame.height > 0 else { return .failure(.init("no element \(n) in the list")) }
            frame = e.frame
        case .point(let p):
            guard let shot else { return .failure(.init(ScreenshotGeometry.needsPictureReason)) }
            guard (0...shot.imageSize.width).contains(p.x), (0...shot.imageSize.height).contains(p.y) else {
                return .failure(.init(ScreenshotGeometry.outsideReason))
            }
            let c = ScreenshotGeometry.screenPoint(fromImage: p, shot: shot)
            frame = CGRect(x: c.x - Self.pointSide / 2, y: c.y - Self.pointSide / 2, width: Self.pointSide, height: Self.pointSide)
        }
        return .success(ScreenMark(shape: shape, frame: frame, label: label))
    }
}

public struct TeachRefusal: Error, Equatable, Sendable {
    public var reason: String
    init(_ reason: String) { self.reason = reason }
}

/// A `show_step` call: the line for the user, what the screen shows once they did it, and the step itself, run
/// only when they say "do it for me".
public struct TeachStep: Equatable, Sendable {
    public var line: String
    public var expect: ExpectedOutcome?
    public var doIt: Action?
    public var doItExpect: ExpectedOutcome?

    public static let lineLimit = 160

    public init(line: String, expect: ExpectedOutcome? = nil, doIt: Action? = nil, doItExpect: ExpectedOutcome? = nil) {
        self.line = line; self.expect = expect; self.doIt = doIt; self.doItExpect = doItExpect
    }
}
