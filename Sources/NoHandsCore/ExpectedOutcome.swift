import Foundation

/// What the model expects to see after one `act` call (NH-206), checked by the app on the fresh screen. Every field
/// is a case-insensitive "contains"; a blank field is no check.
public struct ExpectedOutcome: Equatable, Sendable {
    public var windowTitle: String?
    public var url: String?
    /// An element (or the open surface) whose name contains this.
    public var element: String?
    /// The focused field's value contains this.
    public var focusedValue: String?

    public init(windowTitle: String? = nil, url: String? = nil, element: String? = nil, focusedValue: String? = nil) {
        self.windowTitle = windowTitle; self.url = url; self.element = element; self.focusedValue = focusedValue
    }

    public enum Verdict: Equatable, Sendable {
        case met
        /// The screen does not show it: the batch stops here.
        case missed(String)
        /// The screen cannot tell (no focused field is marked): the batch goes on.
        case unchecked(String)
    }

    static let keys = ["window_title", "url", "element", "focused_value"]

    /// `.success(nil)` when there is nothing to check (absent, null, or every field blank). Unknown keys and values
    /// that are not strings are rejected: model output must match the schema.
    public static func decode(_ value: Any?) -> Result<ExpectedOutcome?, ExpectedOutcomeError> {
        guard let value, !(value is NSNull) else { return .success(nil) }
        guard let object = value as? [String: Any] else { return .failure(.notAnObject) }
        if let unknown = object.keys.sorted().first(where: { !keys.contains($0) }) {
            return .failure(.unknownKey(String(unknown.prefix(30))))
        }
        var fields: [String: String] = [:]
        for (key, raw) in object {
            guard let text = raw as? String else { return .failure(.notAString(key)) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { fields[key] = String(trimmed.prefix(200)) }
        }
        if fields.isEmpty { return .success(nil) }
        return .success(ExpectedOutcome(windowTitle: fields["window_title"], url: fields["url"],
                                        element: fields["element"], focusedValue: fields["focused_value"]))
    }

    /// Checks each field in turn; the first that the screen contradicts decides.
    public func check(_ o: ScreenObservation) -> Verdict {
        func has(_ text: String?, _ part: String) -> Bool { text?.range(of: part, options: .caseInsensitive) != nil }
        if let t = windowTitle, !has(o.windowTitle, t) { return .missed("window title does not contain \"\(t)\"") }
        if let u = url, !has(o.url, u) { return .missed("address does not contain \"\(u)\"") }
        if let e = element, !o.elements.contains(where: { has($0.title, e) }), !has(o.surface, e) {
            return .missed("no element named \"\(e)\"")
        }
        if let v = focusedValue {
            guard let focused = o.elements.first(where: { $0.states.contains("focused") }) else {
                return .unchecked("no focused field to check \"\(v)\" against")
            }
            if !has(focused.value, v) { return .missed("focused field does not contain \"\(v)\"") }
        }
        return .met
    }
}

public enum ExpectedOutcomeError: Error, Equatable, Sendable {
    case notAnObject, unknownKey(String), notAString(String)

    public var reason: String {
        switch self {
        case .notAnObject: "expect is not an object"
        case .unknownKey(let k): "expect has an unknown field (\(ExpectedOutcome.clean(k)))"
        case .notAString(let k): "expect field \(ExpectedOutcome.clean(k)) is not text"
        }
    }
}

extension ExpectedOutcome {
    /// A key name for a reason the model reads: letters and underscores only.
    static func clean(_ key: String) -> String {
        let kept = String(key.unicodeScalars.filter { ($0.isASCII && CharacterSet.letters.contains($0)) || $0 == "_" }.prefix(30))
        return kept.isEmpty ? "?" : kept
    }
}
