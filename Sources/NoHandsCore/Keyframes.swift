import Foundation
import CoreGraphics

// Keyframes (plan V3): what the screen showed between two turns of the agent and no longer shows, so a toast, a
// banner or a menu that came and went while the model thought still reaches it. The live buffer holds 2 s; a turn can
// take longer, so the set is chosen as frames arrive and kept apart from the buffer, inside `FrameRing`, which clears
// it with the buffer (withholding, the end of the task).

/// One earlier moment chosen for the next turn: the frame, and the part of it that changed (frame pixels).
public struct KeyframeChoice<Pixels: Sendable>: Sendable {
    public let frame: LiveFrame<Pixels>
    /// The changed area, padded and at least `Keyframes.minCrop` a side, inside the frame: what is sent.
    public let crop: CGRect
    /// Changed tiles that count (the difference from both the previous turn's frame and the current one).
    public let score: Int
}

public enum Keyframes {
    /// Frames held between two turns; at the capture size each is 1.56 MB, so at most 6.2 MB.
    public static let held = 4
    /// Frames sent with one turn.
    public static let sent = 3
    /// Changed tiles (after the busy mask and the small-region filter) that make a frame worth keeping.
    public static let minScore = 3
    /// Padding around the changed area, and the smallest crop side, in frame pixels.
    public static let pad: CGFloat = 24
    public static let minCrop: CGFloat = 112
    /// The most image tokens the earlier moments of one turn may cost: about two full frames.
    public static let tokenBudget = 2_700

    /// The crop around `changed` (frame pixels) for a frame of `width` by `height`.
    public static func crop(_ changed: CGRect, width: Int, height: Int) -> CGRect {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        var r = changed.insetBy(dx: -pad, dy: -pad)
        if r.width < minCrop { r = r.insetBy(dx: -(minCrop - r.width) / 2, dy: 0) }
        if r.height < minCrop { r = r.insetBy(dx: 0, dy: -(minCrop - r.height) / 2) }
        return r.intersection(bounds).integral.intersection(bounds)
    }
}

/// The keyframe set of one task. `offer` takes every stored frame with its thumbnail; `take` hands the next turn its
/// earlier moments and makes the newest frame the reference for the turn after.
///
/// A frame is kept when it differs (by `Keyframes.minScore` tiles, busy tiles and small groups aside) from the last
/// kept one, so one toast gives one frame however long it stays. A frame that differs little from the last kept one
/// replaces it when it differs more from the reference (a toast that slid in fully). Past `Keyframes.held`, the one
/// that differs least from the reference goes. At `take`, a frame is sent only when it differs from both the reference
/// (the previous turn's frame) and the current frame, at most `Keyframes.sent`, no two alike.
public struct KeyframeSet<Pixels: Sendable>: Sendable {
    private struct Held: Sendable { var frame: LiveFrame<Pixels>; var thumb: LumaThumb }

    private var reference: LumaThumb?
    private var newest: (at: Double, thumb: LumaThumb)?
    /// The last kept frame's thumbnail (the reference when none was kept), and whether it is a candidate.
    private var lastKept: LumaThumb?
    private var lastIsCandidate = false
    private var churn = ChurnMask()
    private var candidates: [Held] = []

    public init() {}

    public var count: Int { candidates.count }
    /// The newest frame's thumbnail and the tiles busy now: the action check (plan V4) compares around an action.
    public var latest: LumaThumb? { newest?.thumb }
    public var busy: [Bool] { churn.busy }
    public var bytes: Int { candidates.reduce(0) { $0 + $1.frame.bytes } }

    public mutating func clear() { self = KeyframeSet() }

    private func score(_ a: LumaThumb, _ b: LumaThumb) -> Int? {
        FrameDiff.changes(a, b).map { $0.significant(masked: churn.seen).count }
    }

