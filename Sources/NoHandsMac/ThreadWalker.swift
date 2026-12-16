import Foundation
import AppKit
import ApplicationServices
import Carbon.HIToolbox
import NoHandsCore

/// What one read of an app's conversation gave.
public enum ThreadOutcome: Equatable, Sendable {
    case read(ThreadRead)
    /// Secure input or a password field: nothing was read; the line says why.
    case withheld(String)
    /// The app is not running or has no window.
    case noWindow
}

/// Reads an app's conversation window (plan C1). `AXThreadWalker` is the real one; tests use a fake.
public protocol ThreadSource: Sendable {
    /// Why nothing may be read now (`ThreadReader.withheld`), or nil.
    func withheld(_ app: ThreadApp) -> String?
    /// The app's conversation window as a flat tree, nil when it is not running or has no window.
    func snapshot(_ app: ThreadApp) -> ThreadSnapshot?
}

extension ThreadSource {
    /// The one call a reader skill makes (`messages.read_thread`; `mail.read_message` in S3 calls `read(.mail)`): the
    /// withholding rule first, then the walk, the app's parser, the sanitizing and the cut.
    public func read(_ app: ThreadApp, limits: ThreadLimits = ThreadLimits()) -> ThreadOutcome {
        if let why = withheld(app) { return .withheld(why) }
        guard let snap = snapshot(app) else { return .noWindow }
        // Checked again after the walk: a password prompt that took the keyboard meanwhile withholds what was read.
        if let why = withheld(app) { return .withheld(why) }
        return .read(ThreadReader.read(snap, parser: app.parser, limits: limits))
    }
}

/// Walks one app's focused (else main) window through Accessibility into a `ThreadSnapshot`, whether or not the app
/// is in front. The value of an editable element (a compose field) or a secure field is never read.
public struct AXThreadWalker: ThreadSource {
    static let maxDepth = 40
    static let maxNodes = 5000
    static let budget: Duration = .seconds(1)
    /// A message's text at most, in characters, as read (the reader cuts further).
    static let valueLimit = 4000
    static let textRoles: Set<String> = ["AXTextArea", "AXTextField", "AXComboBox", "AXSearchField", "AXSecureTextField"]

    public init() {}

    public func withheld(_ app: ThreadApp) -> String? {
        if IsSecureEventInputEnabled() { return ThreadReader.withheld(secureInput: true, focusedRole: nil, focusedSubrole: nil) }
        // The focused element of the app in front, and of the app read (when it is another).
        var focused: [AXUIElement] = []
        if let el = AXQuery.element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) { focused.append(el) }
        if let running = Self.running(app), let el = AXQuery.element(AXUIElementCreateApplication(running.processIdentifier),
                                                                     kAXFocusedUIElementAttribute) { focused.append(el) }
        for el in focused {
            let v = AXQuery.batch(el, [kAXRoleAttribute, kAXSubroleAttribute])
            if let why = ThreadReader.withheld(secureInput: false, focusedRole: AXQuery.str(v[0]), focusedSubrole: AXQuery.str(v[1])) {
                return why
            }
        }
        return nil
    }

    static func running(_ app: ThreadApp) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).first
    }

    public func snapshot(_ app: ThreadApp) -> ThreadSnapshot? {
        guard let running = Self.running(app) else { return nil }
        let appEl = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(appEl, AXQuery.readTimeout)
        // Slack builds its tree only when asked (Electron).
        _ = AXQuery().exposeWebContent(running, appEl)
        guard let window = AXQuery.element(appEl, kAXFocusedWindowAttribute) ?? AXQuery.element(appEl, kAXMainWindowAttribute)
                ?? AXQuery.elements(appEl, kAXWindowsAttribute).first else { return nil }
        return Self.walk(window, app: app.rawValue)
    }

    /// The window and everything under it, depth first, within the node limit and the time budget.
    static func walk(_ window: AXUIElement, app: String) -> ThreadSnapshot {
        let deadline = ContinuousClock.now.advanced(by: budget)
        var out: [ThreadElement] = []
        var visited = 0
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                     kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute]
        func frame(_ p: CFTypeRef?, _ s: CFTypeRef?) -> ThreadFrame {
            let r = AXQuery.frame(position: p, size: s) ?? .zero
            return ThreadFrame(x: r.origin.x, y: r.origin.y, width: r.width, height: r.height)
        }
        func visit(_ el: AXUIElement, depth: Int) {
            guard depth <= maxDepth, visited < maxNodes, ContinuousClock.now < deadline, !Task.isCancelled else { return }
            visited += 1
            let v = AXQuery.batch(el, names)
            let role = AXQuery.str(v[0]) ?? ""
            let subrole = AXQuery.str(v[1])
            if role == "AXMenuBar" || role == "AXMenu" { return }
            let secure = role == "AXSecureTextField" || subrole == "AXSecureTextField"
            var editable: Bool?
            var value: String?
            if !secure {
                var settable = DarwinBoolean(false)
                if textRoles.contains(role), AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success,
                   settable.boolValue {
                    editable = true
                } else {
                    value = AXQuery.string(el, kAXValueAttribute, limit: valueLimit)
                }
            }
            let title = AXQuery.str(v[2], limit: valueLimit), detail = AXQuery.str(v[3], limit: valueLimit)
            out.append(ThreadElement(role, subrole: subrole, title: secure ? nil : title, value: value, detail: secure ? nil : detail,
                                     frame: frame(v[4], v[5]), depth: depth, editable: secure ? true : editable))
            // A compose field's draft is text under it: never walked into.
            if secure || editable == true { return }
            for c in AXQuery.axElements(v[6]) { visit(c, depth: depth + 1) }
        }
        let w = AXQuery.batch(window, [kAXTitleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute])
        for c in AXQuery.axElements(w[3]) { visit(c, depth: 1) }
        return ThreadSnapshot(app: app, windowTitle: AXQuery.str(w[0]), window: frame(w[1], w[2]), elements: out)
    }
}
