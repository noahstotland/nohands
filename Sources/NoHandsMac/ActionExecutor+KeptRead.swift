import Foundation
import CoreGraphics
import NoHandsCore

/// The executor's last walk for a spoken lookup (NH-204): its elements, its stamp and the screens it was walked for.
struct KeptLookup {
    var elements: [UIElementInfo]
    var stamp: KeptStamp
    var screens: [CGRect]
}

/// A click's element, re-read at act time (NH-195): the element, the walker that handed it out, the elements it was
/// chosen among, the recheck and what it decided.
struct CheckedClick {
    var element: UIElementInfo
    var provider: any ElementProviding
    var seen: [UIElementInfo]
    var check: ElementRecheck
    var choice: ClickChoice
}

/// `show numbers` and `click <name>` answer from the kept read when nothing can have changed since (NH-204).
extension ActionExecutor {
    /// Milliseconds since the user's own last key press, click or scroll (nil without a reader: the CLI, tests). An
    /// unreadable clock (NaN) counts as input just now: read again. The endpoint's known targets read it too (NH-218).
    nonisolated static func inputAgoMs(_ hardware: (any HardwareInputReading)?) -> Int? {
        hardware.map { h in
            InputKind.allCases.map { h.secondsSince($0) }.map { $0.isNaN ? 0 : $0.isFinite ? Int(min(max($0, 0), 1e6) * 1000) : Int.max }
                .min() ?? Int.max
        }
    }

    /// The elements for `show numbers` and `click <name>`: the kept read when `KeptRead.mayServe` holds, else a fresh
    /// walk (which is kept in turn). `kept` says which one it was.
    func lookupElements() async -> (elements: [UIElementInfo], kept: Bool) {
        if let k = servableKeptRead() {
            PipelineLog.info("lookup: kept read (\(k.elements.count) elements)")
            return (k.elements, true)
        }
        return (await freshElements(), false)
    }

    /// The kept read when `KeptRead.mayServe` holds now, else nil.
    func servableKeptRead() -> KeptLookup? {
        guard let watcher, let k = keptRead,
              KeptRead.mayServe(k.stamp, log: watcher.log(), frontmost: watcher.frontmostPID(), nowMs: watcher.nowMs(),
                                sameScreens: k.screens == ax.screenRectsCG(), inputAgoMs: Self.inputAgoMs(hardware)) else { return nil }
        return k
    }

    /// The element names of the kept read while it may serve, for acoustic scoring (NH-219); empty otherwise. Never
    /// walks the screen: no read is kept unless a spoken lookup made one.
    func keptNames() -> [String] {
        servableKeptRead()?.elements.map(\.title).filter { !$0.isEmpty } ?? []
    }

    /// Keeps a walk stamped before it began, unless no stamp was allowed or another app came in front during it.
    func keep(_ elements: [UIElementInfo], stamp: KeptStamp?, screens: [CGRect]) {
        guard let stamp, let watcher, watcher.frontmostPID() == stamp.pid else { return }
        keptRead = KeptLookup(elements: elements, stamp: stamp, screens: screens)
    }

    /// The recheck of the element behind a resolved click point and the click it allows; nil when the click has no
    /// such element (a grid cell, a point, an agent-desktop element) or the walker cannot tell it apart any more.
    func clickCheck(_ target: ClickTarget, _ resolution: TargetResolution, named: [UIElementInfo]?, button: MouseButton,
                    count: Int, screens: [CGRect], pressFirst: Bool = false) -> CheckedClick? {
        guard case .point(let p) = resolution,
              let (element, provider, seen) = clickedElement(target, at: p, named: named, screens: screens),
              let check = provider.recheck(element, screens: screens, allowMoved: ClickCheck.mayFollowMove(element, among: seen))
        else { return nil }
        let choice = ClickCheck.choose(check, title: element.title, button: button, count: count, screens: screens,
                                  pressFirst: pressFirst)
        return CheckedClick(element: element, provider: provider, seen: seen, check: check, choice: choice)
    }
}
