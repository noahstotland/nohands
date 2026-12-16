import Foundation
import CoreGraphics

// Verify in code and interrupt on surprise (plan V4), the pure part. After a click of an agent batch, code decides
// from the live frames, the action's own expectation and the app's Accessibility notices whether it did something,
// so a batch can go on without a model turn and stops where a click did nothing. While a reply streams, a sheet, a
// window or an app switch no action of the agent explains means the plan in flight was made for a screen that is
// gone. Both are agent harness only.

/// What an action's check found.
public enum ActionVerdict: Equatable, Sendable {
    /// Something shows it worked; the text says what, for the tool result.
    case confirmed(String)
    /// Code could see the place it aimed at, and nothing there or in the app's notices changed.
    case noEffect(String)
    /// Code could not see enough to say (no frames, no place to look): the batch goes on as before.
    case unknown
}

/// What the check reads. Every field may be missing; missing evidence never confirms.
public struct ActionEvidence: Sendable {
    /// The newest frame before the action and the newest after its wait, as thumbnails of one display.
    public var before: LumaThumb?
    public var after: LumaThumb?
    /// Tiles that keep changing (video, a spinner, a caret) at check time: a change there proves nothing.
    public var busy: [Bool]?
    /// Where the action aimed, in frame pixels (the element's frame, or around the point).
    public var region: CGRect?
    /// The action's own `expect`, checked on a fresh read, when the model sent one.
    public var expectation: ExpectedOutcome.Verdict?
    /// Notices of the app in front since the action began, and those of an equally long span just before it.
    public var notices: [ScreenNotice]
    public var background: [ScreenNotice]

    public init(before: LumaThumb? = nil, after: LumaThumb? = nil, busy: [Bool]? = nil, region: CGRect? = nil,
                expectation: ExpectedOutcome.Verdict? = nil, notices: [ScreenNotice] = [], background: [ScreenNotice] = []) {
        self.before = before; self.after = after; self.busy = busy; self.region = region; self.expectation = expectation
        self.notices = notices; self.background = background
    }
}

public enum ActionCheck {
    /// Changed tiles in the padded region that confirm: two, so a caret's blink (one tile) never does.
    public static let minTiles = 2
    /// The region is widened by this many pixels on every side (a highlight, a focus ring, a menu below a button).
    public static let regionPad: CGFloat = 24
    /// Around a point click, this many pixels on every side.
    public static let pointRadius: CGFloat = 32
    /// How long after the action the frame is taken (ScreenCaptureKit delivers a changed frame within 0.1 s).
    public static let wait: Duration = .milliseconds(350)

    /// The actions checked: presses on an element or a point, whose silent failure leaves the rest of a batch acting
    /// on the wrong screen. Typing is checked by the executor's focus check, reads change nothing, and a skill
    /// reports its own result.
    public static func checks(_ action: Action) -> Bool {
        switch action {
        case .click(.label, _, _), .click(.point, _, _), .clickIn: true
        default: false
        }
    }

    /// The verdict. In order: the action's own expectation met; a change of `minTiles` tiles, not busy, in the padded
    /// region; a notice the app did not also send just before the action. With frames before and after and a region
    /// to look at, and none of these, the action did nothing visible. Anything less is unknown.
    public static func verdict(_ e: ActionEvidence) -> ActionVerdict {
        if case .met? = e.expectation { return .confirmed("confirmed: the expected screen is showing") }
        var looked = false
        if let before = e.before, let after = e.after, let region = e.region, let map = FrameDiff.changes(before, after) {
            let place = map.tiles(in: region.insetBy(dx: -regionPad, dy: -regionPad))
            if !place.isEmpty {
                looked = true
                let busy = e.busy?.count == map.tiles.count ? e.busy : nil
                let changed = place.filter { map.tiles[$0] && busy?[$0] != true }.count
                if changed >= minTiles { return .confirmed("confirmed: the screen changed where it aimed") }
            }
        }
        if let kind = e.notices.first(where: { !e.background.contains($0) }) {
            return .confirmed("confirmed: the app reported \(describe(kind))")
        }
        return looked ? .noEffect(noEffectLine) : .unknown
    }

