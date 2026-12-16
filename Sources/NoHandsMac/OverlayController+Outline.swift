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

extension OverlayController: Annotating {
    static let markInset: CGFloat = 8
    static let arrowSide: CGFloat = 64

    /// One click-through, non-activating panel per mark, at `.screenSaver` level like the outline. The live frames and
    /// the window pictures sent to the model leave NoHands' own windows out, so the marks are never in them.
    public func showMarks(_ marks: [ScreenMark], line: String?) {
        hideMarks()
        for mark in marks where mark.frame.width > 0 && mark.frame.height > 0 {
            let ring = mark.frame.insetBy(dx: -Self.markInset, dy: -Self.markInset)
            switch mark.shape {
            case .circle: addMark(ring, MarkView(frame: CGRect(origin: .zero, size: ring.size), kind: .circle))
            case .arrow:
                let s = Self.arrowSide
                let box = CGRect(x: ring.minX - s, y: ring.minY - s, width: s, height: s)
                addMark(box, MarkView(frame: CGRect(origin: .zero, size: box.size), kind: .arrow))
            case .label: break
            }
            if let text = mark.label { addLabel(text, under: ring) }
        }
        if let line { teachShown.append(([line] + marks.compactMap(\.label)).joined(separator: " · ")) }
    }

    public func hideMarks() {
        for p in markPanels { p.orderOut(nil) }
        markPanels = []
    }

    private func addMark(_ rectCG: CGRect, _ view: NSView) {
        let panel = Self.makeOutlinePanel()
        panel.setFrame(CoordinateMapper.toAppKit(rectCG, primaryScreenHeight: Self.primaryHeight), display: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        markPanels.append(panel)
    }

    private func addLabel(_ text: String, under ring: CGRect) {
        let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let box = CGRect(x: ring.minX, y: ring.maxY + 4, width: ceil(size.width) + 16, height: ceil(size.height) + 8)
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = .white
        field.frame = CGRect(x: 8, y: 4, width: box.width - 16, height: box.height - 8)
        let back = NSView(frame: CGRect(origin: .zero, size: box.size))
        back.wantsLayer = true
        back.layer?.backgroundColor = NSColor.systemOrange.cgColor
        back.layer?.cornerRadius = 6
        back.addSubview(field)
        addMark(box, back)
    }
}

private final class MarkView: NSView {
    enum Kind { case circle, arrow }
    let kind: Kind
    init(frame: CGRect, kind: Kind) { self.kind = kind; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemOrange.setStroke()
        switch kind {
        case .circle:
            let path = NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
            path.lineWidth = 4
            path.stroke()
        case .arrow:
            // From the top-left corner down to the bottom-right one, where the target starts (AppKit's y is up).
            let tip = CGPoint(x: bounds.maxX - 2, y: bounds.minY + 2)
            let path = NSBezierPath()
            path.move(to: CGPoint(x: bounds.minX + 4, y: bounds.maxY - 4))
            path.line(to: tip)
            path.move(to: tip)
            path.line(to: CGPoint(x: tip.x - 16, y: tip.y + 2))
            path.move(to: tip)
            path.line(to: CGPoint(x: tip.x - 2, y: tip.y + 16))
            path.lineWidth = 5
            path.lineCapStyle = .round
            path.stroke()
        }
    }
}
