import Foundation
import Carbon.HIToolbox
import NoHandsCore
import os

/// The active keyboard layout's key table, read with the Text Input Sources API on the main thread, cached, and
/// dropped when the user switches input source so the next key press reads the new one. Off the main thread, before
/// the first read, or when the layout cannot be read it answers `KeyLayout.ansi` (keys go to their US positions).
public final class KeyLayoutStore: Sendable {
    public static let shared = KeyLayoutStore()

    private struct State { var layout: KeyLayout?; var observing = false }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public func layout() -> KeyLayout {
        if let cached = state.withLock({ $0.layout }) { return cached }
        guard Thread.isMainThread else { return .ansi }
        let read = Self.readCurrent() ?? .ansi
        let observe = state.withLock { s -> Bool in
            s.layout = read
            defer { s.observing = true }
            return !s.observing
        }
        if observe {
            let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
            _ = DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.state.withLock { $0.layout = nil }
            }
        }
        return read
    }

    /// Numeric keypad codes: they type digits too, but a shortcut must use the main keys.
    static let keypadCodes: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    /// Codes 0 to 127 but the keypad, in three layers (no modifier, shift, command), dead keys off. Nil when the current
    /// source has no Unicode layout data.
    static func readCurrent() -> KeyLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let keyboard = UInt32(LMGetKbdType())
        return data.withUnsafeBytes { bytes -> KeyLayout? in
            guard let base = bytes.baseAddress else { return nil }
            let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
            func translate(_ code: UInt16, _ modifiers: Int) -> String {
                var dead: UInt32 = 0
                var length = 0
                var chars = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), UInt32((modifiers >> 8) & 0xFF),
                                            keyboard, OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &length, &chars)
                return status == noErr ? String(utf16CodeUnits: chars, count: length) : ""
            }
            var outputs: [UInt16: KeyLayout.Outputs] = [:]
            for code in UInt16(0)..<128 where !keypadCodes.contains(code) {
                outputs[code] = KeyLayout.Outputs(plain: translate(code, 0), shift: translate(code, shiftKey),
                                                  command: translate(code, cmdKey))
            }
            return KeyLayout(outputs: outputs)
        }
    }
}