    /// The failure a click with no visible effect reports; the batch stops there.
    public static let noEffectLine = "no visible effect: nothing changed where it aimed and the app reported nothing. "
        + "It may still have worked; it was not repeated. Look at the screen before trying again"

    static func describe(_ n: ScreenNotice) -> String {
        switch n {
        case .windowCreated: "a new window"
        case .sheetCreated: "a sheet"
        case .menuOpened: "a menu opening"
        case .menuClosed: "a menu closing"
        case .focusedWindowChanged, .mainWindowChanged: "another window in front"
        case .focusedElementChanged: "a focus change"
        case .valueChanged: "a value change"
        case .titleChanged: "a title change"
        case .loadComplete: "a page load"
        case .selectedChildrenChanged, .selectedRowsChanged, .selectedCellsChanged, .selectedColumnsChanged: "a selection change"
        case .rowExpanded, .rowCollapsed, .rowCountChanged: "a list change"
        case .elementCreated, .elementDestroyed, .layoutChanged: "a layout change"
        case .windowMoved, .windowResized, .windowMiniaturized, .windowDeminiaturized: "a window change"
        }
    }
}

/// What makes a change while the reply streams unexpected (plan V4), and how often it may interrupt.
public enum Surprise {
    /// A notice or app switch this soon after the agent's last action ended is that action's doing (a sheet after
    /// "Export…", a window after "New", an app after a link): expected.
    public static let graceMs = 1500
    /// The grace after an action that came with an `expect` (`ExpectedOutcome`): the model said the screen would
    /// change, so a slow sheet or window is still its doing.
    public static let expectGraceMs = 5000
    /// Interrupts in a row (no reply finished between them) before surprises are let pass: a screen that keeps
    /// changing cannot hold the task in a loop.
    public static let maxInARow = 2
    /// Interrupts in one task.
    public static let maxPerTask = 5

    /// Kinds that mean a new surface: the plan in flight was made without it.
    static func surface(_ n: ScreenNotice) -> String? {
        switch n {
        case .sheetCreated: "a sheet or dialog opened"
        case .windowCreated: "a new window opened"
        case .focusedWindowChanged, .mainWindowChanged: "another window came to the front"
        default: nil
        }
    }

    /// One line saying what appeared, or nil when nothing unexpected did. `events`: the followed app's notices;
    /// `sinceMs`: when the turn was sent (what came at or before it is on the screen the model got); `lastActionEndMs`: when the
    /// agent's last action ended, in this turn or before; `acting`: an action runs now (its effects are expected).
    /// `frontAtStart`/`frontNow`: the app in front when the turn was sent and now (`frontName` names it), never NoHands.
    /// `expected`: the last action came with an `expect`.
    public static func line(events: [NoticeEvent], sinceMs: Int, nowMs: Int, lastActionEndMs: Int?, expected: Bool = false, acting: Bool,
                            frontAtStart: Int32?, frontNow: Int32?, frontName: String?, app: String,
                            inARow: Int, inTask: Int) -> String? {
        guard !acting, inARow < maxInARow, inTask < maxPerTask else { return nil }
        // An action's own effects come during it and up to `graceMs` after; the turn's screen showed what came before.
        let expectedUntil = (lastActionEndMs ?? Int.min / 2) + (expected ? expectGraceMs : graceMs)
        if let a = frontAtStart, let b = frontNow, a != b, nowMs > expectedUntil {
            return "While you were thinking, \(frontName.map { "\"\(ClaudeRequestBuilder.screenText($0, limit: 60))\"" } ?? "another app") came to the front."
        }
        let place = app.isEmpty ? "" : " in \"\(ClaudeRequestBuilder.screenText(app, limit: 60))\""
        if let what = events.first(where: { $0.atMs > sinceMs && $0.atMs > expectedUntil && surface($0.notice) != nil })
            .flatMap({ surface($0.notice) }) {
            return "While you were thinking, \(what)\(place)."
        }
        return nil
    }

    /// The note the next turn carries after an interrupt: what appeared, and which of the cut-off reply's calls ran.
    public static func note(_ line: String, ran: [String]) -> String {
        line + " Your reply was cut off and is not kept, because it was planned for the screen before that. "
            + (ran.isEmpty ? "None of its calls ran." : "Of its calls, these ran: " + ran.joined(separator: "; "))
            + " The screen below is fresh."
    }
}