    public mutating func offer(_ frame: LiveFrame<Pixels>, thumb: LumaThumb) {
        if let prev = newest?.thumb {
            if let map = FrameDiff.changes(prev, thumb) { churn.add(map) } else { clear() }   // another size: start over
        }
        newest = (frame.at, thumb)
        guard let reference, let lastKept else {
            reference = thumb; lastKept = thumb; lastIsCandidate = false
            return
        }
        guard let step = score(lastKept, thumb) else { return }
        if step >= Keyframes.minScore {
            candidates.append(Held(frame: frame, thumb: thumb))
            self.lastKept = thumb
            lastIsCandidate = true
        } else if lastIsCandidate, let last = candidates.last,
                  (score(reference, thumb) ?? 0) >= (score(reference, last.thumb) ?? 0) {
            candidates[candidates.count - 1] = Held(frame: frame, thumb: thumb)
            self.lastKept = thumb
        }
        if candidates.count > Keyframes.held {
            let scores = candidates.map { score(reference, $0.thumb) ?? 0 }
            if let worst = scores.indices.min(by: { scores[$0] < scores[$1] }) {
                candidates.remove(at: worst)
                if worst == candidates.count { lastIsCandidate = false; self.lastKept = candidates.last?.thumb ?? reference }
            }
        }
    }

    /// The earlier moments for the turn being built, oldest first, then a fresh interval from the newest frame.
    public mutating func take() -> [KeyframeChoice<Pixels>] {
        defer {
            reference = newest?.thumb
            lastKept = newest?.thumb
            lastIsCandidate = false
            candidates = []
            churn.resetSeen()
        }
        guard let reference, let current = newest else { return [] }
        var scored: [(held: Held, map: ChangeMap)] = []
        for c in candidates where c.frame.at < current.at {
            guard let fromRef = FrameDiff.changes(reference, c.thumb), let fromNow = FrameDiff.changes(current.thumb, c.thumb) else { continue }
            let map = fromRef.intersection(fromNow).significant(masked: churn.seen)
            if map.count >= Keyframes.minScore { scored.append((c, map)) }
        }
        var chosen: [(held: Held, map: ChangeMap, crop: CGRect)] = []
        var tokens = 0
        for s in scored.sorted(by: { $0.map.count > $1.map.count }) where chosen.count < Keyframes.sent {
            if chosen.contains(where: { (score($0.held.thumb, s.held.thumb) ?? 0) < Keyframes.minScore }) { continue }
            guard let changed = s.map.bounds(width: s.held.frame.width, height: s.held.frame.height) else { continue }
            let crop = Keyframes.crop(changed, width: s.held.frame.width, height: s.held.frame.height)
            let cost = TurnFrame.tokens(crop.size)
            if tokens + cost > Keyframes.tokenBudget { continue }
            tokens += cost
            chosen.append((s.held, s.map, crop))
        }
        return chosen.sorted { $0.held.frame.at < $1.held.frame.at }
            .map { KeyframeChoice(frame: $0.held.frame, crop: $0.crop, score: $0.map.count) }
    }
}

/// An earlier moment as the next turn carries it: the crop's JPEG, where it sits in the frame (the same pixels as the
/// turn's own screenshot, which comes from the same stream) and how long before that screenshot it was taken.
public struct EarlierMoment: Sendable, Equatable {
    public var jpeg: Data
    public var size: CGSize
    public var region: CGRect
    public var secondsBefore: Double

    public init(jpeg: Data, size: CGSize, region: CGRect, secondsBefore: Double) {
        self.jpeg = jpeg; self.size = size; self.region = region; self.secondsBefore = secondsBefore
    }

    /// What the moments of one turn cost the model, by the image formula (`TurnFrame.tokens`).
    public static func tokens(_ moments: [EarlierMoment]) -> Int { moments.reduce(0) { $0 + TurnFrame.tokens($1.size) } }

    /// The note before the moments. A point or a number is only ever valid against the current screenshot: the
    /// point-click mapping reads the turn's own picture alone, and the moments carry no badges.
    public static let intro = "Earlier moments: while you were thinking, part of the screen showed something it no longer shows "
        + "the same way. Each image below is a crop of an earlier frame, oldest first, labelled with when it was taken. "
        + "They are not the current screen and what they show may be gone: never click a point in them and never act on "
        + "something only they show. Points and element numbers are valid only against the current screenshot and the "
        + "element list that follow."

    /// The label before one moment's image.
    public static func label(_ m: EarlierMoment, index: Int) -> String {
        let r = m.region.integral
        return String(format: "Earlier moment %d: %.1f s before the current screenshot; the area x %d-%d, y %d-%d of "
                      + "the current screenshot's pixels, as it was then.", index, m.secondsBefore,
                      Int(r.minX), Int(r.maxX), Int(r.minY), Int(r.maxY))
    }
}
