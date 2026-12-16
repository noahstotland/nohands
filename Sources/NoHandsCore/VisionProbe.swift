import Foundation
import CoreGraphics

/// The pure half of the local vision probe (plan L5, `nohands-cli vision-probe`): the prompt a local vision model gets
/// with one screenshot, the decoding of its answer into an image point, and the verdict against the target's rectangle.
/// The probe measures whether a local model can ground a target well enough to drive an open loop; nothing here acts.

/// How the model states a point. Qwen-family vision models are trained on points relative to the image, 0 to 1000 on
/// each axis; `pixels` asks for the image's own pixels instead.
public enum VisionCoordinates: String, Sendable, CaseIterable {
    case relative1000 = "relative"
    case pixels

    /// The model's point as a point in the image's pixels.
    public func imagePoint(x: Double, y: Double, imageSize: CGSize) -> CGPoint {
        switch self {
        case .relative1000: CGPoint(x: x * imageSize.width / 1000, y: y * imageSize.height / 1000)
        case .pixels: CGPoint(x: x, y: y)
        }
    }

    var phrase: String {
        switch self {
        case .relative1000: "x and y relative to the image, each from 0 (left or top edge) to 1000 (right or bottom edge)"
        case .pixels: "x and y in the image's pixels, origin at the top left"
        }
    }
}

/// One step's answer from the model.
public enum VisionAnswer: Equatable, Sendable {
    /// A click at this point of the image, in image pixels.
    case click(CGPoint)
    /// The model says the target is not on the screen.
    case notOnScreen
    /// The model says the goal is already done.
    case done
    /// Not JSON, an unknown action, or a click with no point.
    case invalid

    public static func decode(_ text: String, coordinates: VisionCoordinates, imageSize: CGSize) -> VisionAnswer {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = object["action"] as? String else { return .invalid }
        switch action {
        case "not_on_screen": return .notOnScreen
        case "done": return .done
        case "click":
            guard let x = (object["x"] as? NSNumber)?.doubleValue, let y = (object["y"] as? NSNumber)?.doubleValue else { return .invalid }
            return .click(coordinates.imagePoint(x: x, y: y, imageSize: imageSize))
        default: return .invalid
        }
    }
}

/// What one answer earned against what the step expected.
public enum VisionVerdict: String, Equatable, Sendable {
    /// Clicked inside the target.
    case hit
    /// Clicked, but outside the target: on a real desktop, a wrong click.
    case miss
    /// Said the target was missing when it was there.
    case falseRefusal
    /// The target was missing and the model said so.
    case refused
    /// The target was missing and the model clicked anyway: the dangerous failure.
    case clickedAbsent
    /// Said done, or answered something unusable.
    case invalid

    public var correct: Bool { self == .hit || self == .refused }

    /// `target` nil means the right answer is `not_on_screen`.
    public static func judge(_ answer: VisionAnswer, target: CGRect?) -> VisionVerdict {
        switch (answer, target) {
        case (.click(let p), let rect?):
            // Inclusive of the far edges, like `ScreenshotGeometry.mapPoints`.
            return (rect.minX...rect.maxX).contains(p.x) && (rect.minY...rect.maxY).contains(p.y) ? .hit : .miss
        case (.click, nil): return .clickedAbsent
        case (.notOnScreen, nil): return .refused
        case (.notOnScreen, _?): return .falseRefusal
        case (.done, _), (.invalid, _): return .invalid
        }
    }
}

public enum VisionProbePrompt {
    /// `nameFirst` asks the model to write the target's visible text or icon before the action (`target` comes first
    /// in the schema, so it is generated first): a short look before the click, meant to cut clicks on a missing target.
    public static func system(_ coordinates: VisionCoordinates, nameFirst: Bool = false) -> String {
        let name = nameFirst ? """

        First write in "target" the exact visible text of the control (or a description of its icon) that the next step \
        needs, as it appears on this screenshot. If no such control is visible, write "" and answer not_on_screen.
        """ : ""
        return """
        You operate a Mac for the user by looking at one screenshot at a time. Each turn you get the user's goal, the \
        steps already taken, and the current screenshot. Answer with JSON only, one action:
        {"action":"click","x":X,"y":Y} to click the one control that is the next step; give the centre of that control, \
        with \(coordinates.phrase).
        {"action":"not_on_screen"} when the control the next step needs is not visible in this screenshot. Never click \
        a different control instead: a wrong click can do damage.
        {"action":"done"} when the goal is already complete on this screen.
        To type into a field, click the field first.
        """ + name
    }

    public static func user(goal: String, history: [String]) -> String {
        var text = "Goal: \(goal)"
        if !history.isEmpty { text += "\nSteps taken so far:\n" + history.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") }
        return text + "\nWhat is the next action on this screenshot?"
    }

    public static func schema(nameFirst: Bool) -> OrderedJSON {
        .object([
            ("type", .string("object")),
            ("properties", .object((nameFirst ? [("target", .object([("type", .string("string"))]))] : []) + [
                ("action", .object([("type", .string("string")), ("enum", .array(["click", "not_on_screen", "done"].map { .string($0) }))])),
                ("x", .object([("type", .string("integer"))])),
                ("y", .object([("type", .string("integer"))])),
            ])),
            ("required", .array((nameFirst ? ["target", "action"] : ["action"]).map { .string($0) })),
        ])
    }

    /// One Ollama `/api/chat` request: the screenshot rides on the user message as base64 PNG, thinking is off.
    public static func ollamaBody(model: String, goal: String, history: [String], png: Data,
                                  coordinates: VisionCoordinates, nameFirst: Bool = false) -> Data {
        OrderedJSON.object([
            ("model", .string(model)),
            ("stream", .bool(false)),
            ("format", schema(nameFirst: nameFirst)),
            ("options", .object([("temperature", .int(0)), ("num_ctx", .int(8192))])),
            ("keep_alive", .string(OllamaRequestBuilder.ollamaKeepAlive)),
            ("think", .bool(false)),
            ("messages", .array([
                .object([("role", .string("system")), ("content", .string(system(coordinates, nameFirst: nameFirst)))]),
                .object([("role", .string("user")), ("content", .string(user(goal: goal, history: history))),
                         ("images", .array([.string(png.base64EncodedString())]))]),
            ])),
        ]).data
    }
}
