import Foundation
import CoreGraphics

/// A picture of the focused window, in memory only. `windowFrame` is in global display coordinates with a top-left
/// origin (a window on a screen left of the primary has a negative x).
public struct StepScreenshot: Sendable, Equatable {
    public var jpeg: Data
    public var imageSize: CGSize
    /// What the picture shows, in global points: the focused window, or the whole display for a live frame (V2).
    public var windowFrame: CGRect
    public var app: String
    /// True for the agent harness's live frame of a whole display (V2); the request then says so.
    public var wholeDisplay: Bool
    public init(jpeg: Data, imageSize: CGSize, windowFrame: CGRect, app: String, wholeDisplay: Bool = false) {
        self.jpeg = jpeg; self.imageSize = imageSize; self.windowFrame = windowFrame; self.app = app
        self.wholeDisplay = wholeDisplay
    }
}

/// One display as the agent's turn frame sees it (V2).
public struct DisplaySpace: Sendable, Equatable {
    /// `CGDirectDisplayID`.
    public var id: UInt32
    /// The display's bounds in global points with a top-left origin, the space AX, CoreGraphics events and
    /// ScreenCaptureKit use: a display left of the main one has a negative x, one above it a negative y.
    public var frame: CGRect
    /// Backing pixels per point: 2 on Retina (a scaled "More Space" mode too, with more points), 1 otherwise.
    public var scale: CGFloat

    public init(id: UInt32, frame: CGRect, scale: CGFloat) { self.id = id; self.frame = frame; self.scale = scale }

    /// From AppKit's `NSScreen.frame` (bottom-left origin of the main display, y up): flipped about the main display's
    /// height, so a display above the main one (AppKit y >= its height) gets a negative y.
    public init(id: UInt32, appKitFrame: CGRect, mainHeight: CGFloat, scale: CGFloat) {
        self.init(id: id, frame: CoordinateMapper.toAppKit(appKitFrame, primaryScreenHeight: mainHeight), scale: scale)
    }
}

/// The agent harness's picture for a turn (V2): the freshest live frame of the display the focused window is on. The
/// capture covers the whole display (menu bar and notch area included, nothing cropped), so the mapping to screen
/// points is one linear map over `DisplaySpace.frame`, and a point click goes through `mapPoints` and the point-click
/// guard exactly as a window picture's does.
public enum TurnFrame {
    /// 46 tiles of 28 px: the long side is a whole number of tiles, so none of the long side's tokens is padding.
    public static let longSide = CGFloat(LiveViewPolicy.captureLongSide)

    /// The frame's pixel size: `longSide` on the long side, aspect kept, never more than the display's own pixels.
    public static func size(_ display: DisplaySpace) -> CGSize {
        ScreenshotGeometry.imageSize(window: display.frame.size, backingScale: display.scale, maxSide: longSide)
    }

    /// What an image costs the model: `ceil(w / 28) * ceil(h / 28)` tokens (vision docs, rechecked 2026-12-16).
    public static func tokens(_ size: CGSize) -> Int {
        Int((size.width / 28).rounded(.up)) * Int((size.height / 28).rounded(.up))
    }

    /// The display holding most of `window` (global top-left points); the first in `displays` on a tie; nil when the
    /// window is on none of them.
    public static func display(for window: CGRect, in displays: [DisplaySpace]) -> DisplaySpace? {
        var best: (display: DisplaySpace, area: CGFloat)?
        for d in displays {
            let overlap = d.frame.intersection(window)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > 0, area > (best?.area ?? 0) { best = (d, area) }
        }
        return best?.display
    }

    /// The step's picture for a frame of `display` at `imageSize` (the frame's own pixel size).
    public static func shot(jpeg: Data, imageSize: CGSize, display: DisplaySpace, app: String) -> StepScreenshot {
        StepScreenshot(jpeg: jpeg, imageSize: imageSize, windowFrame: display.frame, app: app, wholeDisplay: true)
    }
}

public enum PointMapping: Equatable, Sendable { case mapped([Action]), refused(String) }

/// Pure maths between a window picture and the screen.
public enum ScreenshotGeometry {
    public static let outsideReason = "point outside the screenshot"
    public static let needsPictureReason = "point needs a screenshot: say look first"
    public static let notFirstReason = "point must be the step's first action"

