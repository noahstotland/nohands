import Foundation
import AppKit
import CoreGraphics
import NoHandsCore
import os

public enum InputSynthesisError: Error, CustomStringConvertible {
    case eventCreationFailed(String)
    case invalidArgument(String)
    public var description: String {
        switch self {
        case .eventCreationFailed(let what): "Could not create CGEvent: \(what)"
        case .invalidArgument(let what): "Invalid argument: \(what)"
        }
    }
}

public protocol InputSynthesizing: Sendable {
    func type(_ text: String) throws
    func press(_ chord: KeyChord) throws
    /// Presses an arrow chord the way the keyboard's arrow key does (function and numeric-pad flags set), which the
    /// Dock's Spaces shortcuts require. The default is a plain `press`.
    func pressHardwareArrow(_ chord: KeyChord) throws
    func moveMouse(to point: CGPoint) throws
    func click(at point: CGPoint, button: MouseButton, count: Int) throws
    func mouseDown(_ button: MouseButton, at point: CGPoint) throws
    func mouseUp(_ button: MouseButton, at point: CGPoint) throws
    func scroll(_ direction: Direction, lines: Int) throws
    /// The system play, next or previous key (a system-defined event, not a key code).
    func pressMediaKey(_ key: SystemMediaKey) throws
    /// nil when the pointer position cannot be read.
    func currentMouseLocation() -> CGPoint?
    /// Releases any mouse button this synthesizer is still holding down (safety net on pause/quit).
    func releaseAll()
    /// What this synthesizer posted and when, so the takeover watch does not take it for the user's input.
    func ownInput() -> OwnInput
    /// Adds a post made for NoHands by someone else (agent-desktop) to `ownInput()`.
    func recordOwn(_ post: OwnPost)
    /// Moves the pointer to `point` over `durationMs` so the user can follow it. The default is a plain `moveMouse`.
    func glide(to point: CGPoint, durationMs: Int) async throws
    /// A click the user can follow: the pointer glides to `point`, then each press holds `holdMs` between down and up
    /// so apps register it. The default is a plain `click`.
    func visibleClick(at point: CGPoint, button: MouseButton, count: Int, glideMs: Int, holdMs: Int) async throws
    /// Whether this synthesizer holds a mouse button down (`hold click`, a drag).
    func isHoldingButton() -> Bool
}

extension InputSynthesizing {
    public func pressHardwareArrow(_ chord: KeyChord) throws { try press(chord) }
    public func ownInput() -> OwnInput { OwnInput() }
    public func recordOwn(_ post: OwnPost) {}
    public func isHoldingButton() -> Bool { false }
    public func glide(to point: CGPoint, durationMs: Int) async throws { try moveMouse(to: point) }
    public func visibleClick(at point: CGPoint, button: MouseButton, count: Int, glideMs: Int, holdMs: Int) async throws {
        try click(at: point, button: button, count: count)
    }
}

public struct CGEventInputSynthesizer: InputSynthesizing {
    /// `layouts` gives the active keyboard layout's key table (see `KeyLayoutStore`).
    public init(layouts: KeyLayoutStore = .shared) { self.layouts = layouts }

    private let layouts: KeyLayoutStore
    private let buttons = OSAllocatedUnfairLock(initialState: MouseButtonState())
    private let own = OSAllocatedUnfairLock(initialState: OwnInput())

    private static var now: Double { ProcessInfo.processInfo.systemUptime }
    public func recordOwn(_ post: OwnPost) { own.withLock { $0.record(post, now: Self.now) } }
    public func ownInput() -> OwnInput { own.withLock { $0 } }
    public func isHoldingButton() -> Bool { buttons.withLock { $0.heldButton != nil } }

    /// The key code that types `key`'s character on the active layout, with any modifier the layout adds.
    private func stroke(_ key: Key, _ modifiers: Set<Modifier> = []) -> (code: CGKeyCode, flags: CGEventFlags) {
        let s = layouts.layout().stroke(for: key, modifiers: modifiers)
        return (s.code, Self.flags(for: modifiers.union(s.adds)))
    }

