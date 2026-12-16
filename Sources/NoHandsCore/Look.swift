import Foundation

/// A spoken change to the pointer's speed or the overlay's look (plan U3). Grammar only: the intent decoder has no kind
/// for it.
public enum LookChange: Equatable, Codable, Sendable {
    case pointerFaster, pointerSlower
    /// A pointer speed level, 1 to 10 (the grammar refuses anything else).
    case pointerSpeed(Int)
    case resetPointer
    case labelsBigger, labelsSmaller
    case overlayBrighter, overlayDimmer
    /// Label size and opacity back to their defaults.
    case resetOverlay
}

/// The pointer speed and the overlay look the user can change by voice (plan U3). The pointer speed is a level that
/// sets two existing keys, `moveStepPx` (how far a bare "move up" goes) and `pointerGlideMs` (how long the pointer
/// glides to a target); level 5 is their defaults. `labelSize` is the badge number size in points, which also scales
/// the grid's numbers; `overlayOpacity` is the badges' and grid's opacity in percent.
public struct Look: Equatable, Sendable {
    public var pointerSpeed: Int
    public var labelSize: Int
    public var overlayOpacity: Int

    public static let speeds = 1...10
    public static let labelSizes = 9...24
    public static let opacities = 30...100
    public static let labelStep = 2
    public static let opacityStep = 20
    public static let standard = Look(pointerSpeed: 5, labelSize: 12, overlayOpacity: 100)
    /// Per level 1 to 10: how far a bare move goes (px) and how long a glide takes (ms).
    static let steps = [10, 20, 30, 40, 50, 75, 100, 150, 200, 300]
    static let glides = [300, 250, 200, 150, 100, 75, 50, 30, 15, 0]

    public init(pointerSpeed: Int, labelSize: Int, overlayOpacity: Int) {
        self.pointerSpeed = pointerSpeed.clamped(to: Self.speeds)
        self.labelSize = labelSize.clamped(to: Self.labelSizes)
        self.overlayOpacity = overlayOpacity.clamped(to: Self.opacities)
    }

    /// The look `config` holds: the pointer level whose move step is nearest `moveStepPx`.
    public init(config: AppConfig) {
        let level = Self.steps.indices.min { abs(Self.steps[$0] - config.moveStepPx) < abs(Self.steps[$1] - config.moveStepPx) } ?? 4
        self.init(pointerSpeed: level + 1, labelSize: config.labelSize, overlayOpacity: config.overlayOpacity)
    }

    public var moveStepPx: Int { Self.steps[pointerSpeed - 1] }
    public var pointerGlideMs: Int { Self.glides[pointerSpeed - 1] }

    public func applying(_ change: LookChange) -> Look {
        var next = self
        switch change {
        case .pointerFaster: next.pointerSpeed += 1
        case .pointerSlower: next.pointerSpeed -= 1
        case .pointerSpeed(let n): next.pointerSpeed = n
        case .resetPointer: next.pointerSpeed = Self.standard.pointerSpeed
        case .labelsBigger: next.labelSize += Self.labelStep
        case .labelsSmaller: next.labelSize -= Self.labelStep
        case .overlayBrighter: next.overlayOpacity += Self.opacityStep
        case .overlayDimmer: next.overlayOpacity -= Self.opacityStep
        case .resetOverlay:
            next.labelSize = Self.standard.labelSize
            next.overlayOpacity = Self.standard.overlayOpacity
        }
        return Look(pointerSpeed: next.pointerSpeed, labelSize: next.labelSize, overlayOpacity: next.overlayOpacity)
    }

    /// The HUD line after `change` made this look, saying when a limit stopped it.
    public func line(after change: LookChange, from old: Look) -> String {
        let limit = self == old ? " (the limit)" : ""
        switch change {
        case .pointerFaster, .pointerSlower, .pointerSpeed, .resetPointer: return "pointer speed \(pointerSpeed)\(limit)"
        case .labelsBigger, .labelsSmaller: return "labels \(labelSize) points\(limit)"
        case .overlayBrighter, .overlayDimmer: return "overlay \(overlayOpacity) percent\(limit)"
        case .resetOverlay: return "overlay reset"
        }
    }

    /// The config keys `change` sets, with this look's values. Nothing else in the file changes.
    public func keys(for change: LookChange) -> [(String, Int)] {
        switch change {
        case .pointerFaster, .pointerSlower, .pointerSpeed, .resetPointer:
            [("moveStepPx", moveStepPx), ("pointerGlideMs", pointerGlideMs)]
        case .labelsBigger, .labelsSmaller: [("labelSize", labelSize)]
        case .overlayBrighter, .overlayDimmer: [("overlayOpacity", overlayOpacity)]
        case .resetOverlay: [("labelSize", labelSize), ("overlayOpacity", overlayOpacity)]
        }
    }

    /// `existing` (nil means no file, treated as `{}`) with the keys `change` sets and nothing else changed.
    public func merged(existing: Data?, for change: LookChange) throws -> Data {
        var data = existing
        for (key, value) in keys(for: change) { data = try ConfigPatch.merged(existing: data, key: key, value: value) }
        return data ?? Data("{}\n".utf8)
    }
}

private extension Int {
    func clamped(to range: ClosedRange<Int>) -> Int { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