    /// How far (points) a window's frame may differ from the one photographed and still be the same window.
    public static let windowTolerance: CGFloat = 2

    /// True when two window frames match within `windowTolerance` on every edge.
    public static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= windowTolerance && abs(a.minY - b.minY) <= windowTolerance
            && abs(a.width - b.width) <= windowTolerance && abs(a.height - b.height) <= windowTolerance
    }

    /// Whether a point in `shot` still means the same place on screen. A window picture: the same app is in front
    /// and its window has the same frame. A whole-display turn frame (V2): the display it shows is still there with
    /// the same frame (`displays`, global points); the window in front is not the photographed rectangle, so it is
    /// not compared (the point-click guard judges what lies under the point).
    public static func stillShown(_ shot: StepScreenshot, frontApp: String, frontFrame: CGRect?, displays: [CGRect]) -> Bool {
        if shot.wholeDisplay { return displays.contains { sameFrame($0, shot.windowFrame) } }
        guard frontApp == shot.app, let frontFrame else { return false }
        return sameFrame(frontFrame, shot.windowFrame)
    }

    /// True when any action holds a `.point` (click, move_cursor, or either end of a drag).
    public static func holdsPoint(_ actions: [Action]) -> Bool { actions.contains { !points(in: $0).isEmpty } }

    /// Longest side at most `maxSide`, never larger than the window's real pixels. Aspect kept, whole pixels, each side at least 1.
    public static func imageSize(window: CGSize, backingScale: CGFloat, maxSide: CGFloat = 1200) -> CGSize {
        let w = window.width * backingScale, h = window.height * backingScale
        let k = min(1, maxSide / max(w, h, 1))
        return CGSize(width: max(1, (w * k).rounded()), height: max(1, (h * k).rounded()))
    }

    public static func screenPoint(fromImage p: CGPoint, shot: StepScreenshot) -> CGPoint {
        CGPoint(x: shot.windowFrame.minX + p.x * shot.windowFrame.width / shot.imageSize.width,
                y: shot.windowFrame.minY + p.y * shot.windowFrame.height / shot.imageSize.height)
    }

    public static func imagePoint(fromScreen p: CGPoint, shot: StepScreenshot) -> CGPoint {
        CGPoint(x: (p.x - shot.windowFrame.minX) * shot.imageSize.width / shot.windowFrame.width,
                y: (p.y - shot.windowFrame.minY) * shot.imageSize.height / shot.windowFrame.height)
    }

    /// Rewrites the `.point` in click, move_cursor or drag (both ends) from picture to screen coordinates, or says
    /// why not. A point is valid only in the step's first action, and only one action may hold one.
    public static func mapPoints(_ actions: [Action], shot: StepScreenshot) -> PointMapping {
        let holders = actions.indices.filter { !points(in: actions[$0]).isEmpty }
        if holders.isEmpty { return .mapped(actions) }
        if holders != [0] { return .refused(notFirstReason) }
        // Inclusive of the far edge: CGRect.contains is not.
        let size = shot.imageSize
        if points(in: actions[0]).contains(where: { !(0...size.width).contains($0.x) || !(0...size.height).contains($0.y) }) { return .refused(outsideReason) }
        var mapped = actions
        mapped[0] = rewrite(actions[0]) { screenPoint(fromImage: $0, shot: shot) }
        return .mapped(mapped)
    }

    private static func points(in action: Action) -> [CGPoint] {
        func p(_ t: MoveTarget) -> [CGPoint] { if case .point(let q) = t { [q] } else { [] } }
        switch action {
        case .click(.point(let q), _, _): return [q]
        case .moveCursor(let t): return p(t)
        case .drag(let from, let to): return p(from) + p(to)
        default: return []
        }
    }

    private static func rewrite(_ action: Action, _ f: (CGPoint) -> CGPoint) -> Action {
        func m(_ t: MoveTarget) -> MoveTarget { if case .point(let q) = t { .point(f(q)) } else { t } }
        switch action {
        case .click(.point(let q), let b, let n): return .click(.point(f(q)), button: b, count: n)
        case .moveCursor(let t): return .moveCursor(m(t))
        case .drag(let from, let to): return .drag(from: m(from), to: m(to))
        default: return action
        }
    }
}
