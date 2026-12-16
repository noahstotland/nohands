import AppKit
import NoHandsCore

/// The draft card's drawing (plan C4): the recipient, the whole text wrapped over as many lines as it takes, the
/// countdown with a thin bar, and one hint line. Same look as the corner task panel.
final class DraftCardView: NSView {
    static let width: CGFloat = 480
    private static let hPad: CGFloat = 16
    private static let vPad: CGFloat = 12
    private static let gap: CGFloat = 8
    private static let barHeight: CGFloat = 3
    private static let titleFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let textFont = NSFont.systemFont(ofSize: 15, weight: .regular)
    private static let smallFont = NSFont.systemFont(ofSize: 12, weight: .regular)
    private static let active = NSColor(calibratedRed: 0.45, green: 0.72, blue: 1, alpha: 1)
    private static let muted = NSColor(white: 0.7, alpha: 1)

    let content: DraftCardContent
    init(frame: CGRect, content: DraftCardContent) {
        self.content = content
        super.init(frame: frame)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    private static func attributed(_ text: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    private static func measure(_ text: String, _ font: NSFont, width: CGFloat) -> CGFloat {
        ceil(attributed(text, font, .white).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                         options: [.usesLineFragmentOrigin]).height)
    }

    static func height(of c: DraftCardContent, width: CGFloat) -> CGFloat {
        let inner = width - 2 * hPad
        return vPad + measure(c.title, titleFont, width: inner) + gap + measure(c.text, textFont, width: inner) + gap
            + barHeight + gap + measure(c.status, smallFont, width: inner) + 4 + measure(c.hint, smallFont, width: inner) + vPad
    }

    private func draw(_ s: NSAttributedString, y: CGFloat, width: CGFloat) -> CGFloat {
        let h = ceil(s.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin]).height)
        s.draw(with: CGRect(x: Self.hPad, y: y, width: width, height: h), options: [.usesLineFragmentOrigin])
        return y + h
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.08, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        let inner = bounds.width - 2 * Self.hPad
        var y = Self.vPad
        y = draw(Self.attributed(content.title, Self.titleFont, Self.muted), y: y, width: inner) + Self.gap
        y = draw(Self.attributed(content.text, Self.textFont, .white), y: y, width: inner) + Self.gap
        NSColor(white: 1, alpha: 0.12).setFill()
        NSBezierPath(roundedRect: CGRect(x: Self.hPad, y: y, width: inner, height: Self.barHeight), xRadius: 1.5, yRadius: 1.5).fill()
        if let progress = content.progress {
            Self.active.setFill()
            NSBezierPath(roundedRect: CGRect(x: Self.hPad, y: y, width: inner * progress, height: Self.barHeight),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
        y += Self.barHeight + Self.gap
        let statusColor = content.busy || content.progress != nil ? Self.active : NSColor(calibratedRed: 1, green: 0.8, blue: 0.3, alpha: 1)
        y = draw(Self.attributed(content.status, Self.smallFont, statusColor), y: y, width: inner) + 4
        _ = draw(Self.attributed(content.hint, Self.smallFont, Self.muted), y: y, width: inner)
    }
}