    private func postKeyPair(virtualKey: CGKeyCode, flags: CGEventFlags = [], unicode: [UniChar]? = nil, what: String) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: virtualKey, keyDown: false) else {
            throw InputSynthesisError.eventCreationFailed(what)
        }
        for e in [down, up] {
            if let unicode { e.keyboardSetUnicodeString(stringLength: unicode.count, unicodeString: unicode) }
            e.flags = flags
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        recordOwn(.key)
    }

    public func type(_ text: String) throws {
        var needsPause = false
        for segment in TextSegmenter.segments(text) {
            switch segment {
            case .key(let key):
                if needsPause { Thread.sleep(forTimeInterval: 0.001) }
                let s = stroke(key)
                try postKeyPair(virtualKey: s.code, flags: s.flags, what: "key event for \(key)")
                needsPause = true
            case .text(let str):
                for chunk in TextChunker.deliveryChunks(str) {
                    if needsPause { Thread.sleep(forTimeInterval: 0.001) }
                    try postKeyPair(virtualKey: 0, unicode: Array(chunk.utf16), what: "keyboard event for text chunk")
                    needsPause = true
                }
            }
        }
    }

    public func press(_ chord: KeyChord) throws {
        let s = stroke(chord.key, chord.modifiers)
        try postKeyPair(virtualKey: s.code, flags: s.flags, what: "key event for \(chord.key)")
    }

    public func pressHardwareArrow(_ chord: KeyChord) throws {
        // A hardware arrow key carries these two; the Spaces hotkeys are registered with them.
        let s = stroke(chord.key, chord.modifiers)
        try postKeyPair(virtualKey: s.code, flags: s.flags.union([.maskSecondaryFn, .maskNumericPad]),
                        what: "arrow key event for \(chord.key)")
    }

    private static func flags(for modifiers: Set<Modifier>) -> CGEventFlags {
        var flags: CGEventFlags = []
        for m in modifiers {
            switch m {
            case .command: flags.insert(.maskCommand)
            case .shift: flags.insert(.maskShift)
            case .option: flags.insert(.maskAlternate)
            case .control: flags.insert(.maskControl)
            case .function: flags.insert(.maskSecondaryFn)
            }
        }
        return flags
    }

    public func pressMediaKey(_ key: SystemMediaKey) throws {
        // NX_KEYTYPE_PLAY 16, NEXT 17, PREVIOUS 18; subtype 8 is a media key; 0xA00 is key down, 0xB00 key up.
        let code: Int
        switch key {
        case .playPause: code = 16
        case .next: code = 17
        case .previous: code = 18
        }
        for down in [true, false] {
            let state = down ? 0xA00 : 0xB00
            guard let event = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                                 modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state)), timestamp: 0,
                                                 windowNumber: 0, context: nil, subtype: 8,
                                                 data1: (code << 16) | state, data2: -1),
                  let cgEvent = event.cgEvent else {
                throw InputSynthesisError.eventCreationFailed("media key \(key)")
            }
            recordOwn(.key)
            cgEvent.post(tap: .cghidEventTap)
        }
    }

    public func moveMouse(to point: CGPoint) throws {
        let type: CGEventType
        let button: CGMouseButton
        switch buttons.withLock({ $0.moveKind }) {
        case .moved: type = .mouseMoved; button = .left
        case .dragged(.left): type = .leftMouseDragged; button = .left
        case .dragged(.right): type = .rightMouseDragged; button = .right
        case .dragged(.middle): type = .otherMouseDragged; button = .center
        }
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            throw InputSynthesisError.eventCreationFailed("mouse move")
        }
        recordOwn(.pointer(point))
        e.post(tap: .cghidEventTap)
    }

    public func glide(to point: CGPoint, durationMs: Int) async throws {
        let stepMs = 8
        let path = PointerGlide.path(from: currentMouseLocation(), to: point, durationMs: durationMs, stepMs: stepMs)
        for (i, p) in path.enumerated() {
            if i > 0 { try await Task.sleep(for: .milliseconds(stepMs)) }
            try moveMouse(to: p)
        }
    }

    public func visibleClick(at point: CGPoint, button: MouseButton, count: Int, glideMs: Int, holdMs: Int) async throws {
        try await glide(to: point, durationMs: glideMs)
        for i in 1...max(1, count) {
            try post(button, down: true, at: point, clickState: i)
            // Up must follow down even when the task is cancelled during the hold: never leave a button held.
            try? await Task.sleep(for: .milliseconds(holdMs))
            try post(button, down: false, at: point, clickState: i)
        }
    }

    public func click(at point: CGPoint, button: MouseButton, count: Int) throws {
        try moveMouse(to: point)
        for i in 1...max(1, count) {
            try post(button, down: true, at: point, clickState: i)
            try post(button, down: false, at: point, clickState: i)
        }
    }

    public func mouseDown(_ button: MouseButton, at point: CGPoint) throws {
        try post(button, down: true, at: point, clickState: 1)
        buttons.withLock { $0.down(button) }
    }

    public func mouseUp(_ button: MouseButton, at point: CGPoint) throws {
        // Clear held state first so a failed event creation can never leave a stale drag.
        buttons.withLock { $0.up(button) }
        try post(button, down: false, at: point, clickState: 1)
    }

    public func scroll(_ direction: Direction, lines: Int) throws {
        guard lines >= 0 else { throw InputSynthesisError.invalidArgument("negative scroll amount \(lines)") }
        guard lines > 0 else { return }
        var v: Int32 = 0, h: Int32 = 0
        let n = Int32(clamping: lines)
        switch direction {
        case .up: v = n
        case .down: v = -n
        case .left: h = n
        case .right: h = -n
        }
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0) else {
            throw InputSynthesisError.eventCreationFailed("scroll wheel")
        }
        recordOwn(.scroll)
        e.post(tap: .cghidEventTap)
    }

    public func currentMouseLocation() -> CGPoint? {
        CGEvent(source: nil)?.location
    }

    public func releaseAll() {
        guard let held = buttons.withLock({ state -> MouseButton? in
            let h = state.heldButton
            state = MouseButtonState()
            return h
        }) else { return }
        try? post(held, down: false, at: currentMouseLocation() ?? .zero, clickState: 1)
    }

    private func post(_ button: MouseButton, down: Bool, at point: CGPoint, clickState: Int) throws {
        let type: CGEventType
        let cgButton: CGMouseButton
        switch button {
        case .left: type = down ? .leftMouseDown : .leftMouseUp; cgButton = .left
        case .right: type = down ? .rightMouseDown : .rightMouseUp; cgButton = .right
        case .middle: type = down ? .otherMouseDown : .otherMouseUp; cgButton = .center
        }
        guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: cgButton) else {
            throw InputSynthesisError.eventCreationFailed("mouse \(button) \(down ? "down" : "up")")
        }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        recordOwn(down ? .buttonDown : .buttonUp)
        e.post(tap: .cghidEventTap)
    }
}
