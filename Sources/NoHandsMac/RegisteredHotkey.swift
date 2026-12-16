import Carbon.HIToolbox
import NoHandsCore

/// The command bar's hotkey (plan U1, decision D7), registered with Carbon's `RegisterEventHotKey`: the system hands
/// NoHands that one key combination and nothing else. No event tap and no global event monitor, so NoHands never sees
/// another keystroke, and no Accessibility or Input Monitoring grant is involved.
///
/// Carbon calls a C function on the main thread's event loop; the function reads the hotkey's number and hops to the
/// main actor with it, where the action runs.
@MainActor public final class RegisteredHotkey {
    public enum Outcome: Equatable, Sendable {
        case registered
        /// Another app holds the combination (`eventHotKeyExistsErr`).
        case taken
        case failed(Int32)
    }

    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var handler: EventHandlerRef?
    private static var nextID: UInt32 = 1
    /// 'NHbr': NoHands' signature on its hotkeys.
    private static let signature: OSType = 0x4E48_6272

    private var ref: EventHotKeyRef?
    private var id: UInt32?

    public init() {}

    /// Registers `hotkey`, replacing what this object held. `action` runs on the main actor each time it is pressed.
    public func register(_ hotkey: Hotkey, action: @escaping @MainActor () -> Void) -> Outcome {
        unregister()
        guard Self.installHandler() else { return .failed(Int32(eventInternalErr)) }
        let number = Self.nextID
        Self.nextID += 1
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(hotkey.carbonKeyCode, hotkey.carbonModifiers,
                                         EventHotKeyID(signature: Self.signature, id: number),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else {
            return status == OSStatus(eventHotKeyExistsErr) ? .taken : .failed(status)
        }
        self.ref = ref
        id = number
        Self.actions[number] = action
        return .registered
    }

    public func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let id { Self.actions[id] = nil }
        ref = nil
        id = nil
    }

    fileprivate static func fire(_ number: UInt32) { actions[number]?() }

    private static func installHandler() -> Bool {
        if handler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var installed: EventHandlerRef?
        let status = InstallEventHandler(GetApplicationEventTarget(), hotkeyPressed, 1, &spec, nil, &installed)
        guard status == noErr else { return false }
        handler = installed
        return true
    }
}

/// Carbon's callback: a plain C function with no captured state. Only the hotkey's number crosses to the main actor.
private func hotkeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?, _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hotkeyID = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &hotkeyID)
    guard status == noErr, hotkeyID.signature == 0x4E48_6272 else { return OSStatus(eventNotHandledErr) }
    let number = hotkeyID.id
    Task { @MainActor in RegisteredHotkey.fire(number) }
    return noErr
}
