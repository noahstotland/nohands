import AppKit
import NoHandsCore

/// An overlay that can outline what a task step is about to act on (NH-227).
@MainActor public protocol TargetOutlining: AnyObject {
    /// Outlines `frame` (CG coordinates) for a moment; it fades out by itself.
    func outline(_ frame: CGRect)
}

extension OverlayController: TargetOutlining {
    static let outlineSeconds = 0.6

    public func outline(_ frame: CGRect) {
        guard frame.width > 0, frame.height > 0 else { return }
        let rectCG = frame.insetBy(dx: -4, dy: -4)
        let panel = Self.makeOutlinePanel()
        panel.setFrame(CoordinateMapper.toAppKit(rectCG, primaryScreenHeight: Self.primaryHeight), display: false)
        panel.contentView = OutlineView(frame: CGRect(origin: .zero, size: rectCG.size))
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        Task { [weak panel] in
            try? await Task.sleep(for: .seconds(Self.outlineSeconds / 2))
            guard let panel else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = Self.outlineSeconds / 2
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak panel] in MainActor.assumeIsolated { panel?.orderOut(nil) } })
        }
    }

    private static func makeOutlinePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .screenSaver
        p.ignoresMouseEvents = true
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        return p
    }
}

private final class OutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6)
        path.lineWidth = 3
        NSColor.systemOrange.setStroke()
        path.stroke()
    }
}
