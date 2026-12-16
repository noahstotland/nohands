import Testing
import Foundation
@testable import NoHandsCore

/// A frame's pixels the test can watch go away.
private final class FakePixels: Sendable {}

private func frame(_ at: Double, display: UInt32 = 1, _ pixels: FakePixels = FakePixels()) -> LiveFrame<FakePixels> {
    LiveFrame(display: display, at: at, width: 1288, height: 805, bytes: 10, pixels: pixels)
}

private func clear(_ at: Double) -> FrameGuardSample { FrameGuardSample(at: at, secureInput: false, passwordFocus: false) }

/// Every frame is judged by the guard samples around its capture time, and withholding clears what came before.
@Test func everyFrameIsWithheldUnderSecureInputOrPasswordFocus() {
    enum Step { case sample(Double, secure: Bool, password: Bool), frame(Double, FrameOffer) }
    // (steps, frame times left in the buffer)
    let rows: [([Step], [Double])] = [
        // No sample yet: nothing vouches for the frame.
        ([.frame(0.05, .unguarded)], []),
        ([.sample(0, secure: false, password: false), .frame(0.05, .stored), .frame(0.15, .stored)], [0.05, 0.15]),
        // Taken before the first clear sample.
        ([.sample(0.1, secure: false, password: false), .frame(0.05, .withheld)], []),
        // Secure input and a focused password field both withhold, and clear the frames taken just before.
        ([.sample(0, secure: false, password: false), .frame(0.05, .stored), .sample(0.1, secure: true, password: false),
          .frame(0.12, .withheld)], []),
        ([.sample(0, secure: false, password: false), .frame(0.05, .stored), .sample(0.1, secure: false, password: true),
          .frame(0.12, .withheld)], []),
        // After withholding ends, a frame taken between the withheld sample and the clear one is still withheld.
        ([.sample(0, secure: false, password: false), .sample(0.1, secure: false, password: true),
          .sample(0.2, secure: false, password: false), .frame(0.15, .withheld), .frame(0.25, .stored)], [0.25]),
        // The sampler fell behind: a frame far past the newest clear sample is dropped (fail closed).
        ([.sample(0, secure: false, password: false), .frame(0.25, .stored), .frame(0.5, .unguarded)], [0.25]),
        ([.sample(0, secure: false, password: false), .frame(0.2, .stored), .frame(0.1, .outOfOrder)], [0.2]),
    ]
    for (i, (steps, left)) in rows.enumerated() {
        var ring = FrameRing<FakePixels>()
        for step in steps {
            switch step {
            case .sample(let at, let secure, let password):
                ring.observe(FrameGuardSample(at: at, secureInput: secure, passwordFocus: password))
            case .frame(let at, let expected):
                #expect(ring.offer(frame(at)) == expected, "row \(i) frame \(at)")
            }
        }
        #expect(ring.frames.map(\.at) == left, "row \(i)")
    }
}

/// The buffer keeps the newest `capacity` frames, answers per display, and after `clear()` nothing holds a frame.
@Test func theRingEvictsTheOldestAndClearReleasesEveryFrame() {
    var ring = FrameRing<FakePixels>(capacity: 3)
    ring.observe(clear(0))
    weak var first: FakePixels?
    weak var last: FakePixels?
    do {
        let a = FakePixels(), z = FakePixels()
        first = a
        last = z
        #expect(ring.offer(frame(0.01, a)) == .stored)
        for (n, t) in [0.02, 0.03, 0.04].enumerated() {
            ring.observe(clear(t))
            #expect(ring.offer(frame(t + 0.001, display: n == 1 ? 2 : 1)) == .stored)
        }
        ring.observe(clear(0.05))
        #expect(ring.offer(frame(0.051, z)) == .stored)
    }
    #expect(first == nil)   // evicted, and released
    #expect(ring.count == 3)
    #expect(ring.freshest()?.at == 0.051 && ring.freshest(display: 2)?.at == 0.031)
    #expect(ring.frames(since: 0.031).map(\.at) == [0.041, 0.051])
    #expect(ring.frames(since: 0, display: 2).map(\.at) == [0.031])
    ring.clear()
    #expect(ring.isEmpty && last == nil)
    // A cleared ring needs a fresh clear sample before it stores again.
    #expect(ring.offer(frame(0.06)) == .unguarded)
}

@Test func liveViewRunsOnlyForTheClaudeAgentHarness() {
    let rows: [(EffectiveBackend, Bool, Bool, Bool)] = [
        (.claude, true, true, true),
        (.claude, false, true, false),   // the classic conversation loop (agentHarness at its default)
        (.claude, true, false, false),   // task screenshots off
        (.local, true, true, false),     // never on the local path
        (.off, true, true, false),
    ]
    for (backend, agent, shots, expected) in rows {
        #expect(LiveViewPolicy.runs(backend: backend, agentHarness: agent, taskScreenshots: shots) == expected, "\(backend) \(agent) \(shots)")
    }
}
