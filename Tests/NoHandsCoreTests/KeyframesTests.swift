import Testing
import Foundation
import CoreGraphics
@testable import NoHandsCore

/// A synthetic 288 by 192 luma frame (12 by 8 tiles of 24 px): a flat background with things drawn on it.
private struct Luma {
    static let (w, h) = (288, 192)
    var px = [UInt8](repeating: 40, count: w * h)

    mutating func fill(_ r: CGRect, _ value: (Int, Int) -> UInt8) {
        for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) { px[y * Self.w + x] = value(x, y) } }
    }
    var thumb: LumaThumb { LumaThumb(width: Self.w, height: Self.h, luma: Data(px)) }
}

private let toast = CGRect(x: 168, y: 8, width: 112, height: 40)   // a banner at the top right
private let video = CGRect(x: 0, y: 112, width: 96, height: 72)    // a clip playing at the bottom left

private enum Shows { case caret, toast, video(Int) }

private func picture(_ things: [Shows]) -> Luma {
    var l = Luma()
    for t in things {
        switch t {
        case .caret: l.fill(CGRect(x: 100, y: 60, width: 2, height: 18)) { _, _ in 230 }
        case .toast: l.fill(toast) { x, y in (x / 6 + y / 5) % 3 == 0 ? 30 : 220 }   // a light card with dark text
        // Every 8 px block of the clip takes a new brightness each frame.
        case .video(let n): l.fill(video) { x, y in UInt8((n * 37 + (x / 8) * 53 + (y / 8) * 91) % 200 + 30) }
        }
    }
    return l
}

/// Plan V3: the earlier moments a turn gets are what came and went since the last turn, chosen by frame difference;
/// what keeps changing (a caret, a clip) or nothing changing gives none, and never pushes out a toast.
@Test func keyframesAreWhatCameAndWentNotWhatKeepsChanging() {
    // (frames between two turns, each a list of what it shows; whether the toast is among the moments; moments sent)
    let rows: [(String, [[Shows]], Bool, Int)] = [
        ("a toast shown and gone", [[.toast], [.toast], []], true, 1),
        ("a caret blinking", (0..<20).map { $0 % 2 == 0 ? [.caret] : [] }, false, 0),
        ("a clip playing, then a toast over it", (0..<16).map { [.video($0)] } + (16..<20).map { [.video($0), .toast] }
            + (20..<26).map { [.video($0)] }, true, 1),
        ("nothing changed", Array(repeating: [], count: 6), false, 0),
    ]
    for (name, frames, wantToast, sent) in rows {
        var ring = FrameRing<Int>()
        ring.observe(FrameGuardSample(at: 0, secureInput: false, passwordFocus: false))
        var t = 0.0
        func offer(_ l: Luma, _ i: Int) {
            t += 0.1
            ring.observe(FrameGuardSample(at: t - 0.01, secureInput: false, passwordFocus: false))
            #expect(ring.offer(LiveFrame(display: 1, at: t, width: Luma.w, height: Luma.h, bytes: 1, pixels: i), thumb: l.thumb) == .stored)
        }
        offer(picture([]), -1)              // the previous turn's frame
        #expect(ring.takeKeyframes().isEmpty, "\(name)")
        for (i, shows) in frames.enumerated() { offer(picture(shows), i) }
        let moments = ring.takeKeyframes()
        #expect(moments.count == sent, "\(name): \(moments.map(\.crop))")
        #expect(moments.contains { $0.crop.contains(toast) } == wantToast, "\(name)")
        #expect(moments.allSatisfy { !$0.crop.intersects(video) }, "\(name): the clip is never a moment")
    }
    // The moments are cleared with the buffer when withholding begins.
    var ring = FrameRing<Int>()
    ring.observe(FrameGuardSample(at: 0, secureInput: false, passwordFocus: false))
    for (i, l) in [picture([]), picture([.toast]), picture([])].enumerated() {
        _ = ring.offer(LiveFrame(display: 1, at: Double(i + 1) / 20, width: Luma.w, height: Luma.h, bytes: 1, pixels: i), thumb: l.thumb)
    }
    #expect(ring.keyframes.count == 2)
    ring.observe(FrameGuardSample(at: 0.2, secureInput: true, passwordFocus: false))
    #expect(ring.keyframes.count == 0 && ring.takeKeyframes().isEmpty)
}
