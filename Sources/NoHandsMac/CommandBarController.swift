import AppKit
import NoHandsCore

/// The command bar (plan U1): one line to type a request, in the draft card's look. It is the one NoHands surface that
/// takes keyboard focus, and it takes it without activating NoHands (a non-activating panel), so the app in front keeps
/// its menu bar and NoHands never shows in the Dock. Before a request runs the bar is gone and the app that was in
/// front has focus again, because requests act on the frontmost app ("close tab", a menu item, typed text).
///
/// Return runs the request, Escape closes the bar (and stops what is running, if anything is), the hotkey again
/// closes it, the up and down arrows walk this session's requests. Nothing typed here is logged by the bar.
@MainActor public final class CommandBarController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    /// Runs a request once focus is back in the app that was in front.
    public var onSubmit: ((String) async -> Void)?
    /// A task runs or the draft card is up: Escape stops it.
    public var isRunning: () -> Bool = { false }
    /// Escape while something runs.
    public var onStop: (() -> Void)?
    /// The shortcut as shown in the hint ("⌃⌥⌘Space"); empty when none is registered.
    public var shortcut = ""

    private var state = CommandBarState()
    private var panel: CommandBarPanel?
    private var field: NSTextField?
    private var hint: NSTextField?
    private var previousApp: NSRunningApplication?

    public override init() {}

    public var isOpen: Bool { state.isOpen }

    /// The hotkey and the menu item: opens the bar, or closes it when open.
    public func toggle() {
        if state.isOpen {
            state.close()
            hide()
            restoreFocus()
        } else if state.toggle() {
            show()
        }
    }

    // MARK: - Showing

    private static let width: CGFloat = 480
    private static let height: CGFloat = 74
    private static let hPad: CGFloat = 16

    private func show() {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let width = min(Self.width, visible.width - 32)
            // A third of the way down: below the draft card and answer panel, which sit at the top.
            let y = visible.maxY - visible.height * 0.33 - Self.height
            panel.setFrame(CGRect(x: visible.midX - width / 2, y: y, width: width, height: Self.height), display: false)
        }
        field?.stringValue = ""
        hint?.stringValue = hintLine()
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        (field?.currentEditor() as? NSTextView)?.insertionPointColor = .white
    }

    private func hintLine() -> String {
        var parts = ["Return runs it", isRunning() ? "Esc stops what is running" : "Esc closes"]
        if !state.history.isEmpty { parts.append("↑ earlier") }
        if !shortcut.isEmpty { parts.append("\(shortcut) toggles") }
        return parts.joined(separator: " · ")
    }

    private func hide() {
        field?.stringValue = ""
        panel?.orderOut(nil)
    }

    /// Gives focus back to the app that was in front, if NoHands took it (the panel does not activate NoHands, so this
    /// is normally nothing to do). Returns once that app is in front and the bar no longer has the keyboard.
    private func restoreFocus() {
        guard let app = previousApp, !app.isTerminated else { return }
        if NSWorkspace.shared.frontmostApplication != app { app.activate() }
    }

    private func focusIsBack() async {
        restoreFocus()
        let app = previousApp
        for _ in 0..<25 {
            let front = NSWorkspace.shared.frontmostApplication
            if panel?.isKeyWindow != true, app == nil || app?.isTerminated == true || front == app { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(50))   // the app's own window takes key back
    }

    private func makePanel() -> CommandBarPanel {
        let p = CommandBarPanel(contentRect: CGRect(x: 0, y: 0, width: Self.width, height: Self.height),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        p.delegate = self
        let back = CommandBarBackground(frame: CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
        back.autoresizingMask = [.width, .height]
        p.contentView = back

        let f = NSTextField(frame: CGRect(x: Self.hPad, y: 30, width: Self.width - 2 * Self.hPad, height: 26))
        f.autoresizingMask = [.width]
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = NSFont.systemFont(ofSize: 17, weight: .regular)
        f.textColor = .white
        f.placeholderAttributedString = NSAttributedString(string: "Type a request", attributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .regular), .foregroundColor: NSColor(white: 0.55, alpha: 1)])
        f.cell?.usesSingleLineMode = true
        f.cell?.isScrollable = true
        f.delegate = self
        back.addSubview(f)
        field = f

        let h = NSTextField(labelWithString: "")
        h.frame = CGRect(x: Self.hPad, y: 10, width: Self.width - 2 * Self.hPad, height: 16)
        h.autoresizingMask = [.width]
        h.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        h.textColor = NSColor(white: 0.7, alpha: 1)
        h.lineBreakMode = .byTruncatingTail
        back.addSubview(h)
        hint = h
        return p
    }

    // MARK: - Keys

    public func controlTextDidChange(_ obj: Notification) {
        state.text = field?.stringValue ?? ""
    }

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            state.text = field?.stringValue ?? ""
            guard state.submit() != nil else { return true }
            hide()
            Task { [weak self] in
                guard let self else { return }
                await self.focusIsBack()
                if let line = self.state.focusReturned() { await self.onSubmit?(line) }
            }
        case #selector(NSResponder.cancelOperation(_:)):
            let action = state.escape(running: isRunning())
            hide()
            restoreFocus()
            if action == .stopAndClose { onStop?() }
        case #selector(NSResponder.moveUp(_:)):
            state.text = field?.stringValue ?? ""
            state.up()
            field?.stringValue = state.text
        case #selector(NSResponder.moveDown(_:)):
            state.text = field?.stringValue ?? ""
            state.down()
            field?.stringValue = state.text
        default:
            return false
        }
        return true
    }

    /// A click elsewhere takes the keyboard away: the bar closes without running anything.
    public func windowDidResignKey(_ notification: Notification) {
        guard state.isOpen else { return }
        state.close()
        hide()
    }
}

private final class CommandBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The draft card's background: near-black, 92% opaque, 12-point corners.
private final class CommandBarBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(white: 0.08, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }
}
